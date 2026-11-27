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
