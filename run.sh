#!/bin/zsh
# Build Clodex for Mac, put it into /Applications (~/Applications without write access there) and start it.
# With Xcode and XcodeGen (brew install xcodegen) it builds with xcodebuild; otherwise with swiftc alone
# (tools/build-clt.sh: the Command Line Tools are enough). Usage: ./run.sh
set -e
cd "${0:A:h}"
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[[ -f Local.xcconfig ]] || cp Local.xcconfig.example Local.xcconfig
# ONNX Runtime for the dictation (not in git: 48 MB), checked by NuGet's SHA-512
[[ -f Vendor/onnxruntime/lib/libonnxruntime.1.dylib ]] || python3 -B Shared/Speech/onnxruntime.py --mac Vendor/onnxruntime
if xcodebuild -version >/dev/null 2>&1 && command -v xcodegen >/dev/null; then
  xcodegen generate --quiet
  # no -allowProvisioningUpdates: the Mac app needs no profile from Apple, and every build that asks Xcode's account for
  # one is a chance for that account's sign-in to break (owner 28.11.2026: Xcode signed out twice)
  xcodebuild -project Clodex.xcodeproj -scheme Clodex -configuration Release -derivedDataPath build -quiet build
  APP=build/Build/Products/Release/Clodex.app
else
  tools/build-clt.sh
  APP=build/clt/Clodex.app
fi
DEST=/Applications
[[ -w $DEST ]] || DEST=~/Applications
mkdir -p "$DEST"
# a quiet moment (owner 27.11.2026): while the running Clodex speaks, thinks, hears or corrects, its busy file holds its
# pid and why; wait until it has been gone 3 seconds in a row (a reply begins right after the thinking ends; 28.11.2026
# a restart came in such a gap), at most 5 minutes
BUSY="$HOME/Library/Application Support/Clodex/busy"
quiet=0
for i in {1..300}; do
  if [[ -f "$BUSY" ]] && kill -0 "$(head -1 "$BUSY")" 2>/dev/null; then
    [[ -n "$said" ]] || echo "Clodex is busy ($(sed -n 2p "$BUSY")): waiting for a quiet moment…"
    said=1
    quiet=0
  else
    (( ++quiet >= 3 )) && break
  fi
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
open -g "$DEST/Clodex.app"   # in the background: a restart does not take the user's screen (owner 28.11.2026)
echo "Clodex: $DEST/Clodex.app"
