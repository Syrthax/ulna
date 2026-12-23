# Ulna

A native macOS code editor, written in Swift, with a Liquid Glass interface and support for VS Code extensions.

> **Status: beta (v0.1.0-beta).** Ulna is usable for everyday editing, but it is early software. Expect rough edges, and see [Limitations](#limitations) for what does not work yet.

No Electron and no web view for the editor: the window, text engine, sidebar, tabs and terminal are AppKit and SwiftUI. Chrome (sidebar, toolbar, tab bar, status pills, popups) uses Liquid Glass; the editing surface itself is opaque so text stays easy to read.

## Features

- **Editor**: TextKit 2 `NSTextView` with line numbers, find, tabs, atomic saves, unsaved-change and external-change handling, and Markdown / SVG preview.
- **Explorer**: lazy file tree with Quick Look (Space), inline new file / folder / rename (double-click or Return), drag and drop to move files and folders (drops from Finder copy), trackpad haptics, move to Trash, and file search.
- **Language servers**: completions, hover data and diagnostics from servers found on your `PATH` (for example `clangd`, `sourcekit-lsp`, `pyright`, `gopls`, `rust-analyzer`). Servers run in separate supervised processes: if one crashes it is restarted, and the app is not affected.
- **Inlay hints** from the language server: parameter names and inferred types drawn inside the code (never saved).
- **Suggestions**: a native popup with fuzzy matching, recency ranking, snippets, commit characters and a details pane. It falls back to words from the document when no server is available.
- **Source Control** sidebar: branch switching, stage / unstage / discard, commit, pull / push / fetch, stashes and recent history. For GitHub remotes it also lists open pull requests and issues (needs the [GitHub CLI](https://cli.github.com), `gh`).
- **Extensions** sidebar: search and install from [Open VSX](https://open-vsx.org), with README pages, a pausable download ring, update and uninstall.
- **GitHub**: sign in once through the GitHub CLI (`gh`) login, so Ulna never stores a token. Your name and avatar sit at the bottom of the sidebar. *Open from GitHub* lists your repositories (private and organisation ones too): a repo you already have on this Mac opens in place, any other is cloned, then opened. Fully usable signed out.
- **Extension host**: installed extensions run in a Node.js process (see [Extensions](#extensions)).
- **Debugger**: breakpoints in the gutter, step over / into / out, call stack, variables and a debug console for C, C++, Objective-C, Swift and Rust (LLDB) and Python (debugpy, installed on first use).
- **Run & Debug** sidebar: debug, run or stop the active file, and see the extension host's state, loaded extensions and output. Run supports Python, JavaScript, TypeScript, Swift, C, C++, Go, Rust, Java and more, with a toolchain check and fix suggestions.
- **Local history**: every save is kept outside the project; *Local History…* on a tab shows past versions and restores one as a reviewable change.
- **Split editor** (⌘\ or *Open to the Side*), **breadcrumbs** with the symbols around the caret, **sticky scroll**, and **inline git blame** for the current line.
- **Minimap** at the right edge: the whole file in its syntax colours, with problems and find matches marked; click or drag to scroll.
- **Tasks**: *Run Task…* and ⇧⌘B for `.vscode/tasks.json`, package.json scripts, Makefile targets, Cargo, SwiftPM and Go.
- **Testing sidebar**: SwiftPM, pytest, Go, Cargo, Jest and Vitest tests listed and run one, a group or all at a time, with pass/fail per test.
- **Spotlight**: recent projects and files are searchable in Spotlight and open in Ulna.
- **Settings sync** through iCloud Drive: settings, shortcuts, themes and the extension list, between your Macs.
- **Integrated terminal** (SwiftTerm), command palette (⌘K), go to file (⌘P) and go to line (⌃G).

## Requirements

- macOS 26 (Tahoe) or later. Liquid Glass needs it.
- Nothing else is needed for extensions: release builds carry their own Node.js. (Building from source without a network falls back to a `node` on your `PATH`, 18 or newer.)
- Optional: `git` for Source Control, and the GitHub CLI `gh` for sign-in, Open from GitHub, pull requests and issues.

## Install

1. Download `Ulna-0.1.0-beta-macOS.zip` from the [latest release](../../releases).
2. Unzip it and move **Ulna.app** to `/Applications`.
3. The beta is **not notarized**, so macOS will refuse to open it the first time. Either right-click the app and choose **Open**, or run:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Ulna.app
   ```

## Extensions

Ulna installs extensions from Open VSX and runs them in its own extension host: a Node.js process (`Ulna/ExtensionHost/host.js`) that provides a subset of the `vscode` API and talks to the app over JSON-RPC.

Supported today:

- **Webviews**: editor-tab panels (`createWebviewPanel`) and sidebar views (`registerWebviewViewProvider`), with `acquireVsCodeApi`, `postMessage` both ways, `asWebviewUri` for the extension's own files, `command:` links, and `--vscode-*` theme variables. This is what chat-style extensions such as Claude Code are built on.
- **Tree views** (`registerTreeDataProvider`, `createTreeView`), **sidebar containers** with `when` clauses and `setContext`, shown as icons in the title bar next to the document name, plus a menu listing every installed extension's commands and open panels.
- **Terminals** (`createTerminal`, `sendText`) in the integrated terminal, **editor edits** (`TextEditor.edit`, `WorkspaceEdit`), the active editor and selection events, open/save dialogs, file search (`findFiles`) and file system watchers.
- Commands (also in the command palette), messages with buttons, quick picks, input boxes, status bar items, output channels, diagnostics, document events, configuration, global and workspace state, formatting providers (palette: *Format Document (Extension Formatter)*), and completion and hover providers (merged into the editor's suggestions and hovers).
- **Decorations** (`createTextEditorDecorationType`, `setDecorations`): backgrounds, borders, underlines, text colour, opacity, whole-line tints and text after a line, with theme colours resolved from the extension's contributed defaults. Error Lens, Code Spell Checker and GitLens-style annotations draw as in VS Code.
- **Code actions** (merged into Quick Fix, ⌘.) and **code lenses** (drawn above their lines, clickable), with the original command arguments kept in the host.
- **Colour and file icon themes** (`contributes.themes`, `contributes.iconThemes`): chosen in Settings → General or the command palette.
- `vscode.languages.getDiagnostics` includes the problems from Ulna's own language servers, so extensions that build on them (Error Lens) see them.
- **Compatibility layer**: ES-module extensions, bundled extensions (esbuild/webpack), and any `vscode.*` name Ulna doesn't implement becomes an inert stub that is logged once, so extensions load instead of crashing. Checked by activating Prettier, ESLint, GitLens, Vim, Tailwind CSS, Error Lens, Code Spell Checker, Live Server, Material Icon Theme and Claude Code.

If the host crashes it restarts with backoff and replays the open documents. After repeated crashes it stays off and says so in the Run & Debug sidebar.

The Microsoft Visual Studio Marketplace is not used: its terms limit it to Microsoft's own products.

## Limitations

- Extension support is broad but not complete. Debug adapters, source control providers, notebooks, custom editors, the tasks API, the test API and the language-model/chat APIs are inert stubs, so extensions that depend on them load but those parts do nothing.
- TextMate grammars and snippets contributed by extensions are not applied yet. Colour themes map onto Ulna's own token kinds, so a theme's finer distinctions (per-language scopes, italics) are not all shown, and font-glyph icon themes (Seti) fall back to Ulna's icons.
- The debugger covers C, C++, Objective-C, Swift, Rust and Python; debug adapters contributed by extensions are not used yet, and programs can't read standard input while debugging.
- Source Control has no diff view yet: clicking a changed file opens it.
- Unsigned and not notarized.

## Build from source

```sh
brew install xcodegen swiftlint
xcodegen generate                       # Ulna.xcodeproj is generated, not committed
xcodebuild -scheme Ulna -configuration Debug -derivedDataPath build/dd build
(cd Packages/UlnaKit && swift test)     # core, LSP and extension host tests
```

The extension host tests need Node.js 18+ and skip themselves without it. The `clangd` integration test needs `clangd`.

## Project layout

| Path | What |
|---|---|
| `Ulna/` | The app: window, editor, sidebar, Git, extensions, run, terminal |
| `Ulna/ExtensionHost/host.js` | The Node extension host |
| `Packages/UlnaKit/UlnaCore` | Text positions, files, syntax tokenizer, run planning, Git and Open VSX clients |
| `Packages/UlnaKit/UlnaLSP` | JSON-RPC, language server client and supervision |
| `Packages/UlnaKit/UlnaHost` | Extension host client, supervision and Node discovery |
| `UlnaUITests/` | Real-window UI tests |

Rules the code follows: no `!`, `try!` or `fatalError` (SwiftLint enforces it); every range conversion goes through `TextPosition`; third-party code (language servers, extensions) always runs in a separate process.

## Licence

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
