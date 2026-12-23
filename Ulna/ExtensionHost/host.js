'use strict';
// Ulna extension host: runs VS Code extensions in a Node process and talks to the app over stdio
// (JSON-RPC 2.0 with Content-Length framing, like LSP). It provides a subset of the `vscode` API;
// anything unsupported fails soft (a no-op or a rejected promise), it never takes the host down.
const fs = require('fs');
const path = require('path');
const url = require('url');
const os = require('os');
const crypto = require('crypto');
const Module = require('module');
const { pathToFileURL, fileURLToPath } = require('url');

// ---------------------------------------------------------------- Node compatibility
// VS Code runs extensions on Electron's Node (20/22). Ulna bundles a newer Node that removed APIs old npm packages
// inside extension bundles still call at load time (e.g. buffer-equal-constant-time reads SlowBuffer.prototype), so
// put them back with their Node 22 behaviour. Only fills gaps: anything the runtime still has is left alone.
(function restoreRemovedNodeApis() {
  const util = require('util');
  const legacyUtil = {
    isBoolean: (v) => typeof v === 'boolean', isBuffer: (v) => Buffer.isBuffer(v), isDate: (v) => util.types.isDate(v),
    isError: (v) => util.types.isNativeError(v) || v instanceof Error, isFunction: (v) => typeof v === 'function', isNull: (v) => v === null,
    isNullOrUndefined: (v) => v == null, isNumber: (v) => typeof v === 'number', isObject: (v) => v !== null && typeof v === 'object',
    isPrimitive: (v) => v === null || (typeof v !== 'object' && typeof v !== 'function'), isRegExp: (v) => util.types.isRegExp(v),
    isString: (v) => typeof v === 'string', isSymbol: (v) => typeof v === 'symbol', isUndefined: (v) => v === undefined, isArray: Array.isArray,
    _extend: (target, source) => { if (source && typeof source === 'object') for (const k of Object.keys(source)) target[k] = source[k]; return target; },
    log: (...args) => { const d = new Date(); const pad = (n) => String(n).padStart(2, '0'); console.log('%s - %s', `${d.getDate()} ${d.toLocaleString('en', { month: 'short' })} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`, util.format(...args)); },
  };
  for (const [name, fn] of Object.entries(legacyUtil)) if (typeof util[name] !== 'function') { try { util[name] = fn; } catch (_) { /* frozen */ } }
  const buffer = require('buffer');
  if (typeof buffer.SlowBuffer !== 'function') {
    function SlowBuffer(size) { return Buffer.allocUnsafeSlow(size); }
    Object.setPrototypeOf(SlowBuffer.prototype, Uint8Array.prototype); Object.setPrototypeOf(SlowBuffer, Uint8Array);
    try { buffer.SlowBuffer = SlowBuffer; } catch (_) { /* frozen */ }
  }
  for (const name of ['F_OK', 'R_OK', 'W_OK', 'X_OK']) if (fs[name] === undefined && fs.constants[name] !== undefined) { try { fs[name] = fs.constants[name]; } catch (_) { /* frozen */ } }
  // createCipher/createDecipher derive key and IV from a password with OpenSSL's EVP_BytesToKey (MD5, one round, no salt).
  if (typeof crypto.createCipher !== 'function') {
    const derive = (algorithm, password) => {
      const info = crypto.getCipherInfo(algorithm); if (!info) throw new Error(`Unknown cipher: ${algorithm}`);
      const secret = Buffer.from(password); const want = info.keyLength + (info.ivLength || 0); let out = Buffer.alloc(0); let prev = Buffer.alloc(0);
      while (out.length < want) { prev = crypto.createHash('md5').update(Buffer.concat([prev, secret])).digest(); out = Buffer.concat([out, prev]); }
      return [out.subarray(0, info.keyLength), info.ivLength ? out.subarray(info.keyLength, want) : null];
    };
    try {
      crypto.createCipher = (algorithm, password, options) => crypto.createCipheriv(algorithm, ...derive(algorithm, password), options);
      crypto.createDecipher = (algorithm, password, options) => crypto.createDecipheriv(algorithm, ...derive(algorithm, password), options);
    } catch (_) { /* frozen */ }
  }
})();

// ---------------------------------------------------------------- transport
const rawWrite = process.stdout.write.bind(process.stdout);
let pendingId = 1;
const pending = new Map();

function send(message) {
  const body = Buffer.from(JSON.stringify(message), 'utf8');
  rawWrite(`Content-Length: ${body.length}\r\n\r\n`);
  rawWrite(body);
}
const notify = (method, params) => send({ jsonrpc: '2.0', method, params });
function request(method, params) {
  if (process.env.ULNA_TRACE) log('Extension Host', `request ${method}`);
  return new Promise((resolve, reject) => {
    const id = pendingId++;
    pending.set(id, { resolve, reject });
    send({ jsonrpc: '2.0', id, method, params });
  });
}
// Output is rate limited: a chatty or crashing extension must not turn into constant work for this process and
// for the app (every line is JSON-encoded, sent, decoded on the main thread and appended to the log).
const LOG_LIMIT_PER_SECOND = 100;
const LOG_MAX_CHARS = 8000;
let logWindowStart = 0; let logWindowCount = 0; let logDropped = 0;
let shuttingDown = false;
function log(channel, text) {
  if (shuttingDown) return;
  const now = Date.now();
  if (now - logWindowStart >= 1000) {
    if (logDropped > 0) { const dropped = logDropped; logDropped = 0; logWindowStart = now; logWindowCount = 1; try { notify('output/append', { channel: 'Extension Host', text: `(${dropped} log lines dropped: too much output)` }); } catch (_) { /* pipe gone */ } }
    else { logWindowStart = now; logWindowCount = 0; }
  }
  if (++logWindowCount > LOG_LIMIT_PER_SECOND) { logDropped++; return; }
  let body = String(text);
  if (body.length > LOG_MAX_CHARS) body = `${body.slice(0, LOG_MAX_CHARS)}… (${body.length - LOG_MAX_CHARS} more characters)`;
  try { notify('output/append', { channel, text: body }); } catch (_) { /* pipe gone; the stdout error handler below exits */ }
}

// Extensions love console.log; stdout carries the protocol, so route it to the log.
const fmt = (args) => args.map((a) => (typeof a === 'string' ? a : require('util').inspect(a))).join(' ');
for (const level of ['log', 'info', 'warn', 'error', 'debug']) console[level] = (...args) => log('Extension Host', fmt(args));
process.stdout.write = (chunk) => { log('Extension Host', chunk.toString()); return true; };
// Losing the pipe to the app means nobody is listening any more: exit instead of trying to report it over that pipe.
function die(code) { shuttingDown = true; process.exit(code); }
process.stdout.on('error', () => die(0));
process.stdin.on('error', () => die(0));

// One broken extension must not take the others down, but it must not spin forever either. Errors are counted in a
// sliding window; past the limit the host exits and the app's restart policy decides (it gives up after repeated crashes).
const FAILURE_WINDOW_MS = 10000;
const FAILURE_LIMIT = 25;
const failureTimes = [];
function noteFailure(kind, error) {
  if (error && (error.code === 'EPIPE' || error.code === 'ERR_STREAM_DESTROYED')) die(0);
  const now = Date.now();
  failureTimes.push(now);
  while (failureTimes.length && now - failureTimes[0] > FAILURE_WINDOW_MS) failureTimes.shift();
  if (failureTimes.length <= 5) log('Extension Host', `${kind}: ${error && error.stack || error}`);
  if (failureTimes.length > FAILURE_LIMIT) {
    log('Extension Host', `More than ${FAILURE_LIMIT} unhandled errors in ${FAILURE_WINDOW_MS / 1000}s (last: ${error && error.message || error}). Exiting so the app can restart or disable extensions.`);
    shuttingDown = false; setTimeout(() => die(70), 50);
  }
}
process.on('uncaughtException', (error) => noteFailure('Uncaught', error));
process.on('unhandledRejection', (error) => noteFailure('Unhandled rejection', error));

let inbox = Buffer.alloc(0);
process.stdin.on('data', (chunk) => {
  inbox = Buffer.concat([inbox, chunk]);
  for (;;) {
    const end = inbox.indexOf('\r\n\r\n');
    if (end < 0) return;
    const match = /Content-Length: *(\d+)/i.exec(inbox.subarray(0, end).toString('utf8'));
    if (!match) { inbox = inbox.subarray(end + 4); continue; }
    const length = Number(match[1]);
    if (inbox.length < end + 4 + length) return;
    const body = inbox.subarray(end + 4, end + 4 + length).toString('utf8');
    inbox = inbox.subarray(end + 4 + length);
    try { dispatch(JSON.parse(body)); } catch (error) { log('Extension Host', `Bad message: ${error.message}`); }
  }
});
process.stdin.on('end', () => shutdown().then(() => process.exit(0)));

async function dispatch(message) {
  if (message.method === undefined) {
    const waiter = pending.get(message.id);
    if (!waiter) return;
    pending.delete(message.id);
    if (message.error) waiter.reject(new Error(message.error.message)); else waiter.resolve(message.result);
    return;
  }
  const handler = handlers[message.method];
  if (message.id === undefined) { if (handler) { try { await handler(message.params || {}); } catch (e) { log('Extension Host', `${message.method}: ${e.stack || e}`); } } return; }
  if (!handler) { send({ jsonrpc: '2.0', id: message.id, error: { code: -32601, message: `Method not found: ${message.method}` } }); return; }
  try {
    const result = await handler(message.params || {});
    send({ jsonrpc: '2.0', id: message.id, result: result === undefined ? null : result });
  } catch (error) {
    send({ jsonrpc: '2.0', id: message.id, error: { code: -32603, message: String(error && error.message || error) } });
  }
}

