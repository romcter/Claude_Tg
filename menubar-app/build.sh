#!/bin/bash
# Builds ~/Applications/Claude Telegram.app (ad-hoc signed, no admin rights).
set -euo pipefail
cd "$(dirname "$0")"
# APP_OUT overrides the output path (e.g. for a test build that must not replace the installed app).
APP="${APP_OUT:-$HOME/Applications/Claude Telegram.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bot"
# The whole bot ships inside the bundle; the app deploys it to ~/.claude/telegram-bot on launch.
mkdir -p "$APP/Contents/Resources/hooks"
for f in ../app/bot/*.py ../app/bot/*.json ../app/bot/bot.sh; do cp "$f" "$APP/Contents/Resources/bot/"; done
cp ../app/hooks/telegram-notify.sh "$APP/Contents/Resources/hooks/"
./fetch_python.sh
rm -rf "$APP/Contents/Resources/python"
ditto vendor/python "$APP/Contents/Resources/python"
find "$APP/Contents/Resources/python" -name '__pycache__' -type d -prune -exec rm -rf {} +
swiftc -O -o "$APP/Contents/MacOS/ClaudeTelegram" main.swift Dashboard.swift Panel.swift -framework Cocoa -framework IOKit -framework SwiftUI -framework Charts
cat > "$APP/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ClaudeTelegram</string>
<key>CFBundleIdentifier</key><string>local.romik.claude-telegram</string>
<key>CFBundleName</key><string>Claude Telegram</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Claude Telegram opens a Terminal window so you can log in to a Claude account.</string>
</dict></plist>
PL
codesign --force --deep --sign - "$APP"
echo "Built: $APP"
