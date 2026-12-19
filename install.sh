#!/bin/sh
# 組み立てて ~/Applications に入れ、ログインのたびに始まるようにする。`./install.sh remove` で全部消す。
set -eu
cd "$(dirname "$0")"
app="$HOME/Applications/Mac の負荷.app"
label=com.come2ry.mac-load-bar
agent="$HOME/Library/LaunchAgents/$label.plist"
if [ "${1:-}" = remove ]; then
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -rf "$app" "$agent"
  echo "アプリを削除しました"
  exit 0
fi
if [ "$#" -lt 1 ]; then
  echo "使い方: ./install.sh owner/repo [deploy.yml]" >&2
  exit 1
fi
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
dest="$app"
stage=$(mktemp -d "$HOME/Applications/.load-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Mac の負荷.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
res="$app/Contents/Resources"
cp metrics.py "$res/"
config="$HOME/Library/Application Support/MacLoadBar"
mkdir -p "$config"
if [ "$1" = --collector ]; then
  cp "$2" "$res/collector.py"
  if [ "$#" -gt 2 ]; then shift 2; fi
fi
/usr/bin/python3 -B metrics.py "$@" > "$stage/settings.json"
if grep -q '"collector": true' "$stage/settings.json" && [ ! -f "$res/collector.py" ]; then
  echo "独自集計には --collector の指定が必要です" >&2
  exit 1
fi
swiftc -O -swift-version 5 main.swift Pipeline.swift -o "$app/Contents/MacOS/mac-load-bar"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$label</string>
<key>CFBundleName</key><string>Mac の負荷</string>
<key>CFBundleExecutable</key><string>mac-load-bar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$app"
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
if [ -e "$dest" ]; then mv "$dest" "$stage/previous.app"; fi
mv "$app" "$dest"
if [ -f "$config/settings.json" ]; then cp "$config/settings.json" "$config/settings.previous.json"; fi
mv "$stage/settings.json" "$config/settings.json"
app="$dest"
cat > "$agent" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$app/Contents/MacOS/mac-load-bar</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ProcessType</key><string>Interactive</string>
</dict></plist>
P
launchctl bootstrap "gui/$(id -u)" "$agent"
echo "入れました: $app"
