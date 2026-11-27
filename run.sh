#!/bin/zsh
# Build Clodex for Mac, put it into /Applications (~/Applications without write access there) and start it.
# Needs Xcode and XcodeGen (brew install xcodegen). Usage: ./run.sh
set -e
cd "${0:A:h}"
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[[ -f Local.xcconfig ]] || cp Local.xcconfig.example Local.xcconfig
# ONNX Runtime for the dictation (not in git: 48 MB), checked by NuGet's SHA-512
[[ -f Vendor/onnxruntime/lib/libonnxruntime.1.dylib ]] || python3 -B Shared/Speech/onnxruntime.py --mac Vendor/onnxruntime
xcodegen generate --quiet
xcodebuild -project Clodex.xcodeproj -scheme Clodex -configuration Release -derivedDataPath build \
  -allowProvisioningUpdates -quiet build
APP=build/Build/Products/Release/Clodex.app
DEST=/Applications
[[ -w $DEST ]] || DEST=~/Applications
mkdir -p "$DEST"
# a quiet moment (owner 27.11.2026): while the running Clodex speaks, thinks, hears or corrects, its busy file holds its
# pid and why; wait for it to go, at most 5 minutes
BUSY="$HOME/Library/Application Support/Clodex/busy"
for i in {1..300}; do
  [[ -f "$BUSY" ]] && kill -0 "$(head -1 "$BUSY")" 2>/dev/null || break
  (( i == 1 )) && echo "Clodex is busy ($(sed -n 2p "$BUSY")): waiting for a quiet moment…"
  sleep 1
done
osascript -e 'tell application "Clodex" to quit' >/dev/null 2>&1 || true
sleep 2
# the previous app is kept until the next install: tools/update.sh puts it back if the new one does not start
PREVIOUS="${TMPDIR:-/tmp}/Clodex-previous.app"
rm -rf "$PREVIOUS"
[[ -d "$DEST/Clodex.app" ]] && mv "$DEST/Clodex.app" "$PREVIOUS"
cp -R "$APP" "$DEST/"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/Clodex.app"
open "$DEST/Clodex.app"
echo "Clodex: $DEST/Clodex.app"
