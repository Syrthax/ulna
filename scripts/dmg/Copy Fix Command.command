#!/bin/bash
# Copies the command that lets macOS open Ulna (this build isn't notarized), and can run it for you.
COMMAND='xattr -dr com.apple.quarantine /Applications/Ulna.app'
printf '%s' "$COMMAND" | pbcopy
clear
cat <<TEXT
Copied to your clipboard:

    $COMMAND

Paste it into Terminal (Command-V) and press Return, once, after dragging Ulna to Applications.
It only removes the "downloaded from the internet" flag from Ulna.
TEXT
echo
if [ -d /Applications/Ulna.app ]; then
  read -r -p "Run it for me now? [y/N] " answer
  case "$answer" in
    [yY]*) xattr -dr com.apple.quarantine /Applications/Ulna.app && echo "Done. You can open Ulna now." ;;
    *) echo "Okay. It's on your clipboard." ;;
  esac
else
  echo "Ulna isn't in Applications yet: drag it there first."
fi
echo
read -r -p "Press Return to close."
