#!/bin/bash
# PUSH — Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
# Preview a standalone notice (Markdown message) from a local Debug build.
# Display only: the notice buttons return acknowledge/close; nothing is installed.
#
# Usage: bash docs/preview-notice.sh [markdown-file] [alert|toast] [info|warning|error|success]
set -euo pipefail
cd "$(dirname "$0")/.."

products="build/DerivedData/Build/Products/Debug"
src="$products/push-ui.app"
app="$products/PUSH Notices.app"
[ -d "$src" ] || { echo "Build first: see docs/BUILDING.md"; exit 1; }

md="${1:-docs/preview-notice.md}"
kind="${2:-alert}"
style="${3:-info}"
[ -f "$md" ] || { echo "Markdown file not found: $md"; exit 1; }

# Same steps as Packaging/build-local-package.sh: a copy of push-ui with the notice identity.
/bin/rm -rf "$app"
/usr/bin/ditto "$src" "$app"
/bin/mv "$app/Contents/MacOS/push-ui" "$app/Contents/MacOS/push-notice"
info="$app/Contents/Info.plist"
for key in CFBundleExecutable CFBundleIdentifier CFBundleName CFBundleDisplayName; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$info" >/dev/null 2>&1 || true
done
/usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string push-notice' "$info"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.push.notice' "$info"
/usr/libexec/PlistBuddy -c 'Add :CFBundleName string PUSH Notices' "$info"
/usr/libexec/PlistBuddy -c 'Add :CFBundleDisplayName string PUSH Notices' "$info"
/usr/bin/codesign --force --sign - --identifier com.push.notice --timestamp=none "$app" 2>/dev/null

payload=$(/usr/bin/python3 - "$md" "$kind" "$style" <<'PY'
import base64, json, sys
path, kind, style = sys.argv[1:4]
text = open(path, encoding="utf-8").read().strip()
if len(text) > 3000:
    sys.exit("Message is %d characters; the limit is 3000." % len(text))
notice = {
    "title": "Message from Your IT Team",
    "message": text,
    "primary": "Got it",
    "secondary": "Close",
    "style": style,
    "kind": kind,
    "timeout": 0,
    "debug": True,
    "presentation": {
        "width": 420 if kind == "toast" else 520,
        "height": 320 if kind == "toast" else 680,
        "greetingTemplate": "Hello {fullName}",
        "bannerText": "Your IT Team",
    },
}
print(base64.b64encode(json.dumps(notice).encode()).decode())
PY
)

echo "Showing $kind ($style) from $md — close it with a button or Esc."
set +e
"$app/Contents/MacOS/push-notice" --notice-payload "$payload"
echo "exit $?"
