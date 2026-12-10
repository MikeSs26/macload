#!/bin/zsh
set -uo pipefail

LABEL=local.macload
launchctl bootout gui/$UID/$LABEL 2>/dev/null
rm -f $HOME/Library/LaunchAgents/$LABEL.plist
rm -rf $HOME/Applications/MacLoad.app
rm -f /opt/homebrew/bin/macload
command -v orca >/dev/null && orca plugin uninstall local.macload --json >/dev/null 2>&1

if [[ "${1:-}" == "--all" ]]; then
  rm -rf "$HOME/Library/Application Support/macload"
  echo "MacLoad desinstalado, historial borrado."
else
  echo "MacLoad desinstalado. El historial sigue en ~/Library/Application Support/macload (usa --all para borrarlo)."
fi
