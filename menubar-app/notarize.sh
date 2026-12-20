#!/bin/bash
# Builds a Developer ID signed, notarized and stapled Claude_Tg.app for sharing.
# One-time setup (stores credentials in the login keychain):
#   xcrun notarytool store-credentials claude-tg --apple-id <apple-id> --team-id 6A4TH536QK
# Output: dist/Claude_Tg.zip (ready to send).
set -euo pipefail
cd "$(dirname "$0")"
IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Roman Prijmuk (6A4TH536QK)}"
PROFILE="${NOTARY_PROFILE:-claude-tg}"
OUT="$PWD/dist"
rm -rf "$OUT" && mkdir -p "$OUT"
APP_OUT="$OUT/Claude_Tg.app" SIGN_IDENTITY="$IDENTITY" ./build.sh
ditto -c -k --keepParent "$OUT/Claude_Tg.app" "$OUT/upload.zip"
xcrun notarytool submit "$OUT/upload.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$OUT/Claude_Tg.app"
rm "$OUT/upload.zip"
spctl -a -vv -t exec "$OUT/Claude_Tg.app"
ditto -c -k --keepParent "$OUT/Claude_Tg.app" "$OUT/Claude_Tg.zip"
echo "Ready to share: $OUT/Claude_Tg.zip"
