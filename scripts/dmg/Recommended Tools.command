#!/bin/bash
# Installs the optional tools that make Ulna nicer to use. Ulna works without any of them.
# Everything is installed with Homebrew (https://brew.sh); you are asked before anything happens.
clear
cat <<'TEXT'
Ulna — recommended tools
========================
Ulna runs fine on its own (it even carries its own Node.js for extensions).
These tools add features. Nothing is installed until you say yes.

  1  Essentials        git (Xcode Command Line Tools) and gh, the GitHub CLI
                       -> Source Control, sign in with GitHub, pull requests and issues
  2  Language servers  rust-analyzer, gopls, pyright, typescript-language-server,
                       vscode-langservers-extracted (JSON, CSS, HTML)
                       -> completion, hover, go to definition, rename and more
                       (clangd and sourcekit-lsp come with the Xcode tools in 1)
  3  Everything above
  q  Quit

TEXT

if ! command -v brew >/dev/null 2>&1; then
  for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    [ -x "$candidate" ] && eval "$("$candidate" shellenv)" && break
  done
fi
if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew isn't installed. Get it from https://brew.sh, then open this file again."
  read -r -p "Press Return to close."
  exit 0
fi

essentials() {
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "Installing the Xcode Command Line Tools (a system window will open)..."
    xcode-select --install
  fi
  brew install gh
}
servers() {
  brew install rust-analyzer gopls pyright typescript-language-server vscode-langservers-extracted
}

read -r -p "Choose 1, 2, 3 or q: " choice
case "$choice" in
  1) essentials ;;
  2) servers ;;
  3) essentials; servers ;;
  *) echo "Nothing installed."; exit 0 ;;
esac
echo
echo "Done. Restart Ulna so it picks the tools up."
read -r -p "Press Return to close."
