const vscode = require('vscode');
exports.activate = async (context) => {
  console.log('hello from fixture');
  context.subscriptions.push(vscode.commands.registerCommand('fixture.hello', async (name) => {
    const choice = await vscode.window.showInformationMessage(`Hello ${name || 'world'}`, 'Yes', 'No');
    return `chose:${choice}`;
  }));
  context.subscriptions.push(vscode.commands.registerCommand('fixture.boom', () => { throw new Error('boom'); }));
  const item = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 5);
  item.text = '$(check) fixture'; item.command = 'fixture.hello'; item.show();
  const diagnostics = vscode.languages.createDiagnosticCollection('fixture');
  vscode.workspace.onDidOpenTextDocument((doc) => {
    diagnostics.set(doc.uri, [new vscode.Diagnostic(new vscode.Range(0, 0, 0, 3), `saw ${doc.getText().length} chars`, vscode.DiagnosticSeverity.Warning)]);
  });
  context.subscriptions.push(vscode.languages.registerHoverProvider('plaintext', {
    provideHover: (doc, pos) => new vscode.Hover(new vscode.MarkdownString(`hover ${pos.line}:${pos.character} ${vscode.workspace.getConfiguration('fixture').get('greeting')}`)),
  }));
  context.subscriptions.push(vscode.languages.registerCompletionItemProvider('plaintext', {
    provideCompletionItems: () => [new vscode.CompletionItem('fixtureItem', vscode.CompletionItemKind.Function)],
  }));
  await context.globalState.update('count', (context.globalState.get('count', 0)) + 1);
  return { api: true };
};
exports.deactivate = () => {};
