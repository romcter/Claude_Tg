#!/bin/bash
# Builds ~/Applications/Claude_Tg.app (ad-hoc signed, no admin rights).
set -euo pipefail
cd "$(dirname "$0")"
# APP_OUT overrides the output path (e.g. for a test build that must not replace the installed app).
APP="${APP_OUT:-$HOME/Applications/Claude_Tg.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bot"
# The whole bot ships inside the bundle; bot.sh runs it from there.
mkdir -p "$APP/Contents/Resources/hooks"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for f in ../app/bot/*.py ../app/bot/*.json ../app/bot/bot.sh; do cp "$f" "$APP/Contents/Resources/bot/"; done
cp ../app/hooks/telegram-notify.sh "$APP/Contents/Resources/hooks/"
./fetch_python.sh
rm -rf "$APP/Contents/Resources/python"
ditto vendor/python "$APP/Contents/Resources/python"
find "$APP/Contents/Resources" -name '__pycache__' -type d -prune -exec rm -rf {} +
# Precompile bytecode so Python never writes __pycache__ into the signed bundle at runtime
# (a write would break the code-signature seal). unchecked-hash .pyc files are never rewritten.
"$APP/Contents/Resources/python/bin/python3" -I -m compileall -q -j 0 --invalidation-mode unchecked-hash \
  "$APP/Contents/Resources/python/lib" "$APP/Contents/Resources/bot" >/dev/null || true
rm -f "$APP/Contents/MacOS/ClaudeTelegram"
swiftc -O -o "$APP/Contents/MacOS/Claude_Tg" main.swift Dashboard.swift Panel.swift -framework Cocoa -framework IOKit -framework SwiftUI -framework Charts
cat > "$APP/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Claude_Tg</string>
<key>CFBundleIdentifier</key><string>local.romik.claude-tg</string>
<key>CFBundleName</key><string>Claude_Tg</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Claude_Tg opens a Terminal window so you can log in to a Claude account.</string>
</dict></plist>
PL
# SIGN_IDENTITY="Developer ID Application: ..." signs for distribution (hardened runtime);
# otherwise the bundle is ad-hoc signed for local use only.
if [ -n "${SIGN_IDENTITY:-}" ]; then
  # Sign nested Mach-O files inside-out first (embedded Python), then the bundle.
  find "$APP/Contents/Resources" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0 |
    while IFS= read -r -d '' f; do
      if file -b "$f" | grep -q 'Mach-O'; then
        codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$f"
      fi
    done
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
else
  codesign --force --deep --sign - "$APP"
fi
touch "$APP"
echo "Built: $APP"
