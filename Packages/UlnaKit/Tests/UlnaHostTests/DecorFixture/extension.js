const vscode = require('vscode');
let lensArgument;
exports.activate = () => {
  const type = vscode.window.createTextEditorDecorationType({
    backgroundColor: new vscode.ThemeColor('decor.background'), color: new vscode.ThemeColor('editorError.foreground'),
    border: '1px solid red', after: { contentText: ' ← here', color: '#ff0000' },
  });
  const collection = vscode.languages.createDiagnosticCollection('decor');
  vscode.workspace.onDidOpenTextDocument((doc) => {
    collection.set(doc.uri, [new vscode.Diagnostic(new vscode.Range(0, 0, 0, 5), 'bad word', vscode.DiagnosticSeverity.Error)]);
    let seen = 0;
    for (const [uri, list] of collection) seen += list.length;   // VS Code's collections are iterable
    vscode.window.showInformationMessage(`iterated ${seen}`);
  });
  vscode.window.onDidChangeVisibleTextEditors((editors) => {
    for (const editor of editors) {
      editor.setDecorations(type, [{ range: new vscode.Range(0, 0, 0, 5), hoverMessage: new vscode.MarkdownString('**why**'), renderOptions: { after: { contentText: ' instance' } } }]);
    }
  });
  vscode.languages.registerCodeActionsProvider('*', {
    provideCodeActions(doc, range, context) {
      const fix = new vscode.CodeAction(`Replace (${context.diagnostics.length} diagnostic)`, vscode.CodeActionKind.QuickFix);
      fix.edit = new vscode.WorkspaceEdit();
      fix.edit.replace(doc.uri, new vscode.Range(0, 0, 0, 5), 'HELLO');
      fix.isPreferred = true;
      return [new vscode.CodeAction('Disabled', vscode.CodeActionKind.QuickFix), fix].map((a, i) => { if (i === 0) a.disabled = { reason: 'no' }; return a; });
    },
  });
  vscode.languages.registerCodeLensProvider({ language: 'plaintext' }, {
    provideCodeLenses() { return [new vscode.CodeLens(new vscode.Range(1, 0, 1, 0))]; },
    resolveCodeLens(lens) { lens.command = { title: '$(references) 3 references', command: 'decor.lens', arguments: [{ live: true }] }; return lens; },
  });
  vscode.commands.registerCommand('decor.lens', (arg) => { lensArgument = arg; });
  vscode.commands.registerCommand('decor.lensArgument', () => (lensArgument && lensArgument.live) === true);
};
