#!/usr/bin/env bash
# Builds the AppLoad app into dist/calibre-sync (manifest.json, icon.png, resources.rcc).
# dist/ is in the repository, so you only need this after changing app/.
# Needs rcc from Qt 6 (Mac: brew install qt; Debian/Ubuntu: apt install qt6-base-dev-tools).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
RCC="${RCC:-}"
if [ -z "$RCC" ]; then
  for c in "$(command -v rcc || true)" /usr/lib/qt6/libexec/rcc /usr/lib/x86_64-linux-gnu/qt6/libexec/rcc \
           /opt/homebrew/opt/qt/share/qt/libexec/rcc /usr/local/opt/qt/share/qt/libexec/rcc; do
    if [ -n "$c" ] && [ -x "$c" ]; then RCC="$c"; break; fi
  done
fi
[ -n "$RCC" ] || { echo "rcc not found. Install Qt 6 or set RCC=/path/to/rcc."; exit 1; }

out="$here/dist/calibre-sync"
rm -rf "$out"; mkdir -p "$out"
qrc="$here/app/.app.qrc"
printf '<RCC>\n  <qresource prefix="/">\n    <file>Main.qml</file>\n  </qresource>\n</RCC>\n' > "$qrc"
"$RCC" --binary -o "$out/resources.rcc" "$qrc"
rm -f "$qrc"
cp "$here/app/icon.png" "$out/icon.png"
cat > "$out/manifest.json" <<JSON
{
    "id": "calibre-sync",
    "name": "Calibre sync",
    "loadsBackend": false,
    "entry": "/Main.qml",
    "supportsScaling": true,
    "canHaveMultipleFrontends": false
}
JSON
echo "Built:"; ls -l "$out"
