#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

./build.sh

LABEL=local.macload
TARGET=$HOME/Applications/MacLoad.app
PLIST=$HOME/Library/LaunchAgents/$LABEL.plist
DATA="$HOME/Library/Application Support/macload"

launchctl bootout gui/$UID/$LABEL 2>/dev/null || true
mkdir -p $HOME/Applications $HOME/Library/LaunchAgents "$DATA"
rm -rf $TARGET
cp -R build/MacLoad.app $TARGET
ln -sf $TARGET/Contents/MacOS/MacLoad /opt/homebrew/bin/macload

cat > $PLIST <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$TARGET/Contents/MacOS/MacLoad</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$DATA/macload.log</string>
</dict>
</plist>
PLIST

launchctl bootstrap gui/$UID $PLIST
echo "MacLoad instalado y corriendo. Prueba: macload status"
