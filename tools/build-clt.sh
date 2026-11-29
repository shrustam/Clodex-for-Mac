#!/bin/zsh
# Build Clodex.app with the Command Line Tools alone (no Xcode, no XcodeGen): build/clt/Clodex.app, the same bundle
# xcodebuild makes from project.yml (the binary, the resources at the same paths, Info.plist with project.yml's
# properties, the icon, ONNX Runtime in Contents/Frameworks, the signature). It installs and starts nothing: run.sh does.
# Needs: xcode-select --install (swiftc, codesign, iconutil), python3, Vendor/onnxruntime (run.sh downloads it).
# Usage: tools/build-clt.sh [output folder]   (default build/clt)
set -e
cd "${0:A:h}/.."
ROOT=$PWD
OUT=${1:-build/clt}
[[ $OUT = /* ]] || OUT=$ROOT/$OUT
APP=$OUT/Clodex.app
STAGE=$OUT/stage
ORT=Vendor/onnxruntime
[[ -f $ORT/lib/libonnxruntime.1.dylib ]] || python3 -B Shared/Speech/onnxruntime.py --mac $ORT
[[ -f Local.xcconfig ]] || cp Local.xcconfig.example Local.xcconfig
setting() { sed -n "s/^ *$1 *= *\(.*\)$/\1/p" Local.xcconfig | tail -1 }
BUNDLE_ID=$(setting CLODEX_BUNDLE_ID)
IDENTITY=$(setting CODE_SIGN_IDENTITY)
BUNDLE_ID=${BUNDLE_ID:-com.robrogurus.Clodex}
IDENTITY=${IDENTITY:--}
TARGET=$(sed -n 's/^ *macOS: *"\(.*\)".*/\1/p' project.yml | head -1)
SDK=$(xcrun --show-sdk-path)
start=$SECONDS

rm -rf "$APP" "$STAGE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/models" "$APP/Contents/Resources/shared" \
  "$APP/Contents/Frameworks" "$STAGE"

# The sources of project.yml's target. The SDK's SwiftUI declares @State a macro too, and its plugin (SwiftUIMacros)
# comes only with Xcode: here the files that use it are compiled from a copy where @State is an alias of the same
# property wrapper (State<Value>), which is what @State was before the macro. Line numbers stay; errors name the source.
files=()
for dir in Clodex Private/Sources Shared/Speech/ML Shared/Speech/Speech Shared/AI Shared/Menu; do
  [[ -d $dir ]] || continue
  for f in $dir/**/*.swift(N); do
    if grep -qE '@State([^A-Za-z0-9_]|$)' $f; then
      mkdir -p "$STAGE/${f:h}"
      sed -E 's/@State([^A-Za-z0-9_]|$)/@_PropertyWrapperState\1/g' $f > "$STAGE/$f"
      files+=("$STAGE/$f")
    else
      files+=("$f")
    fi
  done
done
print 'import SwiftUI\n/// tools/build-clt.sh: @State without the SwiftUIMacros plugin\ntypealias _PropertyWrapperState = SwiftUI.State' \
  > "$STAGE/PropertyWrapperState.swift"
files+=("$STAGE/PropertyWrapperState.swift")

# Release as Xcode builds it (whole module, -O), Swift 5 mode, the bridging header and ONNX Runtime
set -o pipefail
swiftc -O -wmo -num-threads "$(sysctl -n hw.ncpu)" -swift-version 5 -module-name Clodex -parse-as-library \
  -target "arm64-apple-macos$TARGET" -sdk "$SDK" \
  -import-objc-header Clodex/Clodex-Bridging-Header.h -I $ORT/include -L $ORT/lib -lonnxruntime.1 -lbz2 \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -module-cache-path "$OUT/ModuleCache" -o "$APP/Contents/MacOS/Clodex" "${files[@]}" 2>&1 \
  | sed "s|$STAGE/||g"
compiled=$SECONDS

# Resources at project.yml's paths
cp Shared/Speech/Resources/models/silero_vad.onnx "$APP/Contents/Resources/models/"
for f in asr_catalog.json sound_listen.wav sound_think.wav sound_stop.wav metronome.wav assistant_default.md \
         prices.json tts_catalog.json tts_ruaccent.json; do
  cp Resources/shared/$f "$APP/Contents/Resources/shared/"
done
[[ -d Private/Resources/shared ]] && cp -R Private/Resources/shared/. "$APP/Contents/Resources/shared/"

# The asset catalog without actool (Xcode's): the app icon as AppIcon.icns, the menu bar icon as a 1x+2x TIFF that
# NSImage(named: "MenuIcon") finds as it finds it in Assets.car
ICONSET=$STAGE/AppIcon.iconset
mkdir -p "$ICONSET"
cp Clodex/Assets.xcassets/AppIcon.appiconset/icon_*.png "$ICONSET/"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
MENU=Clodex/Assets.xcassets/MenuIcon.imageset
tiffutil -cathidpicheck $MENU/menu_icon.png $MENU/menu_icon@2x.png -out "$APP/Contents/Resources/MenuIcon.tiff" 2>/dev/null

# Info.plist: Clodex/Info.plist with project.yml's info properties over it (as XcodeGen writes it) and the keys
# xcodebuild adds
python3 -B - "$ROOT" "$APP/Contents/Info.plist" "$BUNDLE_ID" "$TARGET" "$SDK" <<'PY'
import plistlib, re, subprocess, sys
root, out, bundle_id, target, sdk = sys.argv[1:]
with open(f"{root}/Clodex/Info.plist", "rb") as f:
    info = plistlib.load(f)
# project.yml's targets.Clodex.info.properties: plain «Key: value» lines, a comment after « #»
text = open(f"{root}/project.yml", encoding="utf-8").read()
block = re.search(r"^ +info:\n(?: +path:.*\n)? +properties:\n((?: {8,}.*\n)+)", text, re.M)
for line in (block.group(1) if block else "").splitlines():
    m = re.match(r"\s+(\w+):\s*(.*?)\s*(?:\s#.*)?$", line)
    if not m:
        continue
    key, value = m.groups()
    if value in ("true", "false"):
        value = value == "true"
    elif len(value) > 1 and value[0] == value[-1] and value[0] in "\"'":
        value = value[1:-1]
    info[key] = value
sdk_version = subprocess.run(["xcrun", "--sdk", sdk, "--show-sdk-version"], capture_output=True, text=True).stdout.strip()
sdk_build = subprocess.run(["xcrun", "--sdk", sdk, "--show-sdk-build-version"], capture_output=True, text=True).stdout.strip()
os_build = subprocess.run(["sw_vers", "-buildVersion"], capture_output=True, text=True).stdout.strip()
values = {"DEVELOPMENT_LANGUAGE": "en", "EXECUTABLE_NAME": "Clodex", "PRODUCT_NAME": "Clodex",
          "PRODUCT_BUNDLE_IDENTIFIER": bundle_id, "SRCROOT": root}
for key, value in list(info.items()):
    if isinstance(value, str):
        info[key] = re.sub(r"\$\((\w+)\)", lambda m: values.get(m.group(1), m.group(0)), value)
info.update({
    "CFBundleIconFile": "AppIcon",
    "CFBundleSupportedPlatforms": ["MacOSX"],
    "LSMinimumSystemVersion": target,
    "BuildMachineOSBuild": os_build,
    "DTCompiler": "com.apple.compilers.llvm.clang.1_0",
    "DTPlatformName": "macosx",
    "DTPlatformVersion": sdk_version,
    "DTSDKBuild": sdk_build,
    "DTSDKName": f"macosx{sdk_version}",
})
left = [k for k, v in info.items() if isinstance(v, str) and "$(" in v]
if left:
    sys.exit(f"Info.plist: unknown build settings in {left}")
with open(out, "wb") as f:
    plistlib.dump(info, f, sort_keys=True)
PY
print -n 'APPL????' > "$APP/Contents/PkgInfo"

# ONNX Runtime into Frameworks, then the signature: the library first, the app over it (ad hoc unless Local.xcconfig
# names an identity)
cp $ORT/lib/libonnxruntime.1.dylib "$APP/Contents/Frameworks/"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP/Contents/Frameworks/libonnxruntime.1.dylib"
codesign --force --sign "$IDENTITY" --timestamp=none --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict "$APP"
rm -rf "$STAGE"
echo "Clodex: $APP (compiled in $((compiled - start)) s, all in $((SECONDS - start)) s)"