// ---------------------------------------------------------------- vscode API: basic types
class Disposable {
  constructor(callOnDispose) { this._dispose = callOnDispose; }
  dispose() { const f = this._dispose; this._dispose = undefined; if (f) f(); }
  static from(...items) { return new Disposable(() => items.forEach((i) => i && i.dispose && i.dispose())); }
}
class EventEmitter {
  constructor() { this._listeners = new Set(); this.event = (listener, thisArgs, disposables) => {
    const bound = thisArgs ? listener.bind(thisArgs) : listener;
    this._listeners.add(bound);
    const d = new Disposable(() => this._listeners.delete(bound));
    if (Array.isArray(disposables)) disposables.push(d);
    return d;
  }; }
  fire(data) { for (const l of [...this._listeners]) { try { l(data); } catch (e) { log('Extension Host', `Listener error: ${e.stack || e}`); } } }
  dispose() { this._listeners.clear(); }
}
class Uri {
  constructor(scheme, authority, p, query, fragment) { this.scheme = scheme; this.authority = authority || ''; this.path = p || ''; this.query = query || ''; this.fragment = fragment || ''; }
  static file(p) { return new Uri('file', '', path.resolve(p).split(path.sep).join('/'), '', ''); }
  static parse(value) {
    if (/^[a-zA-Z][\w+.-]*:\/\//.test(value) || /^[a-zA-Z][\w+.-]*:/.test(value) && !/^[a-zA-Z]:[\\/]/.test(value)) {
      try { const u = new URL(value); return new Uri(u.protocol.slice(0, -1), u.host, decodeURIComponent(u.pathname), u.search.slice(1), u.hash.slice(1)); } catch (_) { /* fall through */ }
    }
    return Uri.file(value);
  }
  static joinPath(base, ...parts) { return base.with({ path: path.posix.join(base.path, ...parts) }); }
  static from(c) { return new Uri(c.scheme, c.authority, c.path, c.query, c.fragment); }
  get fsPath() { return this.scheme === 'file' ? decodeURIComponent(this.path) : this.path; }
  with(c) { return new Uri(c.scheme ?? this.scheme, c.authority ?? this.authority, c.path ?? this.path, c.query ?? this.query, c.fragment ?? this.fragment); }
  toString() {
    if (this.scheme === 'file') return pathToFileURL(this.fsPath).toString();
    return `${this.scheme}://${this.authority}${encodeURI(this.path)}${this.query ? '?' + this.query : ''}${this.fragment ? '#' + this.fragment : ''}`;
  }
  toJSON() { return { scheme: this.scheme, authority: this.authority, path: this.path, query: this.query, fragment: this.fragment, fsPath: this.fsPath }; }
}
class Position {
  constructor(line, character) { this.line = line; this.character = character; }
  isBefore(o) { return this.compareTo(o) < 0; } isBeforeOrEqual(o) { return this.compareTo(o) <= 0; }
  isAfter(o) { return this.compareTo(o) > 0; } isAfterOrEqual(o) { return this.compareTo(o) >= 0; } isEqual(o) { return this.compareTo(o) === 0; }
  compareTo(o) { return this.line - o.line || this.character - o.character; }
  translate(dl = 0, dc = 0) { return new Position(this.line + (dl.line ?? dl), this.character + (dl.character ?? dc)); }
  with(line = this.line, character = this.character) { return new Position(line, character); }
}
class Range {
  constructor(a, b, c, d) {
    const [s, e] = typeof a === 'number' ? [new Position(a, b), new Position(c, d)] : [a, b];
    const swap = s.compareTo(e) > 0; this.start = swap ? e : s; this.end = swap ? s : e;
  }
  get isEmpty() { return this.start.isEqual(this.end); } get isSingleLine() { return this.start.line === this.end.line; }
  contains(x) { return x instanceof Range ? this.contains(x.start) && this.contains(x.end) : x.compareTo(this.start) >= 0 && x.compareTo(this.end) <= 0; }
  isEqual(o) { return this.start.isEqual(o.start) && this.end.isEqual(o.end); }
  intersection(o) { const s = this.start.isAfter(o.start) ? this.start : o.start; const e = this.end.isBefore(o.end) ? this.end : o.end; return s.isAfter(e) ? undefined : new Range(s, e); }
  union(o) { return new Range(this.start.isBefore(o.start) ? this.start : o.start, this.end.isAfter(o.end) ? this.end : o.end); }
  with(s = this.start, e = this.end) { return new Range(s, e); }
}
class Selection extends Range {
  constructor(a, b, c, d) { super(a, b, c, d); const anchor = typeof a === 'number' ? new Position(a, b) : a; const active = typeof a === 'number' ? new Position(c, d) : b; this.anchor = anchor; this.active = active; }
  get isReversed() { return this.anchor.isAfter(this.active); }
}
class Location { constructor(uri, range) { this.uri = uri; this.range = range; } }
class MarkdownString {
  constructor(value = '', supportThemeIcons = false) { this.value = value; this.supportThemeIcons = supportThemeIcons; this.isTrusted = false; this.supportHtml = false; }
  appendText(t) { this.value += t.replace(/[\\`*_{}[\]()#+\-.!]/g, '\\$&'); return this; }
  appendMarkdown(t) { this.value += t; return this; } appendCodeblock(code, lang = '') { this.value += `\n\`\`\`${lang}\n${code}\n\`\`\`\n`; return this; }
}
class Hover { constructor(contents, range) { this.contents = Array.isArray(contents) ? contents : [contents]; this.range = range; } }
class ThemeColor { constructor(id) { this.id = id; } }
class ThemeIcon { constructor(id, color) { this.id = id; this.color = color; } }
class TextEdit {
  constructor(range, newText) { this.range = range; this.newText = newText; }
  static replace(range, t) { return new TextEdit(range, t); } static insert(p, t) { return new TextEdit(new Range(p, p), t); } static delete(r) { return new TextEdit(r, ''); }
}
class CompletionItem { constructor(label, kind) { this.label = label; this.kind = kind; } }
class CompletionList { constructor(items = [], isIncomplete = false) { this.items = items; this.isIncomplete = isIncomplete; } }
class Diagnostic { constructor(range, message, severity = 0) { this.range = range; this.message = message; this.severity = severity; } }
class CancellationTokenSource {
  constructor() { this._emitter = new EventEmitter(); this.token = { isCancellationRequested: false, onCancellationRequested: this._emitter.event }; }
  cancel() { if (!this.token.isCancellationRequested) { this.token.isCancellationRequested = true; this._emitter.fire(); } } dispose() { this._emitter.dispose(); }
}
class WorkspaceEdit {
  constructor() { this.edits = []; }
  replace(uri, range, text) { this.edits.push({ uri, range, text }); } insert(uri, p, t) { this.replace(uri, new Range(p, p), t); } delete(uri, r) { this.replace(uri, r, ''); }
  set(uri, edits) { for (const e of edits) this.replace(uri, e.range, e.newText); } has(uri) { return this.edits.some((e) => e.uri.toString() === uri.toString()); }
  get size() { return new Set(this.edits.map((e) => e.uri.toString())).size; }
  entries() { const m = new Map(); for (const e of this.edits) { const k = e.uri.toString(); if (!m.has(k)) m.set(k, [e.uri, []]); m.get(k)[1].push(new TextEdit(e.range, e.text)); } return [...m.values()]; }
  createFile() {} deleteFile() {} renameFile() {}
}
class TreeItem { constructor(label, collapsibleState = 0) { if (label && label.scheme) { this.resourceUri = label; this.label = path.basename(label.path); } else { this.label = label; } this.collapsibleState = collapsibleState; } }
const TreeItemCollapsibleState = { None: 0, Collapsed: 1, Expanded: 2 };
class TabInputText { constructor(uri) { this.uri = uri; } }
class RelativePattern { constructor(base, pattern) { this.base = typeof base === 'string' ? base : (base.uri ? base.uri.fsPath : base.fsPath); this.pattern = pattern; } }
class SnippetString { constructor(value = '') { this.value = value; } appendText(t) { this.value += t; return this; } appendTabstop(n = 0) { this.value += `$${n}`; return this; } appendPlaceholder(v, n = 1) { this.value += `\${${n}:${typeof v === 'string' ? v : ''}}`; return this; } }
class CodeAction { constructor(title, kind) { this.title = title; this.kind = kind; } }
class DocumentLink { constructor(range, target) { this.range = range; this.target = target; } }
class SymbolInformation { constructor(name, kind, container, location) { this.name = name; this.kind = kind; this.containerName = container; this.location = location; } }
class FileSystemError extends Error {
  constructor(uriOrMessage, code = 'Unknown') {
    super(uriOrMessage && uriOrMessage.scheme ? uriOrMessage.toString() : String(uriOrMessage ?? 'Unknown error'));
    this.name = code === 'Unknown' ? 'FileSystemError' : `${code} (FileSystemError)`; this.code = code;
  }
  static FileNotFound(m) { return new FileSystemError(m, 'FileNotFound'); } static FileExists(m) { return new FileSystemError(m, 'FileExists'); }
  static FileNotADirectory(m) { return new FileSystemError(m, 'FileNotADirectory'); } static FileIsADirectory(m) { return new FileSystemError(m, 'FileIsADirectory'); }
  static NoPermissions(m) { return new FileSystemError(m, 'NoPermissions'); } static Unavailable(m) { return new FileSystemError(m, 'Unavailable'); }
  // Node's errno codes mapped onto what VS Code's file service throws, so `err.code === 'FileNotFound'` checks work.
  static fromNode(error, uri) {
    const map = { ENOENT: 'FileNotFound', EEXIST: 'FileExists', ENOTDIR: 'FileNotADirectory', EISDIR: 'FileIsADirectory', EACCES: 'NoPermissions', EPERM: 'NoPermissions' };
    const code = error && map[error.code];
    return code ? new FileSystemError(uri || error.message, code) : error;
  }
}
const enumOf = (names, start = 0) => { const o = {}; names.forEach((n, i) => { o[n] = i + start; o[i + start] = n; }); return o; };
const DiagnosticSeverity = { Error: 0, Warning: 1, Information: 2, Hint: 3, 0: 'Error', 1: 'Warning', 2: 'Information', 3: 'Hint' };
const CompletionItemKind = enumOf(['Text', 'Method', 'Function', 'Constructor', 'Field', 'Variable', 'Class', 'Interface', 'Module', 'Property', 'Unit', 'Value', 'Enum', 'Keyword', 'Snippet', 'Color', 'File', 'Reference', 'Folder', 'EnumMember', 'Constant', 'Struct', 'Event', 'Operator', 'TypeParameter']);
const SymbolKind = enumOf(['File', 'Module', 'Namespace', 'Package', 'Class', 'Method', 'Property', 'Field', 'Constructor', 'Enum', 'Interface', 'Function', 'Variable', 'Constant', 'String', 'Number', 'Boolean', 'Array', 'Object', 'Key', 'Null', 'EnumMember', 'Struct', 'Event', 'Operator', 'TypeParameter']);
const StatusBarAlignment = { Left: 1, Right: 2 };
const ConfigurationTarget = { Global: 1, Workspace: 2, WorkspaceFolder: 3 };
const ViewColumn = { Active: -1, Beside: -2, One: 1, Two: 2, Three: 3 };
const ProgressLocation = { SourceControl: 1, Window: 10, Notification: 15 };
const EndOfLine = { LF: 1, CRLF: 2 };
const FileType = { Unknown: 0, File: 1, Directory: 2, SymbolicLink: 64 };
const ExtensionMode = { Production: 1, Development: 2, Test: 3 };
const UIKind = { Desktop: 1, Web: 2 };
const TextDocumentSaveReason = { Manual: 1, AfterDelay: 2, FocusOut: 3 };
const CompletionTriggerKind = { Invoke: 0, TriggerCharacter: 1, TriggerForIncompleteCompletions: 2 };

// ---------------------------------------------------------------- state
const state = {
  activeEditor: undefined, root: null, extensionsRoot: null, dataRoot: os.tmpdir(), settings: {}, extensions: [], documents: new Map(), started: false,
};
const commandsMap = new Map();
const providers = { completion: [], hover: [], definition: [], format: [], codeAction: [], codeLens: [] };
const emitters = {
  openDoc: new EventEmitter(), changeDoc: new EventEmitter(), closeDoc: new EventEmitter(), saveDoc: new EventEmitter(),
  config: new EventEmitter(), activeEditor: new EventEmitter(), folders: new EventEmitter(), extensions: new EventEmitter(),
  selection: new EventEmitter(), theme: new EventEmitter(), visibleEditors: new EventEmitter(), termOpen: new EventEmitter(), termClose: new EventEmitter(), activeTerm: new EventEmitter(),
};
const outputChannels = new Map();
const diagnosticCollections = new Map();
const diagnosticChangeEmitter = new EventEmitter();
const contextKeys = new Map([['isMac', true], ['isLinux', false], ['isWindows', false], ['isWeb', false], ['vscode.extensionDevelopment', false]]);
const webviews = new Map();
const viewProviders = new Map();
const resolvedViews = new Map();
const terminals = new Map();
const treeViews = new Map();
let webviewCounter = 0;
let terminalCounter = 0;
let viewsTimer = null;
let statusItemCounter = 0;

// ---------------------------------------------------------------- documents
function makeDocument(info) {
  const uri = Uri.parse(info.uri);
  const doc = {
    uri, fileName: uri.fsPath, isUntitled: false, languageId: info.languageId, version: info.version, isDirty: false, isClosed: false, eol: EndOfLine.LF,
    _text: info.text, _lines: null,
    get lineCount() { return this._split().length; },
    _split() { return this._lines || (this._lines = this._text.split(/\r\n|\r|\n/)); },
    getText(range) { if (!range) return this._text; const lines = this._split(); const s = this.offsetAt(range.start); const e = this.offsetAt(range.end); void lines; return this._text.slice(s, e); },
    lineAt(arg) {
      const line = typeof arg === 'number' ? arg : arg.line; const lines = this._split();
      if (line < 0 || line >= lines.length) throw new Error('Illegal value for `line`');
      const text = lines[line]; const first = text.search(/\S|$/);
      return { lineNumber: line, text, range: new Range(line, 0, line, text.length), rangeIncludingLineBreak: new Range(line, 0, line + 1, 0), firstNonWhitespaceCharacterIndex: first, isEmptyOrWhitespace: first === text.length };
    },
    offsetAt(p) { const lines = this._split(); let offset = 0; const eolLen = this._text.includes('\r\n') ? 2 : 1; for (let i = 0; i < Math.min(p.line, lines.length); i++) offset += lines[i].length + eolLen; return Math.min(offset + p.character, this._text.length); },
    positionAt(offset) { const lines = this._split(); const eolLen = this._text.includes('\r\n') ? 2 : 1; let remaining = Math.max(0, Math.min(offset, this._text.length)); for (let i = 0; i < lines.length; i++) { if (remaining <= lines[i].length) return new Position(i, remaining); remaining -= lines[i].length + eolLen; } return new Position(lines.length - 1, lines[lines.length - 1].length); },
    validateRange(r) { return r; }, validatePosition(p) { return p; },
    getWordRangeAtPosition(p, regex = /(-?\d*\.\d\w*)|([^\`\~\!\@\#\%\^\&\*\(\)\-\=\+\[\{\]\}\\\|\;\:\'\"\,\.\<\>\/\?\s]+)/g) {
      const text = this.lineAt(p.line).text; const re = new RegExp(regex.source, regex.flags.includes('g') ? regex.flags : regex.flags + 'g'); let m;
      while ((m = re.exec(text))) { if (m.index <= p.character && p.character <= m.index + m[0].length) return new Range(p.line, m.index, p.line, m.index + m[0].length); if (m[0].length === 0) re.lastIndex++; }
      return undefined;
    },
    save() { return Promise.resolve(false); },
  };
  return doc;
}
function documentFor(uriString) { return state.documents.get(Uri.parse(uriString).toString()); }

// ---------------------------------------------------------------- configuration
// Defaults of VS Code's own settings that extensions commonly read (search.exclude, files.exclude, editor.*, http.*);
// without them `Object.entries(config.get('search.exclude'))` and similar throw during activation.
const CORE_DEFAULTS = {
  'editor.tabSize': 4, 'editor.insertSpaces': true, 'editor.detectIndentation': true, 'editor.fontSize': 12, 'editor.fontFamily': "Menlo, Monaco, 'Courier New', monospace",
  'editor.fontWeight': 'normal', 'editor.lineHeight': 0, 'editor.wordWrap': 'off', 'editor.wordWrapColumn': 80, 'editor.rulers': [], 'editor.formatOnSave': false, 'editor.formatOnSaveMode': 'file',
  'editor.formatOnType': false, 'editor.formatOnPaste': false, 'editor.defaultFormatter': null, 'editor.codeActionsOnSave': {}, 'editor.lineNumbers': 'on', 'editor.cursorStyle': 'line',
  'editor.renderWhitespace': 'selection', 'editor.minimap.enabled': true, 'editor.codeLens': true, 'editor.hover.enabled': true, 'editor.inlayHints.enabled': 'on',
  'editor.semanticHighlighting.enabled': 'configuredByTheme', 'editor.bracketPairColorization.enabled': true, 'editor.guides.indentation': true, 'editor.autoClosingBrackets': 'languageDefined',
  'editor.quickSuggestions': { other: 'on', comments: 'off', strings: 'off' }, 'editor.suggestSelection': 'first', 'editor.snippetSuggestions': 'inline', 'editor.acceptSuggestionOnEnter': 'on',
  'editor.tokenColorCustomizations': {}, 'editor.wordSeparators': '`~!@#$%^&*()-=+[{]}\\|;:\'",.<>/?', 'editor.inlineSuggest.enabled': true, 'editor.linkedEditing': false,
  'files.exclude': { '**/.git': true, '**/.svn': true, '**/.hg': true, '**/CVS': true, '**/.DS_Store': true, '**/Thumbs.db': true },
  'files.watcherExclude': { '**/.git/objects/**': true, '**/.git/subtree-cache/**': true, '**/node_modules/*/**': true, '**/.hg/store/**': true },
  'files.associations': {}, 'files.encoding': 'utf8', 'files.eol': 'auto', 'files.autoSave': 'off', 'files.insertFinalNewline': false, 'files.trimTrailingWhitespace': false,
  'files.trimFinalNewlines': false, 'files.defaultLanguage': '', 'files.readonlyInclude': {}, 'files.readonlyExclude': {},
  'search.exclude': { '**/node_modules': true, '**/bower_components': true, '**/*.code-search': true }, 'search.useIgnoreFiles': true, 'search.useGlobalIgnoreFiles': false, 'search.followSymlinks': true,
  'workbench.colorTheme': 'Default Dark Modern', 'workbench.iconTheme': 'vs-seti', 'workbench.colorCustomizations': {}, 'workbench.editor.enablePreview': true,
  'terminal.integrated.defaultProfile.osx': null, 'terminal.integrated.env.osx': {}, 'terminal.integrated.cwd': '', 'terminal.integrated.fontSize': 12, 'terminal.integrated.shellIntegration.enabled': true,
  'http.proxy': '', 'http.proxyStrictSSL': true, 'http.proxySupport': 'override', 'http.proxyAuthorization': null, 'http.systemCertificates': true, 'http.noProxy': [],
  'git.enabled': true, 'git.path': null, 'git.autofetch': false, 'git.autoRepositoryDetection': true, 'telemetry.telemetryLevel': 'off', 'telemetry.enableTelemetry': false,
  'security.workspace.trust.enabled': true, 'diffEditor.ignoreTrimWhitespace': true, 'explorer.fileNesting.enabled': false, 'extensions.autoUpdate': false, 'window.zoomLevel': 0,
  'debug.console.fontSize': 12, 'emmet.includeLanguages': {}, 'emmet.showExpandedAbbreviation': 'always', 'remote.extensionKind': {},
};
// What VS Code's configuration registry uses when a contributed setting declares a type but no default.
function typeDefault(type) {
  switch (Array.isArray(type) ? type[0] : type) {
    case 'boolean': return false; case 'integer': case 'number': return 0; case 'string': return '';
    case 'array': return []; case 'object': return {}; default: return null;
  }
}
let defaultsCache = null;
function configDefaults() {
  if (defaultsCache) return defaultsCache;
  const defaults = new Map(Object.entries(CORE_DEFAULTS));
  for (const ext of state.extensions) {
    const c = ext.packageJSON.contributes && ext.packageJSON.contributes.configuration;
    for (const block of Array.isArray(c) ? c : c ? [c] : []) {
      for (const [key, spec] of Object.entries((block && block.properties) || {})) {
        if (!defaults.has(key)) defaults.set(key, spec && 'default' in spec ? spec.default : typeDefault(spec && spec.type));
      }
    }
  }
  keysCache = null;
  return (defaultsCache = defaults);
}
// Sorted keys of every known setting; reset whenever the defaults or the user settings change.
let keysCache = null;
function allSettingKeys() {
  return keysCache || (keysCache = [...new Set([...configDefaults().keys(), ...Object.keys(state.settings)])].sort());
}
function settingsChanged() { keysCache = null; }
const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
// Returned values are copies, so an extension that mutates what it read can't corrupt the defaults for everyone.
const copyOf = (v) => (v !== null && typeof v === 'object' ? JSON.parse(JSON.stringify(v)) : v);
function settingValue(key) {
  if (own(state.settings, key)) return { found: true, value: state.settings[key] };
  const defaults = configDefaults();
  if (defaults.has(key)) return { found: true, value: defaults.get(key), isDefault: true };
  return { found: false };
}
// Everything under `prefix` as a nested object: "a.b.c" under "a." becomes { b: { c } }.
function sectionValue(prefix) {
  const result = {}; let any = false;
  for (const key of allSettingKeys()) {
    if (!key.startsWith(prefix)) continue;
    const parts = key.slice(prefix.length).split('.'); let node = result;
    for (let i = 0; i < parts.length - 1; i++) {
      if (node[parts[i]] === undefined || node[parts[i]] === null || typeof node[parts[i]] !== 'object' || Array.isArray(node[parts[i]])) node[parts[i]] = {};
      node = node[parts[i]];
    }
    const leaf = parts[parts.length - 1]; const { value } = settingValue(key);
    node[leaf] = node[leaf] && typeof node[leaf] === 'object' && value && typeof value === 'object' && !Array.isArray(value) ? { ...value, ...node[leaf] } : copyOf(value);
    any = true;
  }
  return any ? result : undefined;
}
function getConfiguration(section) {
  section = typeof section === 'string' ? section : undefined;
  const prefix = section ? section + '.' : '';
  const lookup = (key) => {
    const direct = settingValue(prefix + key);
    if (direct.found) return { ...direct, value: copyOf(direct.value) };
    // A request for a parent key ("a") when only "a.b" is defined: build the object.
    const value = sectionValue(prefix + key + '.');
    return value === undefined ? { found: false } : { found: true, value };
  };
  const config = {
    get: (key, fallback) => { const r = lookup(key); return r.found && r.value !== undefined ? r.value : fallback; },
    has: (key) => lookup(key).found,
    inspect: (key) => {
      const full = prefix + key; const defaults = configDefaults();
      // Like VS Code: an object even for a key nobody registered (callers read .globalValue unguarded).
      return { key: full, defaultValue: copyOf(defaults.get(full)), globalValue: own(state.settings, full) ? copyOf(state.settings[full]) : undefined, workspaceValue: undefined, workspaceFolderValue: undefined };
    },
    update: async (key, value) => {
      const full = prefix + key;
      if (value === undefined) delete state.settings[full]; else state.settings[full] = value;
      settingsChanged();
      notify('configuration/update', { key: full, value: value === undefined ? null : value });
      emitters.config.fire({ affectsConfiguration: (s) => full === s || full.startsWith(s + '.') || String(s).startsWith(full + '.') });
    },
  };
  // VS Code also exposes the section's values as properties: getConfiguration('todo-tree.general').tags.
  const values = sectionValue(prefix);
  if (values) for (const [k, v] of Object.entries(values)) if (!own(config, k)) config[k] = v;
  return config;
}

// ---------------------------------------------------------------- vscode namespaces
function stubClass() { return stubNamespace('*class*'); }
function stubNamespace(name) {
  const make = () => new Proxy(function () {}, {
    get(t, prop) {
      if (prop === 'prototype') return t.prototype;
      if (prop === 'then' || prop === 'toJSON' || prop === Symbol.toPrimitive) return undefined;
      if (typeof prop === 'symbol') return undefined;
      if (/^on[A-Z]/.test(prop)) return (listener) => new Disposable(() => {});
      return make();
    },
    apply(_t, _this, args) { return new Disposable(() => {}); },
  });
  if (name === '*class*') return make();
  return new Proxy({}, { get(_t, prop) {
    if (typeof prop === 'symbol' || prop === 'then') return undefined;
    if (/^on[A-Z]/.test(prop)) return () => new Disposable(() => {});
    if (/^(register|create|set)/.test(prop)) return () => make();
    return (...args) => { log('Extension Host', `vscode.${name}.${prop} is not supported in Ulna yet`); return Promise.resolve(undefined); };
  } });
}

function itemsFromArgs(args) { return args.filter((a) => typeof a === 'string' || (a && typeof a.title === 'string')); }
async function showMessage(severity, message, args) {
  const items = itemsFromArgs(args);
  const picked = await request('window/showMessage', { severity, message: String(message), items: items.map((i) => (typeof i === 'string' ? i : i.title)) });
  if (picked == null) return undefined;
  return items.find((i) => (typeof i === 'string' ? i : i.title) === picked);
}

function createStatusBarItem(a, b, c) {
  const id = `status-${++statusItemCounter}`;
  const [alignment, priority] = typeof a === 'string' ? [b, c] : [a, b];
  const item = { id, alignment: alignment ?? StatusBarAlignment.Left, priority: priority ?? 0, text: '', tooltip: undefined, command: undefined, name: undefined, color: undefined, backgroundColor: undefined, accessibilityInformation: undefined, _visible: false };
  const push = () => notify('statusBar/update', { id, text: item.text, tooltip: typeof item.tooltip === 'object' && item.tooltip ? item.tooltip.value : item.tooltip, command: typeof item.command === 'object' && item.command ? item.command.command : item.command, alignment: item.alignment, priority: item.priority, visible: item._visible });
  const proxy = new Proxy(item, { set(target, prop, value) { target[prop] = value; if (['text', 'tooltip', 'command', 'alignment', 'priority'].includes(prop)) push(); return true; } });
  item.show = () => { item._visible = true; push(); }; item.hide = () => { item._visible = false; push(); };
  item.dispose = () => { item._visible = false; notify('statusBar/remove', { id }); };
  return proxy;
}

function createOutputChannel(name) {
  const channel = { name, append: (t) => log(name, t), appendLine: (t) => log(name, t + '\n'), replace: (t) => log(name, t), clear() {}, show() {}, hide() {}, dispose() {}, trace: (t) => log(name, t + '\n'), debug: (t) => log(name, t + '\n'), info: (t) => log(name, t + '\n'), warn: (t) => log(name, t + '\n'), error: (t) => log(name, t + '\n'), logLevel: 2, onDidChangeLogLevel: new EventEmitter().event };
  outputChannels.set(name, channel); return channel;
}


// ---------------------------------------------------------------- when-clauses and view containers
function whenValue(key) {
  if (key === 'true') return true; if (key === 'false') return false;
  if (key.startsWith('config.')) { const r = settingValue(key.slice(7)); return r.found ? r.value : undefined; }
  if (key === 'workspaceFolderCount') return state.root ? 1 : 0;
  return contextKeys.has(key) ? contextKeys.get(key) : undefined;
}
function evalWhen(expr) {
  if (!expr) return true;
  const tokens = String(expr).match(/&&|\|\||==|!=|=~|!|\(|\)|'[^']*'|"[^"]*"|[^\s()&|!=]+/g) || [];
  let i = 0;
  const unquote = (t) => String(t || '').replace(/^['"]|['"]$/g, '');
  function parseOr() { let l = parseAnd(); while (tokens[i] === '||') { i++; const r = parseAnd(); l = !!l || !!r; } return l; }
  function parseAnd() { let l = parseUnary(); while (tokens[i] === '&&') { i++; const r = parseUnary(); l = !!l && !!r; } return l; }
  function parseUnary() { if (tokens[i] === '!') { i++; return !parseUnary(); } return parseCompare(); }
  function parseCompare() {
    if (tokens[i] === '(') { i++; const v = parseOr(); i++; return v; }
    const key = tokens[i++]; const op = tokens[i];
    if (op === '==' || op === '!=') { i++; const rhs = unquote(tokens[i++]); const eq = String(whenValue(key)) === rhs; return op === '==' ? eq : !eq; }
    return !!whenValue(key);
  }
  try { return !!parseOr(); } catch (_) { return false; }
}
const BUILTIN_CONTAINERS = new Set(['explorer', 'scm', 'debug', 'test', 'remote', 'extensions']);
function computeContainers() {
  const out = [];
  for (const ext of state.extensions) {
    const c = ext.packageJSON.contributes || {};
    const viewsByContainer = c.views || {};
    const visibleViews = (list) => (list || []).filter((v) => evalWhen(v.when)).map((v) => ({ id: v.id, name: nls(ext.dir, v.name) || v.id, type: v.type || 'tree' }));
    const containers = (c.viewsContainers || {});
    const resolveIcon = (icon) => (icon && !String(icon).startsWith('$(') ? path.join(ext.dir, icon) : null);
    const make = (bar, secondary) => {
      if (!evalWhen(bar.when)) return null;
      const views = visibleViews(viewsByContainer[bar.id]);
      return views.length ? { id: bar.id, title: nls(ext.dir, bar.title) || ext.packageJSON.name, icon: resolveIcon(bar.icon), codicon: bar.icon && String(bar.icon).startsWith('$(') ? String(bar.icon).slice(2, -1) : null, extensionID: ext.id, views, secondary } : null;
    };
    const primary = (containers.activitybar || []).map((b) => make(b, false)).filter(Boolean);
    out.push(...primary);
    if (!primary.length) out.push(...(containers.secondarySidebar || []).map((b) => make(b, true)).filter(Boolean));
    for (const cid of Object.keys(viewsByContainer)) {
      if (!BUILTIN_CONTAINERS.has(cid)) continue;
      const views = visibleViews(viewsByContainer[cid]); if (!views.length) continue;
      out.push({ id: `builtin:${ext.id}:${cid}`, title: (typeof ext.packageJSON.displayName === 'string' && !ext.packageJSON.displayName.startsWith('%') ? ext.packageJSON.displayName : ext.packageJSON.name), icon: null, codicon: null, extensionID: ext.id, views, secondary: false });
    }
  }
  return out;
}
function scheduleViewsUpdate() {
  clearTimeout(viewsTimer);
  viewsTimer = setTimeout(() => notify('views/update', { containers: computeContainers() }), 40);
}
function setContext(key, value) { contextKeys.set(key, value); scheduleViewsUpdate(); }

// ---------------------------------------------------------------- globs (findFiles, watchers, workspaceContains)
function globToRegExp(glob) {
  let re = ''; let depth = 0;
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === '*') {
      if (glob[i + 1] === '*') { i++; if (glob[i + 1] === '/') { i++; re += '(?:.*/)?'; } else re += '.*'; } else re += '[^/]*';
    } else if (c === '?') re += '[^/]';
    else if (c === '{') { re += '(?:'; depth++; }
    else if (c === '}' && depth > 0) { re += ')'; depth--; }
    else if (c === ',' && depth > 0) re += '|';
    else if (c === '[') { const end = glob.indexOf(']', i); if (end > i) { re += glob.slice(i, end + 1); i = end; } else re += '\\['; }
    else re += c.replace(/[.+^$()|\\]/g, '\\$&');
  }
  return new RegExp(`^${re}$`);
}
function globBase(pattern) { return typeof pattern === 'string' ? { base: state.root, glob: pattern } : { base: pattern.base || state.root, glob: pattern.pattern }; }
function walk(dir, visit, limits = { count: 0, max: 100000 }, skip = new Set(['.git', 'node_modules'])) {
  let entries; try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (_) { return; }
  for (const e of entries) {
    if (limits.count++ > limits.max) return;
    const full = path.join(dir, e.name);
    if (e.isDirectory()) { if (skip.has(e.name)) continue; if (visit(full, true) !== false) walk(full, visit, limits, skip); } else visit(full, false);
  }
}

const commands = {
  registerCommand(id, callback, thisArg) { commandsMap.set(id, thisArg ? callback.bind(thisArg) : callback); notify('commands/registered', { command: id }); return new Disposable(() => commandsMap.delete(id)); },
  registerTextEditorCommand(id, callback, thisArg) { return commands.registerCommand(id, (...args) => callback.call(thisArg, undefined, undefined, ...args)); },
  async executeCommand(id, ...args) {
    if (process.env.ULNA_TRACE) log('Extension Host', `executeCommand ${id}`);
    if (id === 'setContext') { setContext(args[0], args[1]); return undefined; }
    if (commandsMap.has(id)) return commandsMap.get(id)(...args);
    await activateByEvent(`onCommand:${id}`);
    if (commandsMap.has(id)) return commandsMap.get(id)(...args);
    return request('commands/executeBuiltin', { command: id, args });
  },
  async getCommands() { return [...commandsMap.keys()]; },
};


// ---------------------------------------------------------------- webviews
const toFsPath = (u) => (typeof u === 'string' ? u : u && u.fsPath);
function makeWebview(id, options) {
  const messages = new EventEmitter();
  let html = '';
  let currentOptions = options || {};
  return {
    get html() { return html; }, set html(value) { html = String(value); notify('webview/html', { id, html }); },
    get options() { return currentOptions; },
    set options(value) { currentOptions = value || {}; notify('webview/options', { id, enableScripts: !!currentOptions.enableScripts, roots: webviewRoots(currentOptions) }); },
    cspSource: 'ulna-resource:',
    asWebviewUri: (uri) => Uri.from({ scheme: 'ulna-resource', authority: 'local', path: uri.path }),
    postMessage: async (message) => { notify('webview/postMessage', { id, message }); return true; },
    onDidReceiveMessage: messages.event, _messages: messages,
  };
}
function webviewRoots(options) {
  const explicit = options && options.localResourceRoots;
  if (explicit) return explicit.map(toFsPath);
  return [state.extensionsRoot, state.root].filter(Boolean);
}
function registerWebview(id, viewType, kind, title, options, extra) {
  const dispose = new EventEmitter(); const viewState = new EventEmitter();
  const entry = { id, viewType, kind, webview: makeWebview(id, options), dispose, viewState, disposed: false, visible: true };
  webviews.set(id, entry);
  notify('webview/create', { id, viewType, kind, title, options: { enableScripts: !!(options && options.enableScripts), retainContextWhenHidden: !!(options && options.retainContextWhenHidden), roots: webviewRoots(options) }, ...extra });
  return entry;
}
function disposeWebview(entry) {
  if (entry.disposed) return; entry.disposed = true; webviews.delete(entry.id); notify('webview/dispose', { id: entry.id }); entry.dispose.fire(); entry.webview._messages.dispose();
}
function createWebviewPanel(viewType, title, showOptions, options) {
  const id = `panel-${++webviewCounter}`;
  const entry = registerWebview(id, viewType, 'panel', title, options, {});
  let currentTitle = title;
  const panel = {
    viewType, webview: entry.webview, options: options || {}, iconPath: undefined, viewColumn: ViewColumn.One, active: true, visible: true,
    get title() { return currentTitle; }, set title(v) { currentTitle = v; notify('webview/title', { id, title: v }); },
    onDidDispose: entry.dispose.event, onDidChangeViewState: entry.viewState.event,
    reveal() { notify('webview/reveal', { id }); }, dispose() { disposeWebview(entry); },
  };
  entry.panel = panel;
  return panel;
}
async function resolveView(viewType) {
  await activateByEvent(`onView:${viewType}`);
  if (resolvedViews.has(viewType)) return resolvedViews.get(viewType);
  const provider = viewProviders.get(viewType); if (!provider) return null;
  const id = `view:${viewType}`;
  const entry = registerWebview(id, viewType, 'view', viewType, provider.options || {}, {});
  const view = { viewType, webview: entry.webview, title: viewType, description: undefined, badge: undefined, visible: true, onDidDispose: entry.dispose.event, onDidChangeVisibility: entry.viewState.event, show() { notify('webview/reveal', { id }); } };
  entry.view = view;
  resolvedViews.set(viewType, id);
  await provider.provider.resolveWebviewView(view, { state: undefined }, new CancellationTokenSource().token);
  return id;
}

// ---------------------------------------------------------------- tab groups (one group; a tab per open document)
const tabEmitter = new EventEmitter();
const tabGroupEmitter = new EventEmitter();
const tabGroup = {
  viewColumn: 1, isActive: true,
  get tabs() { return [...state.documents.values()].map((doc) => makeTab(doc)); },
  get activeTab() { const e = state.activeEditor; return e ? makeTab(e.document) : undefined; },
};
function makeTab(doc) {
  const active = state.activeEditor && state.activeEditor.document === doc;
  return { label: path.basename(doc.uri.path), input: new TabInputText(doc.uri), group: tabGroup, isActive: !!active, isDirty: !!doc.isDirty, isPinned: false, isPreview: false };
}
const tabGroups = { get all() { return [tabGroup]; }, get activeTabGroup() { return tabGroup; }, onDidChangeTabs: tabEmitter.event, onDidChangeTabGroups: tabGroupEmitter.event, close: async () => true };
function fireTabs(opened = [], closed = [], changed = []) { tabEmitter.fire({ opened, closed, changed }); }
class TabInputTextDiff { constructor(original, modified) { this.original = original; this.modified = modified; } }
class TabInputCustom { constructor(uri, viewType) { this.uri = uri; this.viewType = viewType; } }
class TabInputWebview { constructor(viewType) { this.viewType = viewType; } }
class TabInputNotebook { constructor(uri, notebookType) { this.uri = uri; this.notebookType = notebookType; } }
class TabInputTerminal {}

// ---------------------------------------------------------------- terminals
function createTerminal(a, b, c) {
  const options = typeof a === 'object' && a ? a : { name: a, shellPath: b, shellArgs: c };
  const id = `term-${++terminalCounter}`;
  const term = {
    name: options.name || 'Terminal', creationOptions: options, processId: Promise.resolve(undefined), exitStatus: undefined, state: { isInteractedWith: false },
    sendText(text, addNewLine = true) { notify('terminal/sendText', { id, text: String(text) + (addNewLine ? '\n' : '') }); },
    show() { notify('terminal/show', { id }); }, hide() {}, dispose() { notify('terminal/dispose', { id }); terminals.delete(id); },
  };
  terminals.set(id, term);
  notify('terminal/create', { id, name: term.name, cwd: toFsPath(options.cwd), shellPath: options.shellPath, shellArgs: options.shellArgs, hidden: !!options.hideFromUser });
  setImmediate(() => emitters.termOpen.fire(term));
  return term;
}

// ---------------------------------------------------------------- editors
async function applyEdits(uri, ops) {
  return request('editor/applyEdits', { uri: uri.toString(), edits: ops.map((o) => ({ range: { start: { line: o.range.start.line, character: o.range.start.character }, end: { line: o.range.end.line, character: o.range.end.character } }, text: o.text })) });
}
function toSelection(s) { return new Selection(new Position(s.anchor.line, s.anchor.character), new Position(s.active.line, s.active.character)); }
function makeEditor(doc, selections) {
  const editor = {
    document: doc, selections, options: { tabSize: 4, insertSpaces: true, cursorStyle: 1, lineNumbers: 1 }, viewColumn: ViewColumn.One, visibleRanges: [new Range(0, 0, 0, 0)],
    get selection() { return this.selections[0]; }, set selection(s) { this.selections = [s]; },
    async edit(callback) {
      const ops = []; const range = (r) => (r instanceof Range ? r : new Range(r, r));
      callback({ replace: (r, t) => ops.push({ range: range(r), text: t }), insert: (p, t) => ops.push({ range: new Range(p, p), text: t }), delete: (r) => ops.push({ range: r, text: '' }), setEndOfLine() {} });
      return ops.length ? applyEdits(doc.uri, ops) : true;
    },
    async insertSnippet(snippet, location) {
      const text = (snippet.value || String(snippet)).replace(/\$\{\d+:([^}]*)\}|\$\{\d+\}|\$\d+/g, (_, d) => d || '');
      const at = location || this.selection; const r = at instanceof Range ? at : new Range(at, at);
      return applyEdits(doc.uri, [{ range: r, text }]);
    },
    revealRange(range) { notify('editor/reveal', { uri: doc.uri.toString(), line: range.start.line, character: range.start.character }); },
    setDecorations(type, items) { setDecorations(doc, type, items); }, show() {}, hide() {},
  };
  return editor;
}

// ---------------------------------------------------------------- decorations
// A decoration type's style goes to the app once (again after a theme change); setDecorations sends ranges with it.
// Theme colours are resolved here, from the colours extensions contribute and VS Code's defaults.
const decorationTypes = new Map();
let decorationCounter = 0;
const BUILTIN_COLORS = {
  'editorError.foreground': ['#F14C4C', '#E51400'], 'editorWarning.foreground': ['#CCA700', '#BF8803'], 'editorInfo.foreground': ['#3794FF', '#1A85FF'],
  'editorHint.foreground': ['#EEEEEEB3', '#6C6C6C'], 'editor.foreground': ['#CCCCCC', '#3B3B3B'], 'editor.background': ['#1F1F1F', '#FFFFFF'],
  'errorForeground': ['#F85149', '#F85149'], 'descriptionForeground': ['#9D9D9D', '#3B3B3B'], 'foreground': ['#CCCCCC', '#3B3B3B'],
  'editorLineNumber.foreground': ['#6E7681', '#6E7681'], 'editor.selectionBackground': ['#264F78', '#ADD6FF'],
  'editor.findMatchHighlightBackground': ['#EA5C0055', '#EA5C0055'], 'editor.wordHighlightBackground': ['#575757B8', '#57575740'],
  'editor.wordHighlightStrongBackground': ['#004972B8', '#0E639C40'], 'editor.rangeHighlightBackground': ['#FFFFFF0B', '#FDFF0033'],
  'editor.lineHighlightBackground': ['#FFFFFF0A', '#0000000A'], 'editorCodeLens.foreground': ['#999999', '#919191'],
  'editorInlayHint.foreground': ['#969696', '#969696'], 'editorInlayHint.background': ['#8B949E33', '#8B949E33'],
  'textLink.foreground': ['#4DAAFC', '#005FB8'], 'editorGhostText.foreground': ['#FFFFFF56', '#00000077'],
  'gitDecoration.addedResourceForeground': ['#81B88B', '#587C0C'], 'gitDecoration.modifiedResourceForeground': ['#E2C08D', '#895503'],
  'gitDecoration.deletedResourceForeground': ['#C74E39', '#AD0707'], 'gitDecoration.untrackedResourceForeground': ['#73C991', '#007100'],
  'editorBracketMatch.background': ['#0064001A', '#0064001A'], 'editorUnnecessaryCode.opacity': ['#000000AA', '#00000077'],
  'editorOverviewRuler.errorForeground': ['#FF1212B3', '#FF1212B3'], 'editorOverviewRuler.warningForeground': ['#CCA700', '#BF8803'],
  'minimap.errorHighlight': ['#FF1212B3', '#FF1212B3'], 'minimap.warningHighlight': ['#CCA700', '#BF8803'],
};
let contributedColors = null;
function themeColorValue(id, dark, depth = 0) {
  if (depth > 5) return undefined;
  if (!contributedColors) {
    contributedColors = new Map();
    for (const ext of state.extensions) for (const c of ((ext.packageJSON.contributes || {}).colors || [])) if (c && c.id) contributedColors.set(c.id, c.defaults || {});
  }
  const defaults = contributedColors.get(id);
  if (defaults) {
    const v = dark ? (defaults.dark ?? defaults.highContrast) : (defaults.light ?? defaults.highContrastLight);
    if (typeof v === 'string') return /^(#|rgb|hsl)/i.test(v) ? v : themeColorValue(v, dark, depth + 1);
    return undefined;
  }
  const builtin = BUILTIN_COLORS[id];
  return builtin ? builtin[dark ? 0 : 1] : undefined;
}
function resolveColor(value, dark) {
  if (value == null) return undefined;
  if (typeof value === 'string') return value;
  if (value instanceof ThemeColor || typeof value.id === 'string') return themeColorValue(value.id, dark);
  return undefined;
}
const isDarkTheme = () => colorThemeKind() !== ColorThemeKind.Light && colorThemeKind() !== ColorThemeKind.HighContrastLight;
function mergedThemable(options) {
  const dark = isDarkTheme(); const variant = (options && options[dark ? 'dark' : 'light']) || {};
  const out = Object.assign({}, options, variant);
  for (const k of ['before', 'after']) if ((options && options[k]) || variant[k]) out[k] = Object.assign({}, options && options[k], variant[k]);
  return out;
}
function serializeAttachment(a, dark) {
  if (!a) return undefined;
  const text = a.contentText == null ? undefined : String(a.contentText);
  return { contentText: text, color: resolveColor(a.color, dark), backgroundColor: resolveColor(a.backgroundColor, dark), fontStyle: a.fontStyle, fontWeight: a.fontWeight,
    margin: a.margin, border: a.border, borderColor: resolveColor(a.borderColor, dark), textDecoration: a.textDecoration, width: a.width, height: a.height };
}
function serializeDecorationStyle(options) {
  const dark = isDarkTheme(); const o = mergedThemable(options); const c = (v) => resolveColor(v, dark);
  return { backgroundColor: c(o.backgroundColor), color: c(o.color), border: o.border, borderColor: c(o.borderColor), borderStyle: o.borderStyle, borderWidth: o.borderWidth,
    borderRadius: o.borderRadius, outline: o.outline, outlineColor: c(o.outlineColor), textDecoration: o.textDecoration, fontWeight: o.fontWeight, fontStyle: o.fontStyle,
    opacity: o.opacity, isWholeLine: !!o.isWholeLine, before: serializeAttachment(o.before, dark), after: serializeAttachment(o.after, dark) };
}
function createDecorationType(options) {
  const key = `TextEditorDecorationType${++decorationCounter}`;
  decorationTypes.set(key, options);
  notify('decorations/type', { key, style: serializeDecorationStyle(options) });
  return { key, dispose() { if (decorationTypes.delete(key)) notify('decorations/disposeType', { key }); } };
}
function resendDecorationTypes() { for (const [key, options] of decorationTypes) notify('decorations/type', { key, style: serializeDecorationStyle(options) }); }
const serializeRange = (r) => ({ start: { line: r.start.line, character: r.start.character }, end: { line: r.end.line, character: r.end.character } });
function hoverText(h) { if (!h) return undefined; const one = (m) => (typeof m === 'string' ? m : m && m.value !== undefined ? String(m.value) : ''); return (Array.isArray(h) ? h.map(one) : [one(h)]).filter(Boolean).join('\n\n') || undefined; }
function setDecorations(doc, type, items) {
  if (!type || !decorationTypes.has(type.key) || doc.isClosed) return;
  const dark = isDarkTheme(); const list = [];
  for (const it of (items || []).slice(0, 5000)) {
    if (!it) continue;
    const isRange = it.start && it.end && !it.range; const range = isRange ? it : it.range;
    if (!range || !range.start || !range.end) continue;
    const entry = { range: serializeRange(range) };
    if (!isRange) {
      if (it.renderOptions) { const ro = mergedThemable(it.renderOptions); entry.before = serializeAttachment(ro.before, dark); entry.after = serializeAttachment(ro.after, dark); }
      entry.hover = hoverText(it.hoverMessage);
    }
    list.push(entry);
  }
  notify('decorations/set', { uri: doc.uri.toString(), key: type.key, items: list });
}

// ---------------------------------------------------------------- code actions and code lenses
// Actions and lenses stay here (their arguments are live objects); the app gets ids to run them by.
const codeActionStore = new Map();
const codeLensStore = new Map();
let codeItemCounter = 0;
const stripIcons = (t) => String(t || '').replace(/\$\([\w~-]+\)\s*/g, '').trim();
const rangesOverlap = (a, b) => !(a.end.line < b.start.line || (a.end.line === b.start.line && a.end.character < b.start.character) || b.end.line < a.start.line || (b.end.line === a.start.line && b.end.character < a.start.character));

// ---------------------------------------------------------------- tree views
function registerTree(viewId, provider) {
  const tree = { provider, handles: new Map(), byElement: new Map(), next: 1 };
  treeViews.set(viewId, tree);
  if (provider.onDidChangeTreeData) provider.onDidChangeTreeData(() => notify('tree/refresh', { viewId }));
  return tree;
}
function iconInfo(icon) {
  if (!icon) return null;
  if (icon instanceof ThemeIcon) return { kind: 'theme', id: icon.id };
  if (typeof icon === 'string') return { kind: 'file', path: icon };
  if (icon.fsPath) return { kind: 'file', path: icon.fsPath };
  const pick = icon.dark || icon.light; return pick ? { kind: 'file', path: toFsPath(pick) } : null;
}
const plainText = (v) => (v == null ? undefined : typeof v === 'string' ? v : v.value !== undefined ? v.value : v.label);
async function treeChildren(viewId, handle) {
  await activateByEvent(`onView:${viewId}`);
  const tree = treeViews.get(viewId); if (!tree) return [];
  const parent = handle == null ? undefined : tree.handles.get(handle);
  const children = (await tree.provider.getChildren(parent)) || [];
  const items = [];
  for (const child of children.slice(0, 5000)) {
    let item = await tree.provider.getTreeItem(child);
    if (tree.provider.resolveTreeItem && item) { try { item = (await tree.provider.resolveTreeItem(item, child, new CancellationTokenSource().token)) || item; } catch (_) { /* keep */ } }
    let h = tree.byElement.get(child); if (h === undefined) { h = tree.next++; tree.byElement.set(child, h); tree.handles.set(h, child); }
    const label = typeof item.label === 'string' ? item.label : item.label && item.label.label !== undefined ? item.label.label : item.resourceUri ? path.basename(item.resourceUri.path) : '';
    items.push({ handle: h, label, description: typeof item.description === 'string' ? item.description : undefined, tooltip: plainText(item.tooltip), collapsible: item.collapsibleState ?? 0, icon: iconInfo(item.iconPath), hasCommand: !!item.command, contextValue: item.contextValue });
  }
  return items;
}

const window = {
  showInformationMessage: (m, ...a) => showMessage('info', m, a), showWarningMessage: (m, ...a) => showMessage('warning', m, a), showErrorMessage: (m, ...a) => showMessage('error', m, a),
  createOutputChannel, createStatusBarItem,
  setStatusBarMessage(text, hideAfter) { const item = createStatusBarItem(StatusBarAlignment.Left, 1000); item.text = String(text); item.show(); let timer; if (typeof hideAfter === 'number') timer = setTimeout(() => item.dispose(), hideAfter); return new Disposable(() => { clearTimeout(timer); item.dispose(); }); },
  async showQuickPick(items, options) { const list = ((await items) || []).filter((i) => i && i.kind !== QuickPickItemKind.Separator); const labels = list.map((i) => (typeof i === 'string' ? i : i.label)); const picked = await request('window/showQuickPick', { items: labels, placeHolder: options && options.placeHolder, canPickMany: !!(options && options.canPickMany) }); if (picked == null) return undefined; return options && options.canPickMany ? picked.map((l) => list[labels.indexOf(l)]) : list[labels.indexOf(picked)]; },
  async showInputBox(options) { const v = await request('window/showInputBox', { prompt: options && options.prompt, value: options && options.value, placeHolder: options && options.placeHolder }); return v == null ? undefined : v; },
  async showTextDocument(arg) { const uri = arg && arg.uri ? arg.uri : arg; await request('window/openDocument', { uri: uri.toString() }); return undefined; },
  async withProgress(options, task) { const token = new CancellationTokenSource().token; return task({ report() {} }, token); },
  get activeTextEditor() { return state.activeEditor; }, get visibleTextEditors() { return state.activeEditor ? [state.activeEditor] : []; },
  get activeTerminal() { return [...terminals.values()].pop(); }, get terminals() { return [...terminals.values()]; }, state: { focused: true },
  onDidChangeActiveTextEditor: emitters.activeEditor.event, onDidChangeVisibleTextEditors: emitters.visibleEditors.event, onDidChangeTextEditorSelection: emitters.selection.event,
  onDidChangeWindowState: new EventEmitter().event, onDidOpenTerminal: emitters.termOpen.event, onDidCloseTerminal: emitters.termClose.event, onDidChangeActiveTerminal: emitters.activeTerm.event,
  createTerminal,
  createTextEditorDecorationType(options) { return createDecorationType(options || {}); },
  createWebviewPanel,
  tabGroups,
  onDidChangeTextEditorVisibleRanges: new EventEmitter().event, onDidChangeTextEditorOptions: new EventEmitter().event, onDidChangeTextEditorViewColumn: new EventEmitter().event,
  registerWebviewPanelSerializer() { return new Disposable(() => {}); },
  registerTreeDataProvider(viewId, provider) { registerTree(viewId, provider); return new Disposable(() => treeViews.delete(viewId)); },
  createTreeView(viewId, options) { registerTree(viewId, options.treeDataProvider); return { dispose() { treeViews.delete(viewId); }, onDidChangeSelection: new EventEmitter().event, onDidChangeVisibility: new EventEmitter().event, onDidExpandElement: new EventEmitter().event, onDidCollapseElement: new EventEmitter().event, onDidChangeCheckboxState: new EventEmitter().event, reveal: async () => {}, selection: [], visible: true, title: undefined, description: undefined, message: undefined, badge: undefined }; },
  registerWebviewViewProvider(viewType, provider, options) { viewProviders.set(viewType, { provider, options: options && options.webviewOptions }); return new Disposable(() => viewProviders.delete(viewType)); },
  registerCustomEditorProvider() { return new Disposable(() => {}); }, registerUriHandler() { return new Disposable(() => {}); }, registerFileDecorationProvider() { return new Disposable(() => {}); },
  async showOpenDialog(o = {}) { const r = await request('window/showOpenDialog', { canSelectFiles: o.canSelectFiles !== false, canSelectFolders: !!o.canSelectFolders, canSelectMany: !!o.canSelectMany, title: o.title, openLabel: o.openLabel, defaultPath: o.defaultUri && o.defaultUri.fsPath }); return r ? r.map((p) => Uri.file(p)) : undefined; },
  async showSaveDialog(o = {}) { const r = await request('window/showSaveDialog', { title: o.title, saveLabel: o.saveLabel, defaultPath: o.defaultUri && o.defaultUri.fsPath }); return r ? Uri.file(r) : undefined; },
  async showWorkspaceFolderPick() { return workspace.workspaceFolders && workspace.workspaceFolders[0]; },
  createQuickPick, createInputBox,
  get activeColorTheme() { return { kind: colorThemeKind() }; }, onDidChangeActiveColorTheme: emitters.theme.event,
  activeNotebookEditor: undefined, visibleNotebookEditors: [], onDidChangeActiveNotebookEditor: new EventEmitter().event, onDidChangeVisibleNotebookEditors: new EventEmitter().event,
  onDidChangeNotebookEditorSelection: new EventEmitter().event, onDidChangeNotebookEditorVisibleRanges: new EventEmitter().event,
  onDidChangeTerminalState: new EventEmitter().event, onDidWriteTerminalData: new EventEmitter().event, onDidChangeTerminalShellIntegration: new EventEmitter().event,
  onDidStartTerminalShellExecution: new EventEmitter().event, onDidEndTerminalShellExecution: new EventEmitter().event,
  registerTerminalLinkProvider() { return new Disposable(() => {}); }, registerTerminalProfileProvider() { return new Disposable(() => {}); },
  registerExternalUriOpener() { return new Disposable(() => {}); },
};

// The app's appearance arrives as workbench.colorTheme (see ExtensionHostModel), as in VS Code where it names the theme.
function colorThemeKind() { return /light/i.test(String(settingValue('workbench.colorTheme').value)) ? ColorThemeKind.Light : ColorThemeKind.Dark; }

// createQuickPick / createInputBox: the controller objects extensions configure, shown with the app's quick pick and
// input box. Events fire in VS Code's order (change selection, accept, then hide).
function quickInputBase() {
  const hide = new EventEmitter(); const accept = new EventEmitter(); const changeValue = new EventEmitter(); const button = new EventEmitter();
  return { title: undefined, step: undefined, totalSteps: undefined, enabled: true, busy: false, ignoreFocusOut: false, value: '', placeholder: undefined, buttons: [],
    onDidHide: hide.event, onDidAccept: accept.event, onDidChangeValue: changeValue.event, onDidTriggerButton: button.event, _hide: hide, _accept: accept, _changeValue: changeValue, _shown: false };
}
function createQuickPick() {
  const q = quickInputBase(); const selection = new EventEmitter(); const active = new EventEmitter();
  Object.assign(q, { items: [], activeItems: [], selectedItems: [], canSelectMany: false, matchOnDescription: false, matchOnDetail: false, keepScrollPosition: false, sortByLabel: true,
    onDidChangeSelection: selection.event, onDidChangeActive: active.event, onDidTriggerItemButton: new EventEmitter().event });
  q.show = () => {
    if (q._shown) return; q._shown = true;
    setImmediate(async () => {
      const items = (q.items || []).filter((i) => i && i.kind !== QuickPickItemKind.Separator); const labels = items.map((i) => i.label);
      let picked = null;
      try { picked = await request('window/showQuickPick', { items: labels, placeHolder: q.placeholder || q.title, canPickMany: !!q.canSelectMany }); } catch (_) { /* treated as cancel */ }
      if (!q._shown) return;
      const chosen = picked == null ? [] : (Array.isArray(picked) ? picked : [picked]).map((l) => items[labels.indexOf(l)]).filter(Boolean);
      if (chosen.length) { q.activeItems = chosen; q.selectedItems = chosen; active.fire(chosen); selection.fire(chosen); q._accept.fire(); }
      q._shown = false; q._hide.fire();
    });
  };
  q.hide = () => { if (q._shown) { q._shown = false; q._hide.fire(); } };
  q.dispose = () => { q.hide(); };
  return q;
}
function createInputBox() {
  const q = quickInputBase(); Object.assign(q, { prompt: undefined, password: false, validationMessage: undefined, valueSelection: undefined });
  q.show = () => {
    if (q._shown) return; q._shown = true;
    setImmediate(async () => {
      let value = null;
      try { value = await request('window/showInputBox', { prompt: q.prompt || q.title, value: q.value, placeHolder: q.placeholder, password: !!q.password }); } catch (_) { /* cancel */ }
      if (!q._shown) return;
      if (value != null) { q.value = String(value); q._changeValue.fire(q.value); q._accept.fire(); }
      q._shown = false; q._hide.fire();
    });
  };
  q.hide = () => { if (q._shown) { q._shown = false; q._hide.fire(); } };
  q.dispose = () => { q.hide(); };
  return q;
}

const workspace = {
  get workspaceFolders() { return state.root ? [{ uri: Uri.file(state.root), name: path.basename(state.root), index: 0 }] : undefined; },
  get rootPath() { return state.root || undefined; },
  get name() { return state.root ? path.basename(state.root) : undefined; },
  get textDocuments() { return [...state.documents.values()]; },
  isTrusted: true, notebookDocuments: [],
  getConfiguration, onDidChangeConfiguration: emitters.config.event,
  onDidOpenTextDocument: emitters.openDoc.event, onDidChangeTextDocument: emitters.changeDoc.event, onDidCloseTextDocument: emitters.closeDoc.event, onDidSaveTextDocument: emitters.saveDoc.event,
  onWillSaveTextDocument: new EventEmitter().event, onDidChangeWorkspaceFolders: emitters.folders.event, onDidGrantWorkspaceTrust: new EventEmitter().event,
  onDidCreateFiles: new EventEmitter().event, onDidDeleteFiles: new EventEmitter().event, onDidRenameFiles: new EventEmitter().event,
  getWorkspaceFolder(uri) { return state.root && uri.fsPath.startsWith(state.root) ? workspace.workspaceFolders[0] : undefined; },
  asRelativePath(p, includeFolder) { const full = typeof p === 'string' ? p : p.fsPath; if (!state.root || !full.startsWith(state.root + '/')) return full; const rel = full.slice(state.root.length + 1); return includeFolder ? `${path.basename(state.root)}/${rel}` : rel; },
  async openTextDocument(arg) {
    const uri = typeof arg === 'string' ? Uri.file(arg) : arg && arg.scheme ? arg : arg && arg.uri;
    if (!uri) return makeDocument({ uri: `untitled:Untitled-${++webviewCounter}`, languageId: (arg && arg.language) || 'plaintext', version: 1, text: (arg && arg.content) || '' });
    const open = state.documents.get(uri.toString()); if (open) return open;
    const text = fs.readFileSync(uri.fsPath, 'utf8');
    return makeDocument({ uri: uri.toString(), languageId: 'plaintext', version: 0, text });
  },
  async findFiles(include, exclude, maxResults) {
    const { base, glob } = globBase(include); if (!base) return []; const re = globToRegExp(glob);
    const ex = exclude === null ? null : exclude === undefined ? globToRegExp('**/{.git,node_modules}/**') : globToRegExp(globBase(exclude).glob);
    const out = [];
    walk(base, (full, isDir) => { const rel = path.relative(base, full).split(path.sep).join('/'); if (ex && ex.test(rel + (isDir ? '/' : ''))) return isDir ? false : undefined; if (!isDir && re.test(rel)) out.push(Uri.file(full)); if (maxResults && out.length >= maxResults) return false; return undefined; }, { count: 0, max: 200000 }, new Set(ex === null ? [] : ['.git', 'node_modules']));
    return maxResults ? out.slice(0, maxResults) : out;
  },
  async applyEdit(edit) { let ok = true; for (const [uri, edits] of edit.entries()) ok = (await applyEdits(uri, edits.map((e) => ({ range: e.range, text: e.newText })))) && ok; return ok; },
  createFileSystemWatcher(pattern, ignoreCreate, ignoreChange, ignoreDelete) {
    const created = new EventEmitter(); const changed = new EventEmitter(); const deleted = new EventEmitter();
    const { base, glob } = globBase(pattern); const re = globToRegExp(glob); let watcher;
    try {
      if (base && fs.existsSync(base)) watcher = fs.watch(base, { recursive: true }, (event, name) => {
        if (!name) return; const rel = String(name).split(path.sep).join('/'); if (!re.test(rel) || /(^|\/)(\.git|node_modules)\//.test(rel)) return;
        const full = path.join(base, name); const uri = Uri.file(full); const exists = fs.existsSync(full);
        if (event === 'rename') { if (exists && !ignoreCreate) created.fire(uri); else if (!exists && !ignoreDelete) deleted.fire(uri); } else if (!ignoreChange) changed.fire(uri);
      });
    } catch (e) { log('Extension Host', `File watcher failed: ${e.message}`); }
    return { onDidCreate: created.event, onDidChange: changed.event, onDidDelete: deleted.event, ignoreCreateEvents: !!ignoreCreate, ignoreChangeEvents: !!ignoreChange, ignoreDeleteEvents: !!ignoreDelete, dispose() { if (watcher) watcher.close(); } };
  },
  registerTextDocumentContentProvider() { return new Disposable(() => {}); }, registerFileSystemProvider() { return new Disposable(() => {}); }, registerTaskProvider() { return new Disposable(() => {}); },
  fs: fileSystemApi(),
  get workspaceFile() { return undefined; },
  onWillCreateFiles: new EventEmitter().event, onWillDeleteFiles: new EventEmitter().event, onWillRenameFiles: new EventEmitter().event,
  onDidOpenNotebookDocument: new EventEmitter().event, onDidCloseNotebookDocument: new EventEmitter().event, onDidChangeNotebookDocument: new EventEmitter().event,
  onDidSaveNotebookDocument: new EventEmitter().event, onDidChangeWorkspaceTrust: new EventEmitter().event,
};

// vscode.workspace.fs: errors are FileSystemErrors (as in VS Code), and options such as overwrite/create are honoured.
function fileSystemApi() {
  const guard = (fn) => async (uri, ...rest) => { try { return await fn(uri, ...rest); } catch (e) { throw FileSystemError.fromNode(e, uri); } };
  const typeOf = (s) => (s.isSymbolicLink() ? FileType.SymbolicLink : 0) | (s.isDirectory() ? FileType.Directory : s.isFile() ? FileType.File : FileType.Unknown);
  return {
    readFile: guard(async (u) => new Uint8Array(await fs.promises.readFile(u.fsPath))),
    writeFile: guard(async (u, c) => { await fs.promises.mkdir(path.dirname(u.fsPath), { recursive: true }); await fs.promises.writeFile(u.fsPath, c); }),
    stat: guard(async (u) => {
      const l = await fs.promises.lstat(u.fsPath); const s = l.isSymbolicLink() ? await fs.promises.stat(u.fsPath).catch(() => l) : l;
      return { type: (l.isSymbolicLink() ? FileType.SymbolicLink : 0) | (s.isDirectory() ? FileType.Directory : s.isFile() ? FileType.File : FileType.Unknown), ctime: s.ctimeMs, mtime: s.mtimeMs, size: s.size, permissions: (s.mode & 0o200) ? undefined : 1 };
    }),
    readDirectory: guard(async (u) => (await fs.promises.readdir(u.fsPath, { withFileTypes: true })).map((d) => [d.name, typeOf(d)])),
    createDirectory: guard(async (u) => { await fs.promises.mkdir(u.fsPath, { recursive: true }); }),
    delete: guard(async (u, o) => { await fs.promises.lstat(u.fsPath); await fs.promises.rm(u.fsPath, { recursive: !!(o && o.recursive), force: true }); }),
    rename: guard(async (a, b, o) => { if (!(o && o.overwrite) && fs.existsSync(b.fsPath)) throw FileSystemError.FileExists(b); await fs.promises.rename(a.fsPath, b.fsPath); }),
    copy: guard(async (a, b, o) => { if (!(o && o.overwrite) && fs.existsSync(b.fsPath)) throw FileSystemError.FileExists(b); await fs.promises.cp(a.fsPath, b.fsPath, { recursive: true, force: true }); }),
    isWritableFileSystem: (scheme) => (scheme === 'file' ? true : undefined),
  };
}

const languages = {
  registerCompletionItemProvider(selector, provider, ...triggers) { const entry = { selector, provider, triggers }; providers.completion.push(entry); return new Disposable(() => { providers.completion = providers.completion.filter((e) => e !== entry); }); },
  registerHoverProvider(selector, provider) { const entry = { selector, provider }; providers.hover.push(entry); return new Disposable(() => { providers.hover = providers.hover.filter((e) => e !== entry); }); },
  registerDocumentFormattingEditProvider(selector, provider) { const entry = { selector, provider }; providers.format.push(entry); return new Disposable(() => { providers.format = providers.format.filter((e) => e !== entry); }); },
  registerDefinitionProvider(selector, provider) { const entry = { selector, provider }; providers.definition.push(entry); return new Disposable(() => { providers.definition = providers.definition.filter((e) => e !== entry); }); },
  createDiagnosticCollection(name = 'default') {
    const store = new Map();
    diagnosticCollections.set(name, store);
    const publish = (uri) => {
      const diags = (store.get(uri.toString()) || { diagnostics: [] }).diagnostics;
      notify('diagnostics/publish', { uri: uri.toString(), owner: name, diagnostics: diags.map((d) => ({ range: { start: { line: d.range.start.line, character: d.range.start.character }, end: { line: d.range.end.line, character: d.range.end.character } }, severity: d.severity ?? 0, message: d.message, source: d.source || name, code: d.code && typeof d.code === 'object' ? String(d.code.value) : d.code === undefined ? undefined : String(d.code) })) });
      diagnosticChangeEmitter.fire({ uris: [uri] });
    };
    return {
      name,
      set(a, b) { if (Array.isArray(a)) { for (const [uri, list] of a) { store.set(uri.toString(), { uri, diagnostics: list || [] }); publish(uri); } } else { store.set(a.toString(), { uri: a, diagnostics: b || [] }); publish(a); } },
      delete(uri) { store.delete(uri.toString()); notify('diagnostics/publish', { uri: uri.toString(), owner: name, diagnostics: [] }); diagnosticChangeEmitter.fire({ uris: [uri] }); },
      clear() { const uris = [...store.values()].map((v) => v.uri); for (const uri of uris) notify('diagnostics/publish', { uri: uri.toString(), owner: name, diagnostics: [] }); store.clear(); if (uris.length) diagnosticChangeEmitter.fire({ uris }); },
      forEach(cb) { for (const { uri, diagnostics } of [...store.values()]) cb(uri, diagnostics, this); },
      [Symbol.iterator]() { return [...store.values()].map(({ uri, diagnostics }) => [uri, diagnostics])[Symbol.iterator](); },
      get(uri) { return (store.get(uri.toString()) || {}).diagnostics; }, has(uri) { return store.has(uri.toString()); }, dispose() { this.clear(); diagnosticCollections.delete(name); },
    };
  },
  getDiagnostics(uri) {
    if (uri) {
      const key = (typeof uri === 'string' ? Uri.parse(uri) : uri).toString();
      const out = [];
      for (const store of diagnosticCollections.values()) { const entry = store.get(key); if (entry) out.push(...entry.diagnostics); }
      return out;
    }
    const byUri = new Map();
    for (const store of diagnosticCollections.values()) {
      for (const [key, entry] of store.entries()) {
        if (!byUri.has(key)) byUri.set(key, [entry.uri, []]);
        byUri.get(key)[1].push(...entry.diagnostics);
      }
    }
    return [...byUri.values()];
  }, async getLanguages() { return [...new Set([...state.documents.values()].map((d) => d.languageId))]; },
  setLanguageConfiguration() { return new Disposable(() => {}); }, setTextDocumentLanguage: async (d) => d, match: (selector, doc) => selectorScore(selector, doc),
  onDidChangeDiagnostics: diagnosticChangeEmitter.event,
  createLanguageStatusItem(id, selector) { return { id, selector, name: undefined, text: '', detail: undefined, severity: LanguageStatusSeverity.Information, command: undefined, busy: false, accessibilityInformation: undefined, dispose() {} }; },
};
// Every other register*Provider just records nothing and returns a Disposable.
languages.registerCodeActionsProvider = (selector, provider) => { const entry = { selector, provider }; providers.codeAction.push(entry); return new Disposable(() => { providers.codeAction = providers.codeAction.filter((e) => e !== entry); }); };
languages.registerCodeLensProvider = (selector, provider) => {
  const entry = { selector, provider }; providers.codeLens.push(entry);
  const sub = provider.onDidChangeCodeLenses ? provider.onDidChangeCodeLenses(() => notify('codeLens/changed', {})) : undefined;
  return new Disposable(() => { providers.codeLens = providers.codeLens.filter((e) => e !== entry); if (sub) sub.dispose(); });
};
for (const name of ['registerDocumentRangeFormattingEditProvider', 'registerOnTypeFormattingEditProvider', 'registerRenameProvider', 'registerDocumentSymbolProvider', 'registerWorkspaceSymbolProvider', 'registerReferenceProvider', 'registerImplementationProvider', 'registerTypeDefinitionProvider', 'registerDeclarationProvider', 'registerDocumentHighlightProvider', 'registerDocumentLinkProvider', 'registerColorProvider', 'registerFoldingRangeProvider', 'registerSelectionRangeProvider', 'registerSignatureHelpProvider', 'registerInlayHintsProvider', 'registerInlineCompletionItemProvider', 'registerDocumentSemanticTokensProvider', 'registerDocumentRangeSemanticTokensProvider', 'registerLinkedEditingRangeProvider', 'registerEvaluatableExpressionProvider', 'registerInlineValuesProvider', 'registerCallHierarchyProvider', 'registerTypeHierarchyProvider', 'registerDocumentDropEditProvider']) {
  languages[name] = () => new Disposable(() => {});
}

function selectorScore(selector, doc) {
  const list = Array.isArray(selector) ? selector : [selector];
  let best = 0;
  for (const s of list) {
    if (typeof s === 'string') { if (s === '*') best = Math.max(best, 5); else if (s === doc.languageId) best = Math.max(best, 10); continue; }
    if (s.language && s.language !== doc.languageId && s.language !== '*') continue;
    if (s.scheme && s.scheme !== doc.uri.scheme && s.scheme !== '*') continue;
    best = Math.max(best, s.language && s.language !== '*' ? 10 : 5);
  }
  return best;
}

const env = {
  appName: 'Ulna', appRoot: '', appHost: 'desktop', language: 'en', uriScheme: 'ulna', machineId: crypto.createHash('sha1').update(os.hostname()).digest('hex'),
  sessionId: crypto.randomUUID(), shell: process.env.SHELL || '/bin/zsh', uiKind: UIKind.Desktop, isTelemetryEnabled: false, isNewAppInstall: false, remoteName: undefined,
  onDidChangeTelemetryEnabled: new EventEmitter().event, onDidChangeShell: new EventEmitter().event,
  createTelemetryLogger() { return { logUsage() {}, logError() {}, dispose() {}, onDidChangeEnableStates: new EventEmitter().event, isUsageEnabled: false, isErrorsEnabled: false }; },
  logLevel: 3, onDidChangeLogLevel: new EventEmitter().event,
  clipboard: { readText: async () => request('env/clipboardRead', {}), writeText: async (t) => request('env/clipboardWrite', { text: String(t) }) },
  openExternal: async (uri) => request('env/openExternal', { url: uri.toString() }).then(() => true),
  asExternalUri: async (u) => u,
};

// VS Code's install folder, as extensions expect to find it under env.appRoot: they read product.json, and search
// extensions (Todo Tree, …) run the ripgrep VS Code ships at node_modules/@vscode/ripgrep/bin/rg. Ulna links the
// user's own rg there when it is on PATH. Never throws: without it env.appRoot is just an empty folder.
function prepareAppRoot(root) {
  try {
    fs.mkdirSync(root, { recursive: true });
    fs.writeFileSync(path.join(root, 'product.json'), JSON.stringify({ nameShort: 'Ulna', nameLong: 'Ulna', applicationName: 'ulna', dataFolderName: '.ulna', urlProtocol: 'ulna', version: vscode.version }));
    fs.writeFileSync(path.join(root, 'package.json'), JSON.stringify({ name: 'ulna', version: vscode.version }));
    const rg = (process.env.PATH || '').split(':').map((d) => path.join(d, 'rg')).find((f) => { try { fs.accessSync(f, fs.constants.X_OK); return fs.statSync(f).isFile(); } catch (_) { return false; } });
    for (const folder of ['node_modules/@vscode/ripgrep/bin', 'node_modules.asar.unpacked/@vscode/ripgrep/bin', 'node_modules/vscode-ripgrep/bin', 'node_modules.asar.unpacked/vscode-ripgrep/bin']) {
      const link = path.join(root, folder, 'rg');
      try { fs.rmSync(link, { force: true }); } catch (_) { /* absent */ }
      if (rg) { fs.mkdirSync(path.dirname(link), { recursive: true }); fs.symlinkSync(rg, link); }
    }
  } catch (e) { log('Extension Host', `Could not prepare env.appRoot: ${e.message}`); }
  return root;
}

const extensionsApi = {
  get all() { return state.extensions.map((e) => e.api); },
  getExtension: (id) => { const e = state.extensions.find((x) => x.id.toLowerCase() === String(id).toLowerCase()); return e ? e.api : undefined; },
  onDidChange: emitters.extensions.event,
};


// ---------------------------------------------------------------- more API surface (enums and small classes)
const LanguageStatusSeverity = { Information: 0, Warning: 1, Error: 2 };
const TestRunProfileKind = { Run: 1, Debug: 2, Coverage: 3 };
const EnvironmentVariableMutatorType = { Replace: 1, Append: 2, Prepend: 3 };
const LogLevel = enumOf(['Off', 'Trace', 'Debug', 'Info', 'Warning', 'Error']);
const ColorThemeKind = { Light: 1, Dark: 2, HighContrast: 3, HighContrastLight: 4 };
const OverviewRulerLane = { Left: 1, Center: 2, Right: 4, Full: 7 };
const DecorationRangeBehavior = enumOf(['OpenOpen', 'ClosedClosed', 'OpenClosed', 'ClosedOpen']);
const TextEditorRevealType = enumOf(['Default', 'InCenter', 'InCenterIfOutsideViewport', 'AtTop']);
const TextEditorSelectionChangeKind = { Keyboard: 1, Mouse: 2, Command: 3 };
const TextEditorCursorStyle = enumOf(['Line', 'Block', 'Underline', 'LineThin', 'BlockOutline', 'UnderlineThin'], 1);
const TextEditorLineNumbersStyle = enumOf(['Off', 'On', 'Relative']);
const NotebookCellKind = { Markup: 1, Code: 2 };
const QuickPickItemKind = { Separator: -1, Default: 0 };
const TerminalExitReason = enumOf(['Unknown', 'Shutdown', 'Process', 'User', 'Extension']);
const TreeItemCheckboxState = { Unchecked: 0, Checked: 1 };
const InputBoxValidationSeverity = { Info: 1, Warning: 2, Error: 3 };
const FileChangeType = { Changed: 1, Created: 2, Deleted: 3 };
const DiagnosticTag = { Unnecessary: 1, Deprecated: 2 };
const CompletionItemTag = { Deprecated: 1 };
const SymbolTag = { Deprecated: 1 };
const InlayHintKind = { Type: 1, Parameter: 2 };
const FoldingRangeKind = { Comment: 1, Imports: 2, Region: 3 };
const TextDocumentChangeReason = { Undo: 1, Redo: 2 };
const CommentThreadCollapsibleState = { Collapsed: 0, Expanded: 1 };
const TaskScope = { Global: 1, Workspace: 2 };
const TaskRevealKind = { Always: 1, Silent: 2, Never: 3 };
const TaskPanelKind = { Shared: 1, Dedicated: 2, New: 3 };
const ExtensionKind = { UI: 1, Workspace: 2 };
const DebugConfigurationProviderTriggerKind = { Initial: 1, Dynamic: 2 };
const SignatureHelpTriggerKind = { Invoke: 1, TriggerCharacter: 2, ContentChange: 3 };
const CodeActionTriggerKind = { Invoke: 1, Automatic: 2 };
const TextDocumentSaveReasonDefault = { Manual: 1, AfterDelay: 2, FocusOut: 3 };
const ChatResultFeedbackKind = { Unhelpful: 0, Helpful: 1 };
class CancellationError extends Error { constructor() { super('Canceled'); this.name = 'Canceled'; } }
class DocumentSymbol { constructor(name, detail, kind, range, selectionRange) { Object.assign(this, { name, detail, kind, range, selectionRange, children: [] }); } }
class Color { constructor(red, green, blue, alpha) { Object.assign(this, { red, green, blue, alpha }); } }
class ColorInformation { constructor(range, color) { this.range = range; this.color = color; } }
class ColorPresentation { constructor(label) { this.label = label; } }
class FoldingRange { constructor(start, end, kind) { Object.assign(this, { start, end, kind }); } }
class CodeLens { constructor(range, command) { this.range = range; this.command = command; this.isResolved = !!command; } }
class SelectionRange { constructor(range, parent) { this.range = range; this.parent = parent; } }
class DocumentHighlight { constructor(range, kind) { this.range = range; this.kind = kind; } }
class DiagnosticRelatedInformation { constructor(location, message) { this.location = location; this.message = message; } }
class InlayHint { constructor(position, label, kind) { Object.assign(this, { position, label, kind }); } }
class InlayHintLabelPart { constructor(value) { this.value = value; } }
class SemanticTokensLegend { constructor(tokenTypes, tokenModifiers = []) { this.tokenTypes = tokenTypes; this.tokenModifiers = tokenModifiers; } }
class SemanticTokens { constructor(data, resultId) { this.data = data; this.resultId = resultId; } }
class SemanticTokensBuilder { constructor() { this.data = []; } push(...a) { this.data.push(...a); } build() { return new SemanticTokens(Uint32Array.from(this.data)); } }
class FileDecoration { constructor(badge, tooltip, color) { Object.assign(this, { badge, tooltip, color }); } }
class CodeActionKind {
  constructor(value) { this.value = value; }
  append(part) { return new CodeActionKind(this.value ? `${this.value}.${part}` : part); }
  contains(other) { return other.value === this.value || other.value.startsWith(this.value + '.'); }
  intersects(other) { return this.contains(other) || other.contains(this); }
  isEqual(other) { return other.value === this.value; }
}
Object.assign(CodeActionKind, { Empty: new CodeActionKind(''), QuickFix: new CodeActionKind('quickfix'), Refactor: new CodeActionKind('refactor'), RefactorExtract: new CodeActionKind('refactor.extract'),
  RefactorInline: new CodeActionKind('refactor.inline'), RefactorRewrite: new CodeActionKind('refactor.rewrite'), Source: new CodeActionKind('source'),
  SourceOrganizeImports: new CodeActionKind('source.organizeImports'), SourceFixAll: new CodeActionKind('source.fixAll'), Notebook: new CodeActionKind('notebook') });
class ShellExecution { constructor(command, args, options) { Object.assign(this, { command, args, options }); } }
class ProcessExecution { constructor(process, args, options) { Object.assign(this, { process, args, options }); } }
class CustomExecution { constructor(callback) { this.callback = callback; } }
class Task { constructor(definition, scope, name, source, execution) { Object.assign(this, { definition, scope, name, source, execution }); } }
class NotebookCellOutputItem {
  constructor(data, mime) { this.data = data; this.mime = mime; }
  static error(e) { return new NotebookCellOutputItem(Buffer.from(JSON.stringify({ name: e && e.name, message: e && e.message, stack: e && e.stack })), 'application/vnd.code.notebook.error'); }
  static text(v, mime = 'text/plain') { return new NotebookCellOutputItem(Buffer.from(v), mime); }
  static json(v, mime = 'application/json') { return new NotebookCellOutputItem(Buffer.from(JSON.stringify(v)), mime); }
  static stdout(v) { return NotebookCellOutputItem.text(v, 'application/vnd.code.notebook.stdout'); }
  static stderr(v) { return NotebookCellOutputItem.text(v, 'application/vnd.code.notebook.stderr'); }
}
class NotebookCellOutput { constructor(items, metadata) { this.items = items; this.metadata = metadata; } }
class NotebookCellData { constructor(kind, value, languageId) { Object.assign(this, { kind, value, languageId }); } }
class NotebookData { constructor(cells) { this.cells = cells; } }
class NotebookRange { constructor(start, end) { this.start = start; this.end = end; } }
class DataTransferItem { constructor(value) { this.value = value; } async asString() { return String(this.value); } asFile() {} }
class DataTransfer { constructor() { this._m = new Map(); } get(k) { return this._m.get(k); } set(k, v) { this._m.set(k, v); } forEach(cb) { this._m.forEach((v, k) => cb(v, k, this)); } [Symbol.iterator]() { return this._m[Symbol.iterator](); } }
class CallHierarchyItem { constructor(kind, name, detail, uri, range, selectionRange) { Object.assign(this, { kind, name, detail, uri, range, selectionRange }); } }
class CallHierarchyIncomingCall { constructor(from, fromRanges) { this.from = from; this.fromRanges = fromRanges; } }
class CallHierarchyOutgoingCall { constructor(to, fromRanges) { this.to = to; this.fromRanges = fromRanges; } }
class TypeHierarchyItem { constructor(kind, name, detail, uri, range, selectionRange) { Object.assign(this, { kind, name, detail, uri, range, selectionRange }); } }
class SignatureHelp { constructor() { this.signatures = []; this.activeSignature = 0; this.activeParameter = 0; } }
class SignatureInformation { constructor(label, documentation) { this.label = label; this.documentation = documentation; this.parameters = []; } }
class ParameterInformation { constructor(label, documentation) { this.label = label; this.documentation = documentation; } }
class InlineCompletionItem { constructor(insertText, range, command) { Object.assign(this, { insertText, range, command }); } }
class InlineCompletionList { constructor(items) { this.items = items; } }
class LinkedEditingRanges { constructor(ranges, wordPattern) { this.ranges = ranges; this.wordPattern = wordPattern; } }
class EvaluatableExpression { constructor(range, expression) { this.range = range; this.expression = expression; } }
class InlineValueText { constructor(range, text) { this.range = range; this.text = text; } }
class InlineValueVariableLookup { constructor(range, variableName, caseSensitiveLookup = true) { Object.assign(this, { range, variableName, caseSensitiveLookup }); } }
class InlineValueEvaluatableExpression { constructor(range, expression) { this.range = range; this.expression = expression; } }
class DocumentDropEdit { constructor(insertText, title, kind) { Object.assign(this, { insertText, title, kind }); } }
class DocumentPasteEdit { constructor(insertText, title, kind) { Object.assign(this, { insertText, title, kind }); } }
class SnippetTextEdit { constructor(range, snippet) { this.range = range; this.snippet = snippet; } static replace(r, s) { return new SnippetTextEdit(r, s); } static insert(p, s) { return new SnippetTextEdit(new Range(p, p), s); } }
let breakpointCounter = 0;
class Breakpoint { constructor(enabled = true, condition, hitCondition, logMessage) { Object.assign(this, { id: `bp-${++breakpointCounter}`, enabled, condition, hitCondition, logMessage }); } }
class SourceBreakpoint extends Breakpoint { constructor(location, enabled, condition, hitCondition, logMessage) { super(enabled, condition, hitCondition, logMessage); this.location = location; } }
class FunctionBreakpoint extends Breakpoint { constructor(functionName, enabled, condition, hitCondition, logMessage) { super(enabled, condition, hitCondition, logMessage); this.functionName = functionName; } }
class DebugAdapterExecutable { constructor(command, args = [], options) { Object.assign(this, { command, args, options }); } }
class DebugAdapterServer { constructor(port, host) { this.port = port; this.host = host; } }
class DebugAdapterNamedPipeServer { constructor(path_) { this.path = path_; } }
class DebugAdapterInlineImplementation { constructor(implementation) { this.implementation = implementation; } }
class TestMessage { constructor(message) { this.message = message; } static diff(message, expected, actual) { return Object.assign(new TestMessage(message), { expectedOutput: expected, actualOutput: actual }); } }
class TestTag { constructor(id) { this.id = id; } }
class TerminalLink { constructor(startIndex, length, tooltip) { Object.assign(this, { startIndex, length, tooltip }); } }
class TerminalProfile { constructor(options) { this.options = options; } }
class TaskGroup { constructor(id, label) { this.id = id; this.label = label; this.isDefault = undefined; } }
Object.assign(TaskGroup, { Clean: new TaskGroup('clean', 'Clean'), Build: new TaskGroup('build', 'Build'), Rebuild: new TaskGroup('rebuild', 'Rebuild'), Test: new TaskGroup('test', 'Test') });
class LanguageModelError extends Error { static NoPermissions(m) { return Object.assign(new LanguageModelError(m), { code: 'NoPermissions' }); } static Blocked(m) { return Object.assign(new LanguageModelError(m), { code: 'Blocked' }); } static NotFound(m) { return Object.assign(new LanguageModelError(m), { code: 'NotFound' }); } }
ThemeIcon.File = new ThemeIcon('file'); ThemeIcon.Folder = new ThemeIcon('folder');
const DocumentHighlightKind = { Text: 0, Read: 1, Write: 2 };
const IndentAction = { None: 0, Indent: 1, IndentOutdent: 2, Outdent: 3 };
const QuickInputButtonLocation = { Title: 1, Inline: 2 };
const QuickInputButtons = { Back: { iconPath: new ThemeIcon('arrow-left') } };
const ShellQuoting = { Escape: 1, Strong: 2, Weak: 3 };
const TerminalLocation = { Panel: 1, Editor: 2 };
const InlineCompletionTriggerKind = { Invoke: 0, Automatic: 1 };
const NotebookCellStatusBarAlignment = { Left: 1, Right: 2 };
const NotebookControllerAffinity = { Default: 1, Preferred: 2 };
const NotebookEditorRevealType = { Default: 0, InCenter: 1, InCenterIfOutsideViewport: 2, AtTop: 3 };
const CommentThreadState = { Unresolved: 0, Resolved: 1 };
const CommentMode = { Editing: 0, Preview: 1 };
const DebugConsoleMode = { Separate: 0, MergeWithParent: 1 };
const LanguageModelChatMessageRole = { User: 1, Assistant: 2 };
const ExternalUriOpenerPriority = { None: 0, Option: 1, Default: 2, Preferred: 3 };
const MORE_API_NAMES = 'TabInputNotebookDiff TabInputTextMultiDiff TabInputChat TabInputTerminal NotebookEdit NotebookCellStatusBarItem NotebookDocumentChangeEvent NotebookControllerAffinity NotebookControllerAffinity2 NotebookEditorRevealType NotebookCellExecutionState TerminalOutputAnchor TerminalCompletionItem TerminalCompletionList TerminalShellType TerminalExitStatus TerminalEditorTabInput ChatErrorLevel ChatResponseCodeblockUriPart ChatResponseCodeCitationPart ChatResponseConfirmationPart ChatResponseMarkdownWithVulnerabilitiesPart ChatResponseTextEditPart ChatResponseNotebookEditPart ChatResponseWarningPart ChatResponseMovePart ChatResponseThinkingProgressPart ChatPrepareToolInvocationPart ChatReferenceBinaryData ChatReferenceDiagnostic ChatRequest ChatResult ChatVariableLevel ChatCopyKind ChatEditingSessionActionOutcome ChatSessionStatus LanguageModelChatToolMode LanguageModelToolExtensionSource LanguageModelToolMCPSource LanguageModelToolConfirmationMessages LanguageModelChatRequestHandleOptions PreparedToolInvocation McpHttpServerDefinition McpStdioServerDefinition McpServerDefinition ToolResultAudience TestCoverageCount FileCoverage StatementCoverage BranchCoverage DeclarationCoverage TestRunRequest2 TestMessageStackFrame TestResultSnapshot TextMergeConflict SourceControlInputBoxValidationType QuickDiffProvider IssueUriRequest IssueReporterData TelemetryTrustedValue ExtensionTerminalOptions ThemeIcon2 CommentAuthorInformation CommentReaction CommentThread2 CommentingRange InteractiveWindowOptions InteractiveEditorResponseFeedbackKind AccessibilityInformation PortAttributes PortAutoForwardAction TunnelPrivacyID TimelineItem WebviewEditorTabInput StatusBarItemAlignment InlineSuggestion InlineSuggestionList InlineCompletionDisplayLocationKind InlineCompletionEndOfLifeReasonKind InlineCompletionsDisposeReasonKind InlineEdit InlineEditTriggerKind DocumentPasteEdit DocumentPasteEditKind DocumentDropEditKind DocumentDropOrPasteEditKind DocumentPasteTriggerKind DocumentPasteProviderMetadata MultiDocumentHighlight LinkedEditingRangeProvider WorkspaceFoldersChangeEvent AuthenticationGetSessionPresentationOptions AuthenticationProviderAuthenticationSessionsChangeEvent AuthenticationWwwAuthenticateRequest SecretStorage SecretStorageChangeEvent SnippetTextEdit NotebookCellOutputItem ColorTheme Event Thenable ProviderResult'.split(' ');
const EXTRA_API_NAMES = ['TabInputTerminal', 'LanguageStatusSeverity', 'TestRunProfileKind', 'EnvironmentVariableMutatorType', 'TestResultState', 'WebviewPanel', 'ChatLocation', 'ChatRequestHandler', 'ThemeColor', 'GlobPattern', 'ShellQuoting', 'NotebookEditorRevealType', 'NotebookControllerAffinity', 'NotebookCellStatusBarAlignment', 'SnippetTextEdit', 'DocumentPasteTriggerKind', 'TerminalShellExecutionCommandLineConfidence', 'CommentThreadState', 'CommentThreadApplicability', 'DebugConsoleMode', 'ExternalUriOpenerPriority', 'LanguageModelChatToolMode', 'LanguageModelPromptTsxPart', 'LanguageModelDataPart', 'ChatToolInvocationPart', 'ChatResponseFileTreePart', 'ChatResponseAnchorPart', 'ChatResponseProgressPart', 'ChatResponseReferencePart', 'ChatResponseCommandButtonPart', 'ChatCompletionItem', 'CodeActionTriggerKind', 'DocumentSymbol', 'Breakpoint', 'DebugStackFrame', 'DebugThread', 'EvaluatableExpression', 'LinkedEditingRanges', 'RenameLocation', 'SignatureHelp', 'SignatureInformation', 'ParameterInformation', 'SignatureHelpTriggerKind', 'CallHierarchyIncomingCall', 'CallHierarchyOutgoingCall', 'TypeHierarchyItem', 'WorkspaceSymbol', 'TextEditorEdit', 'MarkdownString', 'TestItem', 'LogLevel', 'ColorThemeKind', 'OverviewRulerLane', 'DecorationRangeBehavior', 'TextEditorRevealType', 'TextEditorSelectionChangeKind', 'TextEditorCursorStyle',
  'TextEditorLineNumbersStyle', 'NotebookCellKind', 'QuickPickItemKind', 'TerminalExitReason', 'TreeItemCheckboxState', 'InputBoxValidationSeverity', 'FileChangeType', 'DiagnosticTag',
  'CompletionItemTag', 'SymbolTag', 'InlayHintKind', 'FoldingRangeKind', 'TextDocumentChangeReason', 'CommentThreadCollapsibleState', 'TaskScope', 'TaskRevealKind', 'TaskPanelKind',
  'ExtensionKind', 'DebugConfigurationProviderTriggerKind', 'SignatureHelpTriggerKind', 'CodeActionTriggerKind', 'CancellationError', 'DocumentSymbol', 'Color', 'ColorInformation',
  'ColorPresentation', 'FoldingRange', 'CodeLens', 'SelectionRange', 'DocumentHighlight', 'DiagnosticRelatedInformation', 'InlayHint', 'InlayHintLabelPart', 'SemanticTokensLegend',
  'SemanticTokens', 'SemanticTokensBuilder', 'FileDecoration', 'CodeActionKind', 'ShellExecution', 'ProcessExecution', 'CustomExecution', 'Task', 'NotebookCellOutputItem', 'NotebookCellOutput',
  'NotebookCellData', 'NotebookData', 'NotebookRange', 'DataTransferItem', 'DataTransfer', 'CancellationToken', 'CallHierarchyItem', 'TypeHierarchyItem', 'DebugAdapterExecutable',
  'DebugAdapterServer', 'DebugAdapterInlineImplementation', 'DebugAdapterNamedPipeServer', 'EvaluatableExpression', 'InlineValueText', 'InlineValueVariableLookup', 'InlineValueEvaluatableExpression',
  'InlineCompletionItem', 'InlineCompletionList', 'InlineCompletionTriggerKind', 'LanguageModelChatMessage', 'LanguageModelTextPart', 'LanguageModelToolCallPart', 'LanguageModelToolResultPart',
  'LanguageModelToolResult', 'LanguageModelError', 'LanguageModelChatMessageRole', 'ChatRequestTurn', 'ChatResponseTurn', 'ChatResponseMarkdownPart', 'ChatResultFeedbackKind',
  'TerminalLink', 'TerminalProfile', 'TerminalLocation', 'ThemeColor', 'ThemeIcon', 'TabInputText', 'TabInputTextDiff', 'TabInputCustom', 'TabInputWebview', 'TabInputNotebook', 'TestRunProfileKind',
  'TestMessage', 'TestTag', 'TestRunRequest', 'FunctionBreakpoint', 'SourceBreakpoint', 'Breakpoint', 'DocumentDropEdit', 'DocumentPasteEdit', 'EnvironmentVariableMutatorType', 'CommentMode',
  'AuthenticationSession', 'ProgressLocation', 'ExtensionMode', 'Location', 'DocumentLink', 'CodeAction', 'SymbolInformation', 'RelativePattern', 'SnippetString', 'FileSystemError',
  'TextEdit', 'WorkspaceEdit', 'CompletionItem', 'CompletionList', 'Hover', 'MarkdownString', 'Diagnostic', 'Disposable', 'EventEmitter', 'Position', 'Range', 'Selection', 'Uri', 'TreeItem',
  'TreeItemCollapsibleState', 'CancellationTokenSource', 'DiagnosticSeverity', 'CompletionItemKind', 'SymbolKind', 'StatusBarAlignment', 'ConfigurationTarget', 'ViewColumn', 'EndOfLine',
  'FileType', 'UIKind', 'TextDocumentSaveReason', 'CompletionTriggerKind', 'FileSystemProvider', 'Event'];

const vscode = {
  LogLevel, ColorThemeKind, OverviewRulerLane, DecorationRangeBehavior, TextEditorRevealType, TextEditorSelectionChangeKind, TextEditorCursorStyle, TextEditorLineNumbersStyle,
  NotebookCellKind, QuickPickItemKind, TerminalExitReason, TreeItemCheckboxState, InputBoxValidationSeverity, FileChangeType, DiagnosticTag, CompletionItemTag, SymbolTag, InlayHintKind,
  FoldingRangeKind, TextDocumentChangeReason, CommentThreadCollapsibleState, TaskScope, TaskRevealKind, TaskPanelKind, ExtensionKind, DebugConfigurationProviderTriggerKind,
  SignatureHelpTriggerKind, CodeActionTriggerKind, CancellationError, DocumentSymbol, Color, ColorInformation, ColorPresentation, FoldingRange, CodeLens, SelectionRange, DocumentHighlight,
  DiagnosticRelatedInformation, InlayHint, InlayHintLabelPart, SemanticTokensLegend, SemanticTokens, SemanticTokensBuilder, FileDecoration, CodeActionKind, ShellExecution, ProcessExecution,
  CustomExecution, Task, NotebookCellOutputItem, NotebookCellOutput, NotebookCellData, NotebookData, NotebookRange, DataTransferItem, DataTransfer, ChatResultFeedbackKind,
  TabInputTextDiff, TabInputCustom, TabInputWebview, TabInputNotebook, TabInputTerminal, LanguageStatusSeverity, TestRunProfileKind, EnvironmentVariableMutatorType,
  CallHierarchyItem, CallHierarchyIncomingCall, CallHierarchyOutgoingCall, TypeHierarchyItem, SignatureHelp, SignatureInformation, ParameterInformation,
  InlineCompletionItem, InlineCompletionList, LinkedEditingRanges, EvaluatableExpression, InlineValueText, InlineValueVariableLookup, InlineValueEvaluatableExpression,
  DocumentDropEdit, DocumentPasteEdit, SnippetTextEdit, Breakpoint, SourceBreakpoint, FunctionBreakpoint, DebugAdapterExecutable, DebugAdapterServer,
  DebugAdapterNamedPipeServer, DebugAdapterInlineImplementation, TestMessage, TestTag, TerminalLink, TerminalProfile, TaskGroup, LanguageModelError,
  DocumentHighlightKind, IndentAction, QuickInputButtonLocation, QuickInputButtons, ShellQuoting, TerminalLocation, InlineCompletionTriggerKind,
  NotebookCellStatusBarAlignment, NotebookControllerAffinity, NotebookEditorRevealType, CommentThreadState, CommentMode, DebugConsoleMode,
  LanguageModelChatMessageRole, ExternalUriOpenerPriority,
  version: '1.96.0',
  TreeItem, TreeItemCollapsibleState, TabInputText, Disposable, EventEmitter, Uri, Position, Range, Selection, Location, MarkdownString, Hover, ThemeColor, ThemeIcon, TextEdit, CompletionItem, CompletionList, Diagnostic,
  CancellationTokenSource, WorkspaceEdit, RelativePattern, SnippetString, CodeAction, DocumentLink, SymbolInformation, FileSystemError,
  DiagnosticSeverity, CompletionItemKind, SymbolKind, StatusBarAlignment, ConfigurationTarget, ViewColumn, ProgressLocation, EndOfLine, FileType, ExtensionMode, UIKind, TextDocumentSaveReason, CompletionTriggerKind,
  commands, window, workspace, languages, env, extensions: extensionsApi,
  tasks: stubNamespace('tasks'), debug: stubNamespace('debug'), scm: stubNamespace('scm'), authentication: stubNamespace('authentication'), tests: stubNamespace('tests'),
  comments: stubNamespace('comments'), notebooks: stubNamespace('notebooks'), l10n: { t: (m, ...a) => (typeof m === 'string' ? m.replace(/\{(\d+)\}/g, (_, i) => a[i]) : m.message) },
  lm: stubNamespace('lm'), chat: stubNamespace('chat'),
};
vscode.default = vscode;
// Every known API name is a real own property up front: bundler helpers (__importStar, esbuild's __toESM, webpack's
// interop) copy the module's own keys once, so a name only conjured on first access by the facade below would be
// missing from the copy and `class X extends code.CallHierarchyItem` would fail with "Class extends value undefined".
for (const n of [...MORE_API_NAMES, ...EXTRA_API_NAMES]) if (!(n in vscode)) vscode[n] = stubClass();
const reportedMissing = new Set();
function facade(label, target) {
  return new Proxy(target, {
    get(t, prop, receiver) {
      if (prop in t || typeof prop === 'symbol' || prop === 'then' || prop === 'toJSON' || prop === '__esModule') return Reflect.get(t, prop, receiver);
      const key = `${label}.${String(prop)}`;
      if (!reportedMissing.has(key)) { reportedMissing.add(key); log('Extension Host', `vscode.${key} is not implemented in Ulna (using an inert stub)`); }
      if (/^on[A-Z]/.test(prop)) return () => new Disposable(() => {});
      const stub = stubClass(); t[prop] = stub; return stub;
    },
  });
}
for (const name of ['window', 'workspace', 'languages', 'env', 'commands', 'extensions']) vscode[name] = facade(name, vscode[name]);
const reportedMissingTop = new Set();
// Anything an extension asks for that Ulna doesn't implement becomes an inert, class-shaped stub, so that
// `class X extends vscode.Foo` or `vscode.Bar.baz` doesn't take the whole extension down at load time.
const vscodeFacade = new Proxy(vscode, {
  get(target, prop, receiver) {
    if (prop in target || typeof prop === 'symbol' || prop === 'then' || prop === '__esModule' || prop === 'toJSON') return Reflect.get(target, prop, receiver);
    if (!reportedMissing.has(prop)) { reportedMissing.add(prop); log('Extension Host', `vscode.${String(prop)} is not implemented in Ulna (using an inert stub)`); }
    const stub = stubClass(); target[prop] = stub; return stub;
  },
  has(target, prop) { return prop in target; },
});
globalThis.__ulnaVscode = vscodeFacade;
globalThis.__ulnaStub = () => stubClass();
const esmNames = new Set();
function scanVscodeImports(file) {
  try {
    const text = fs.readFileSync(file, 'utf8');
    for (const m of text.matchAll(/import\s*(?:[\w$]+\s*,\s*)?\{([^}]*)\}\s*from\s*['"]vscode['"]/g)) for (const part of m[1].split(',')) { const n = part.trim().split(/\s+as\s+/)[0].trim(); if (n) esmNames.add(n); }
  } catch (_) { /* unreadable: fall back to the static list */ }
}
const originalLoad = Module._load;
Module._load = function (request_, parent, isMain) { return request_ === 'vscode' ? vscodeFacade : originalLoad.call(this, request_, parent, isMain); };
// ES-module extensions: `import ... from 'vscode'` is served by a loader hook that re-exports the facade.
(function installEsmHook() {
  try {
    const buildSource = () => {
      const names = [...new Set([...Object.keys(vscode), ...EXTRA_API_NAMES, ...esmNames])].filter((n) => /^[A-Za-z_$][\w$]*$/.test(n) && n !== 'default');
      return `const v = globalThis.__ulnaVscode; const q = (n) => (n in v ? v[n] : globalThis.__ulnaStub()); export default v;\n${names.map((n) => `export const ${n} = q('${n}');`).join('\n')}`;
    };
    const source = buildSource();
    if (typeof Module.registerHooks === 'function') {
      Module.registerHooks({
        resolve(specifier, context, next) { return specifier === 'vscode' ? { url: 'ulna:vscode', shortCircuit: true } : next(specifier, context); },
        load(url, context, next) { return url === 'ulna:vscode' ? { format: 'module', source: buildSource(), shortCircuit: true } : next(url, context); },
      });
    } else if (typeof Module.register === 'function') {
      const hooks = `export async function resolve(s, c, n) { return s === 'vscode' ? { url: 'ulna:vscode', shortCircuit: true } : n(s, c); }\n`
        + `export async function load(u, c, n) { return u === 'ulna:vscode' ? { format: 'module', source: ${JSON.stringify(source)}, shortCircuit: true } : n(u, c); }`;
      Module.register('data:text/javascript,' + encodeURIComponent(hooks));
    }
  } catch (e) { log('Extension Host', `ES module hook unavailable: ${e.message}`); }
})();

// ---------------------------------------------------------------- extensions
function memento(file) {
  let data = {}; try { data = JSON.parse(fs.readFileSync(file, 'utf8')); } catch (_) { /* new */ }
  return {
    keys: () => Object.keys(data), get: (k, d) => (k in data ? data[k] : d),
    update: async (k, v) => { if (v === undefined) delete data[k]; else data[k] = v; try { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, JSON.stringify(data)); } catch (e) { log('Extension Host', `state save failed: ${e.message}`); } },
    setKeysForSync() {},
  };
}


// Bundlers (esbuild's __toESM) copy the module's own property names once, so every name an extension uses
// has to exist up front. Scan the extension's code for `<alias>.Name` where alias is bound to require("vscode").
function predefineVscodeNames(dir, entry) {
  const files = [entry];
  walk(dir, (full, isDir) => { if (!isDir && /\.(c|m)?js$/.test(full) && full !== entry && files.length < 300) files.push(full); return undefined; }, { count: 0, max: 5000 });
  for (const file of files) {
    let text; try { if (fs.statSync(file).size > 12 * 1024 * 1024) continue; text = fs.readFileSync(file, 'utf8'); } catch (_) { continue; }
    const aliases = new Set(['vscode']);
    for (const m of text.matchAll(/([A-Za-z_$][\w$]*)\s*=\s*(?:[A-Za-z_$][\w$.]*\()?\s*require\(\s*["']vscode["']\s*\)/g)) aliases.add(m[1]);
    for (const m of text.matchAll(/import\s*\*\s*as\s+([A-Za-z_$][\w$]*)\s+from\s*["']vscode["']/g)) aliases.add(m[1]);
    for (const alias of aliases) {
      const re = new RegExp(`(?<![\\w$.])${alias.replace(/\$/g, '\\$')}\\s*\\.\\s*([A-Z][A-Za-z0-9_]*)`, 'g');
      for (const m of text.matchAll(re)) if (!(m[1] in vscode)) { vscode[m[1]] = stubClass(); esmNames.add(m[1]); }
    }
  }
}

const nlsCache = new Map();
// "%key%" in package.json refers to package.nls.json (the extension's default-language strings).
function nls(dir, value) {
  if (typeof value === 'object' && value && typeof value.value === 'string') value = value.value;
  if (typeof value !== 'string') return value;
  const m = /^%(.+)%$/.exec(value); if (!m) return value;
  if (!nlsCache.has(dir)) { let table = {}; try { table = JSON.parse(fs.readFileSync(path.join(dir, 'package.nls.json'), 'utf8')); } catch (_) { /* none */ } nlsCache.set(dir, table); }
  const entry = nlsCache.get(dir)[m[1]];
  return typeof entry === 'string' ? entry : entry && typeof entry.message === 'string' ? entry.message : value;
}

function loadExtensions(root) {
  const found = [];
  let folders = [];
  // Symlinked folders count too (an extension linked in for development), as in VS Code.
  const isFolder = (d) => d.isDirectory() || (d.isSymbolicLink() && (() => { try { return fs.statSync(path.join(root, d.name)).isDirectory(); } catch (_) { return false; } })());
  try { folders = fs.readdirSync(root, { withFileTypes: true }).filter((d) => !d.name.startsWith('.') && isFolder(d)).map((d) => path.join(root, d.name)); } catch (_) { return found; }
  for (const dir of folders) {
    try {
      const packageJSON = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8'));
      if (!packageJSON.name || !packageJSON.publisher) continue;
      const id = `${packageJSON.publisher}.${packageJSON.name}`;
      const events = new Set(packageJSON.activationEvents || []);
      const contributes = packageJSON.contributes || {};
      for (const c of contributes.commands || []) events.add(`onCommand:${c.command}`);
      for (const l of contributes.languages || []) if (l.id) events.add(`onLanguage:${l.id}`);
      const ext = { id, dir, packageJSON, events, state: 'inactive', exports: undefined, subscriptions: [], module: undefined };
      ext.api = { id, extensionUri: Uri.file(dir), extensionPath: dir, packageJSON, extensionKind: 1, get isActive() { return ext.state === 'active'; }, get exports() { return ext.exports; }, activate: () => activate(ext).then(() => ext.exports) };
      found.push(ext);
    } catch (e) { log('Extension Host', `Skipping ${dir}: ${e.message}`); }
  }
  return found;
}

function report(ext, status, message) { notify('extension/status', { id: ext.id, state: status, message }); }

async function activate(ext) {
  if (ext.state === 'active' || ext.state === 'failed') return;
  if (ext.activating) return ext.activating;
  ext.activating = (async () => {
    ext.state = 'activating'; report(ext, 'activating');
    try {
      for (const dep of ext.packageJSON.extensionDependencies || []) { const d = state.extensions.find((x) => x.id.toLowerCase() === dep.toLowerCase()); if (d) await activate(d); }
      if (!ext.packageJSON.main) { ext.state = 'active'; report(ext, 'active', 'No code (contributions only)'); return; }
      const entry = path.join(ext.dir, ext.packageJSON.main);
      let mod;
      scanVscodeImports(entry);
      predefineVscodeNames(ext.dir, entry);
      try { mod = require(entry); } catch (error) {
        if (error && (error.code === 'ERR_REQUIRE_ESM' || error.code === 'ERR_REQUIRE_ASYNC_MODULE' || /Cannot use import statement|Unexpected token 'export'/.test(String(error.message)))) {
          mod = await import(url.pathToFileURL(entry).href);
        } else throw error;
      }
      const storage = path.join(state.dataRoot, ext.id);
      // VS Code guarantees the parent of globalStorageUri/storageUri/logUri exists (Continue mkdirs a child without -p).
      try { fs.mkdirSync(storage, { recursive: true }); } catch (e) { log('Extension Host', `Could not create ${storage}: ${e.message}`); }
      const workspaceKey = crypto.createHash('sha1').update(state.root || 'none').digest('hex').slice(0, 16);
      const secretStore = new Map();
      const context = {
        subscriptions: ext.subscriptions, extension: ext.api, extensionPath: ext.dir, extensionUri: Uri.file(ext.dir), extensionMode: ExtensionMode.Production,
        globalState: memento(path.join(storage, 'global.json')), workspaceState: memento(path.join(storage, `workspace-${workspaceKey}.json`)),
        globalStoragePath: path.join(storage, 'storage'), globalStorageUri: Uri.file(path.join(storage, 'storage')), storagePath: path.join(storage, `ws-${workspaceKey}`), storageUri: Uri.file(path.join(storage, `ws-${workspaceKey}`)),
        logPath: path.join(storage, 'logs'), logUri: Uri.file(path.join(storage, 'logs')), asAbsolutePath: (p) => path.join(ext.dir, p),
        secrets: { get: async (k) => secretStore.get(k), store: async (k, v) => { secretStore.set(k, v); }, delete: async (k) => { secretStore.delete(k); }, onDidChange: new EventEmitter().event },
        environmentVariableCollection: { persistent: false, replace() {}, append() {}, prepend() {}, get() {}, forEach() {}, delete() {}, clear() {}, getScoped() { return this; } },
        languageModelAccessInformation: {},
      };
      ext.module = mod;
      if (mod && typeof mod.activate === 'function') {
        ext.exports = await Promise.race([Promise.resolve(mod.activate(context)), new Promise((_, rej) => setTimeout(() => rej(new Error('activate() took longer than 30 seconds')), 30000))]);
      }
      ext.state = 'active'; report(ext, 'active'); scheduleViewsUpdate();
    } catch (error) {
      // Some extensions reject with nothing (Go: `return Promise.reject()` when the go binary is missing).
      const reason = error == null || error === '' ? 'activate() failed without giving a reason; the extension may need a tool that is not installed (see its output channel)' : String(error.message || error);
      ext.state = 'failed'; report(ext, 'failed', reason);
      log('Extension Host', `Activation of ${ext.id} failed: ${error && error.stack || error}`);
    }
  })();
  return ext.activating;
}

async function activateByEvent(event) {
  await Promise.all(state.extensions.filter((e) => e.state === 'inactive' && e.events.has(event)).map(activate));
}
function workspaceContains(ext) {
  return [...ext.events].filter((e) => e.startsWith('workspaceContains:')).some((e) => {
    const p = e.slice('workspaceContains:'.length); if (!state.root) return false;
    if (!/[*?{[]/.test(p)) return fs.existsSync(path.join(state.root, p));
    const re = globToRegExp(p); let found = false;
    walk(state.root, (full, isDir) => { if (found) return false; if (re.test(path.relative(state.root, full).split(path.sep).join('/'))) { found = true; return false; } return undefined; }, { count: 0, max: 20000 });
    return found;
  });
}

// ---------------------------------------------------------------- RPC handlers (app -> host)
const handlers = {
  async initialize(params) {
    state.root = params.workspaceFolder || null; state.extensionsRoot = params.extensionsRoot; state.dataRoot = params.dataRoot || state.dataRoot; state.settings = params.settings || {};
    state.extensions = loadExtensions(state.extensionsRoot); defaultsCache = null; contributedColors = null; settingsChanged();
    env.appRoot = prepareAppRoot(path.join(state.dataRoot, 'app-root'));
    state.started = true;
    const summary = state.extensions.map((e) => ({
      id: e.id, icon: (typeof e.packageJSON.icon === 'string' && /\.(png|jpe?g|svg)$/i.test(e.packageJSON.icon)) ? path.join(e.dir, e.packageJSON.icon) : undefined, name: e.packageJSON.name, displayName: (typeof nls(e.dir, e.packageJSON.displayName) === 'string' && !String(nls(e.dir, e.packageJSON.displayName)).startsWith('%')) ? nls(e.dir, e.packageJSON.displayName) : e.packageJSON.name, version: e.packageJSON.version,
      commands: ((e.packageJSON.contributes || {}).commands || []).map((c) => ({ command: c.command, title: String(nls(e.dir, typeof c.title === 'string' ? c.title : (c.title && c.title.value) || c.command)), category: typeof c.category === 'string' ? String(nls(e.dir, c.category)) : undefined })),
    }));
    // Startup activation happens after the reply, so a slow extension never delays the app.
    scheduleViewsUpdate();
    setImmediate(async () => {
      await Promise.allSettled(state.extensions.filter((ext) => ext.events.has('*') || ext.events.has('onStartupFinished') || workspaceContains(ext)).map((ext) => activate(ext)));
    });
    return { extensions: summary, nodeVersion: process.version };
  },
  async 'documents/open'(p) {
    const doc = makeDocument(p); state.documents.set(doc.uri.toString(), doc);
    await activateByEvent(`onLanguage:${p.languageId}`); emitters.openDoc.fire(doc); fireTabs([makeTab(doc)]);
  },
  async 'documents/change'(p) {
    const doc = documentFor(p.uri); if (!doc) return;
    doc._text = p.text; doc._lines = null; doc.version = p.version; doc.isDirty = true;
    emitters.changeDoc.fire({ document: doc, contentChanges: [{ range: new Range(0, 0, 0, 0), rangeOffset: 0, rangeLength: 0, text: p.text }], reason: undefined });
  },
  async 'documents/save'(p) { const doc = documentFor(p.uri); if (!doc) return; doc.isDirty = false; if (typeof p.text === 'string') { doc._text = p.text; doc._lines = null; } emitters.saveDoc.fire(doc); },
  async 'documents/close'(p) { const doc = documentFor(p.uri); if (!doc) return; doc.isClosed = true; const tab = makeTab(doc); state.documents.delete(doc.uri.toString()); emitters.closeDoc.fire(doc); fireTabs([], [tab]); },
  async 'configuration/changed'(p) { const kind = colorThemeKind(); state.settings = p.settings || {}; settingsChanged(); if (colorThemeKind() !== kind) { resendDecorationTypes(); emitters.theme.fire({ kind: colorThemeKind() }); } emitters.config.fire({ affectsConfiguration: () => true }); },
  async 'commands/execute'(p) {
    if (!commandsMap.has(p.command)) await activateByEvent(`onCommand:${p.command}`);
    if (!commandsMap.has(p.command)) throw new Error(`Command '${p.command}' not found`);
    return commandsMap.get(p.command)(...(p.args || []));
  },
  async 'languages/provideCompletion'(p) {
    const doc = documentFor(p.uri); if (!doc) return { items: [] };
    const position = new Position(p.line, p.character); const items = [];
    for (const { selector, provider } of providers.completion) {
      if (!selectorScore(selector, doc)) continue;
      try {
        const result = await provider.provideCompletionItems(doc, position, new CancellationTokenSource().token, { triggerKind: CompletionTriggerKind.Invoke, triggerCharacter: p.triggerCharacter });
        for (const i of (Array.isArray(result) ? result : (result && result.items) || [])) {
          const label = typeof i.label === 'string' ? i.label : i.label && i.label.label;
          const insert = i.insertText instanceof SnippetString ? i.insertText.value : i.insertText;
          items.push({ label, kind: i.kind, detail: i.detail, documentation: typeof i.documentation === 'string' ? i.documentation : i.documentation && i.documentation.value, insertText: insert ?? label, isSnippet: i.insertText instanceof SnippetString, sortText: i.sortText, filterText: i.filterText });
        }
      } catch (e) { log('Extension Host', `Completion provider failed: ${e.stack || e}`); }
    }
    return { items };
  },
  async 'languages/provideHover'(p) {
    const doc = documentFor(p.uri); if (!doc) return { contents: [] };
    const position = new Position(p.line, p.character); const contents = [];
    for (const { selector, provider } of providers.hover) {
      if (!selectorScore(selector, doc)) continue;
      try {
        const hover = await provider.provideHover(doc, position, new CancellationTokenSource().token);
        for (const c of (hover && hover.contents) || []) contents.push(typeof c === 'string' ? c : c.value !== undefined && c.language ? '```' + c.language + '\n' + c.value + '\n```' : c.value);
      } catch (e) { log('Extension Host', `Hover provider failed: ${e.stack || e}`); }
    }
    return { contents };
  },
  async 'webview/message'(p) { const w = webviews.get(p.id); if (w) w.webview._messages.fire(p.message); },
  async 'webview/disposed'(p) { const w = webviews.get(p.id); if (w) { w.disposed = true; webviews.delete(p.id); resolvedViews.delete(w.viewType); w.dispose.fire(); } },
  async 'webview/visible'(p) { const w = webviews.get(p.id); if (!w) return; w.visible = !!p.visible; if (w.panel) { w.panel.visible = w.visible; w.panel.active = w.visible; w.viewState.fire({ webviewPanel: w.panel }); } else w.viewState.fire(); },
  async 'views/resolve'(p) { const id = await resolveView(p.viewType); return { id }; },
  async 'views/list'() { return { containers: computeContainers() }; },
  async 'terminal/closed'(p) { const t = terminals.get(p.id); if (t) { terminals.delete(p.id); emitters.termClose.fire(t); } },
  async 'editor/state'(p) {
    const doc = p.uri ? documentFor(p.uri) : undefined; const prev = state.activeEditor;
    if (!doc) { if (prev) { state.activeEditor = undefined; emitters.activeEditor.fire(undefined); emitters.visibleEditors.fire([]); } return; }
    const selections = (p.selections || []).map(toSelection); if (!selections.length) selections.push(new Selection(0, 0, 0, 0));
    if (prev && prev.document === doc) { prev.selections = selections; emitters.selection.fire({ textEditor: prev, selections, kind: 1 }); return; }
    state.activeEditor = makeEditor(doc, selections); emitters.activeEditor.fire(state.activeEditor); emitters.visibleEditors.fire([state.activeEditor]); fireTabs([], [], [makeTab(doc)]);
  },
  async 'tree/children'(p) { return { items: await treeChildren(p.viewId, p.element) }; },
  async 'tree/invoke'(p) {
    const tree = treeViews.get(p.viewId); if (!tree) return; const element = tree.handles.get(p.handle); const item = await tree.provider.getTreeItem(element);
    if (item && item.command) await commands.executeCommand(item.command.command, ...(item.command.arguments || []));
  },
  // The app's own language servers' diagnostics: visible to getDiagnostics/onDidChangeDiagnostics, never published back.
  async 'diagnostics/languageServer'(p) {
    const uri = Uri.parse(p.uri); const key = uri.toString();
    let store = diagnosticCollections.get('\u0000ulna-language-servers');
    if (!store) { store = new Map(); diagnosticCollections.set('\u0000ulna-language-servers', store); }
    const list = (p.diagnostics || []).map((d) => {
      const r = d.range || {}; const s = r.start || {}; const e = r.end || {};
      const diag = new Diagnostic(new Range(s.line || 0, s.character || 0, e.line || 0, e.character || 0), String(d.message || ''), Math.max(0, (d.severity || 1) - 1));
      if (d.source) diag.source = d.source; if (d.code != null) diag.code = d.code;
      return diag;
    });
    if (list.length) store.set(key, { uri, diagnostics: list }); else if (!store.delete(key)) return;
    diagnosticChangeEmitter.fire({ uris: [uri] });
  },
  async 'languages/provideCodeActions'(p) {
    const doc = documentFor(p.uri); if (!doc || !providers.codeAction.length) return { actions: [] };
    codeActionStore.clear();
    const range = new Range(p.range.start.line, p.range.start.character, p.range.end.line, p.range.end.character);
    const diagnostics = languages.getDiagnostics(doc.uri).filter((d) => d && d.range && rangesOverlap(d.range, range));
    const context = { diagnostics, only: undefined, triggerKind: 1 };
    const out = [];
    for (const { selector, provider } of providers.codeAction) {
      if (!selectorScore(selector, doc) || typeof provider.provideCodeActions !== 'function') continue;
      try {
        const result = (await provider.provideCodeActions(doc, range, context, new CancellationTokenSource().token)) || [];
        for (const action of result) {
          if (!action || action.disabled || !action.title) continue;
          const id = ++codeItemCounter; codeActionStore.set(id, { action, provider });
          const kind = action.kind && typeof action.kind === 'object' ? action.kind.value : typeof action.command === 'string' ? undefined : action.kind;
          out.push({ id, title: stripIcons(action.title), kind, isPreferred: !!action.isPreferred });
        }
      } catch (e) { log('Extension Host', `Code action provider failed: ${e.stack || e}`); }
    }
    out.sort((a, b) => (b.isPreferred ? 1 : 0) - (a.isPreferred ? 1 : 0));
    return { actions: out.slice(0, 100) };
  },
  async 'languages/runCodeAction'(p) {
    const entry = codeActionStore.get(p.id); if (!entry) return { ok: false };
    let { action } = entry;
    try {
      if (typeof action.command === 'string') { await commands.executeCommand(action.command, ...(action.arguments || [])); return { ok: true }; }
      if (!action.edit && typeof entry.provider.resolveCodeAction === 'function') action = (await entry.provider.resolveCodeAction(action, new CancellationTokenSource().token)) || action;
      if (action.edit) await workspace.applyEdit(action.edit);
      if (action.command && action.command.command) await commands.executeCommand(action.command.command, ...(action.command.arguments || []));
      return { ok: true };
    } catch (e) { log('Extension Host', `Code action failed: ${e.stack || e}`); return { ok: false }; }
  },
  async 'languages/provideCodeLenses'(p) {
    const doc = documentFor(p.uri); if (!doc || !providers.codeLens.length) return { lenses: [] };
    for (const [id, entry] of codeLensStore) if (entry.uri === doc.uri.toString()) codeLensStore.delete(id);
    const out = [];
    for (const { selector, provider } of providers.codeLens) {
      if (!selectorScore(selector, doc) || typeof provider.provideCodeLenses !== 'function') continue;
      try {
        const lenses = ((await provider.provideCodeLenses(doc, new CancellationTokenSource().token)) || []).slice(0, 500);
        for (let lens of lenses) {
          if (!lens || !lens.range) continue;
          if (!lens.command && typeof provider.resolveCodeLens === 'function') { try { lens = (await provider.resolveCodeLens(lens, new CancellationTokenSource().token)) || lens; } catch (_) { continue; } }
          const title = lens.command && stripIcons(lens.command.title); if (!title) continue;
          const id = ++codeItemCounter; codeLensStore.set(id, { uri: doc.uri.toString(), command: lens.command });
          out.push({ id, line: lens.range.start.line, title });
        }
      } catch (e) { log('Extension Host', `Code lens provider failed: ${e.stack || e}`); }
    }
    return { lenses: out };
  },
  async 'languages/runCodeLens'(p) {
    const entry = codeLensStore.get(p.id); if (!entry || !entry.command || !entry.command.command) return { ok: false };
    try { await commands.executeCommand(entry.command.command, ...(entry.command.arguments || [])); return { ok: true }; } catch (e) { log('Extension Host', `Code lens command failed: ${e.stack || e}`); return { ok: false }; }
  },
  async 'languages/provideFormatting'(p) {
    const doc = documentFor(p.uri); if (!doc) return { edits: [] };
    for (const { selector, provider } of providers.format) {
      if (!selectorScore(selector, doc)) continue;
      try {
        const edits = await provider.provideDocumentFormattingEdits(doc, { tabSize: p.tabSize || 4, insertSpaces: p.insertSpaces !== false }, new CancellationTokenSource().token);
        if (edits && edits.length) return { edits: edits.map((e) => ({ range: { start: { line: e.range.start.line, character: e.range.start.character }, end: { line: e.range.end.line, character: e.range.end.character } }, text: e.newText })) };
      } catch (e) { log('Extension Host', `Formatting provider failed: ${e.stack || e}`); }
    }
    return { edits: [] };
  },
  async 'bridge/getContext'() {
    const editor = state.activeEditor;
    const doc = editor && editor.document;
    const serializeRange = (r) => ({ start: { line: r.start.line, character: r.start.character }, end: { line: r.end.line, character: r.end.character } });
    const serializeDiag = (d) => ({ range: serializeRange(d.range), severity: (d.severity ?? 0) + 1, message: d.message, source: d.source, code: d.code && typeof d.code === 'object' ? String(d.code.value) : d.code === undefined ? undefined : String(d.code) });
    return {
      workspaceRoot: state.root,
      activeFile: doc ? {
        uri: doc.uri.toString(),
        languageId: doc.languageId,
        version: doc.version,
        text: doc.getText(),
        selection: editor.selection ? serializeRange(editor.selection) : null,
        selectedText: editor.selection ? doc.getText(editor.selection) : '',
        diagnostics: languages.getDiagnostics(doc.uri).map(serializeDiag),
      } : null,
      openFiles: [...state.documents.values()].map((d) => ({ uri: d.uri.toString(), languageId: d.languageId, version: d.version })),
    };
  },
  async 'bridge/getDiagnostics'(p) {
    const serializeDiag = (d) => ({ range: { start: { line: d.range.start.line, character: d.range.start.character }, end: { line: d.range.end.line, character: d.range.end.character } }, severity: (d.severity ?? 0) + 1, message: d.message, source: d.source, code: d.code && typeof d.code === 'object' ? String(d.code.value) : d.code === undefined ? undefined : String(d.code) });
    if (p && p.uri) return { diagnostics: languages.getDiagnostics(Uri.parse(p.uri)).map(serializeDiag) };
    const entries = languages.getDiagnostics().map(([uri, list]) => ({ uri: uri.toString(), diagnostics: list.map(serializeDiag) }));
    return { entries };
  },
  async 'bridge/applyWorkspaceEdit'(p) {
    const wsEdit = new WorkspaceEdit();
    for (const change of (p && p.changes) || []) {
      if (!change.uri) continue;
      const targetUri = Uri.parse(change.uri);
      for (const e of change.edits || []) {
        const range = new Range(e.range.start.line, e.range.start.character, e.range.end.line, e.range.end.character);
        wsEdit.replace(targetUri, range, e.newText ?? e.text ?? '');
      }
    }
    const applied = await workspace.applyEdit(wsEdit);
    return { applied: !!applied };
  },
  async shutdown() { await shutdown(); },
};

async function shutdown() {
  for (const ext of state.extensions) {
    if (ext.state !== 'active') continue;
    try { if (ext.module && typeof ext.module.deactivate === 'function') await Promise.race([Promise.resolve(ext.module.deactivate()), new Promise((r) => setTimeout(r, 3000))]); } catch (e) { log('Extension Host', `deactivate ${ext.id}: ${e.message}`); }
    for (const d of ext.subscriptions) { try { d && d.dispose && d.dispose(); } catch (_) { /* ignore */ } }
  }
}
notify('host/ready', { pid: process.pid, node: process.version });
