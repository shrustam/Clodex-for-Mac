#!/bin/zsh
# Build Clodex.app with the Command Line Tools alone (no Xcode, no XcodeGen): build/clt/Clodex.app, the same bundle
# xcodebuild makes from project.yml (the binary, the resources at the same paths, Info.plist with project.yml's
# properties, the icon, ONNX Runtime in Contents/Frameworks, the signature). It installs and starts nothing: run.sh does.
# Needs: xcode-select --install (swiftc, codesign, iconutil), python3, Vendor/onnxruntime (run.sh downloads it).
# Usage: tools/build-clt.sh [output folder]   (default build/clt)
set -e
setopt extendedglob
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
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks" "$STAGE"

# project.yml's target, read from project.yml itself (one description for both builds): «src DIR» for a folder of
# Swift sources, «res PATH SUBPATH» for a file or folder copied into Contents/Resources/SUBPATH; an optional one that is
# missing is left out, a missing required one stops the build
parts=("${(@f)$(python3 -B - "$ROOT/project.yml" <<'PY'
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read()
block = re.search(r"^    sources:\n(.*?)^    \w", text, re.M | re.S)
items = re.split(r"^ +- path: *", block.group(1) if block else "", flags=re.M)[1:]
if not items:
    sys.exit("project.yml: no sources found")
for item in items:
    path = item.split()[0]
    optional = re.search(r"^\s+optional: *true", item, re.M) is not None
    if not os.path.exists(path):
        if optional:
            continue
        sys.exit(f"project.yml: {path} is missing")
    copy = re.search(r"copyFiles: *\{destination: *resources, *subpath: *(\w+)\}", item)
    if copy:
        print("res", path, copy.group(1))
    elif os.path.isdir(path):
        print("src", path)
    else:
        sys.exit(f"project.yml: {path} is neither a folder of sources nor a resource this build knows")
PY
)}")
(( ${#parts} )) || exit 1

# The sources. The SDK's SwiftUI declares @State a macro too, and its plugin (SwiftUIMacros) comes only with Xcode:
# here the files that use it are compiled from a copy where @State is an alias of the same property wrapper
# (State<Value>), which is what @State was before the macro. Line numbers stay; errors name the source.
# Anything else in a source folder Xcode would put into the app too: this build stops rather than leave it out.
files=()
for part in $parts; do
  kind=${part%% *}; dir=${${part#* }%% *}
  [[ $kind = src ]] || continue
  extra=($dir/**/*~*.swift~*.h~*/Info.plist~*.xcassets~*.xcassets/*(N.))
  (( ${#extra} == 0 )) || { print -u2 "tools/build-clt.sh does not know what to do with: $extra"; exit 1; }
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
for part in $parts; do
  kind=${part%% *}; rest=${part#* }; src=${rest% *}; sub=${rest##* }
  [[ $kind = res ]] || continue
  mkdir -p "$APP/Contents/Resources/$sub"
  if [[ -d $src ]]; then cp -R "$src/." "$APP/Contents/Resources/$sub/"; else cp "$src" "$APP/Contents/Resources/$sub/"; fi
done

# The asset catalog without actool (Xcode's): the app icon as AppIcon.icns, the menu bar icon as a 1x+2x TIFF that
# NSImage(named: "MenuIcon") finds as it finds it in Assets.car
ICONSET=$STAGE/AppIcon.iconset
mkdir -p "$ICONSET"
cp Clodex/Assets.xcassets/AppIcon.appiconset/icon_*.png "$ICONSET/"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
MENU=Clodex/Assets.xcassets/MenuIcon.imageset
tiffutil -cathidpicheck $MENU/menu_icon.png $MENU/menu_icon@2x.png -out "$APP/Contents/Resources/MenuIcon.tiff" 2>/dev/null

# The version (owner 30.11.2026: no releases, updates come from GitHub's main): the commit of Clodex's main this build
# stands on — ClodexBase, the newest commit of refs/remotes/clodex/main in HEAD (run.sh fetches it from GitHub by URL,
# so a fork as origin does not matter), else HEAD — its commit time (ClodexBaseTime, CFBundleShortVersionString
# YYYY.MM.DD.HHMM in UTC) and the user's own commits on top of it (ClodexOwn). Not a git checkout: version 0.
BASE="" BASE_TIME=0 OWN=0
if git rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; then
  if git rev-parse -q --verify 'refs/remotes/clodex/main^{commit}' >/dev/null 2>&1; then
    BASE=$(git merge-base HEAD refs/remotes/clodex/main 2>/dev/null || true)
  fi
  if [[ -n $BASE ]]; then OWN=$(git rev-list --count --no-merges "$BASE..HEAD"); else BASE=$(git rev-parse HEAD); fi
  BASE_TIME=$(git log -1 --format=%ct "$BASE")
fi

# Info.plist: Clodex/Info.plist with project.yml's info properties over it (as XcodeGen writes it), the version and
# the keys xcodebuild adds
python3 -B - "$ROOT" "$APP/Contents/Info.plist" "$BUNDLE_ID" "$TARGET" "$SDK" "$BASE" "$BASE_TIME" "$OWN" <<'PY'
import plistlib, re, subprocess, sys, time
root, out, bundle_id, target, sdk, base, base_time, own = sys.argv[1:]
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
if base:
    t = time.gmtime(int(base_time))
    info.update({"CFBundleShortVersionString": time.strftime("%Y.%m.%d.%H%M", t), "CFBundleVersion": time.strftime("%Y%m%d%H%M", t),
                 "ClodexBase": base, "ClodexBaseTime": int(base_time), "ClodexOwn": int(own)})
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

# ONNX Runtime into Frameworks, then the signature: the library first, the app over it. The identity Local.xcconfig
# names (an Apple team), else Clodex's own certificate on this Mac (tools/signing.sh: the permissions outlive the
# build), else — in CI, or with CLODEX_AD_HOC=1 — ad hoc. The keychain is unlocked just before signing.
cp $ORT/lib/libonnxruntime.1.dylib "$APP/Contents/Frameworks/"
SIGN=(--sign "$IDENTITY")
if [[ $IDENTITY == - && -z ${CI:-} && -z ${CLODEX_AD_HOC:-} ]]; then
  SIGN=(--keychain "$(tools/signing.sh --keychain)" --sign "$(tools/signing.sh "$BUNDLE_ID")")
fi
codesign --force $SIGN --timestamp=none "$APP/Contents/Frameworks/libonnxruntime.1.dylib"
codesign --force $SIGN --timestamp=none --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict "$APP"

# Self-tests of the new binary before anything installs it (run.sh and the app's Update both build here; a failure
# stops run.sh, so the installed app stays). Only checks that write nothing to the live database, UserDefaults or the
# user's files, need no network, model, microphone, window or running Clodex, and pass on a Mac without Claude or
# Codex data. Left out: --gate-test, --notices-test, --session-link-test, --questions-test (the live database),
# --stopwords-test (UserDefaults), --text-block-test (the database and the app's singletons), --session-find-test
# (reads this Mac's real chats, with a time limit). The locale is pinned: --received-test builds its dates with the
# current calendar, which a non-Gregorian locale changes; git's user and system config are left out (a test's scratch
# repository: commit signing there would fail its commit).
# The other *-test commands stay out: they touch the live data, devices (audio, keyboard layouts) or the network.
TESTS=(--database-test --tool-detail-test --escalation-test --received-test --corrector-test --stop-tip-test --receipt-test --joint-list-test --quick-next-test --turn-end-test --own-asks-test --prompt-parts-test --dispatcher-test --watch-end-test --context-test --links-test --arrow-test --compact-session-test --voice-pack-test --voice-language-test --try-test --limit-pause-test --date-speech-test --retry-test)
for t in $TESTS; do
  if ! out=$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "$APP/Contents/MacOS/Clodex" $t -AppleLocale en_US_POSIX 2>&1); then
    print -r -- "$out"
    print -u2 "Self-test failed: $t (the new build is not installed)"
    exit 1
  fi
  lines=("${(@f)out}")
  print -r -- "self-test ${t#--}: ${lines[-1]}"
done
rm -rf "$STAGE"
echo "Clodex: $APP (compiled in $((compiled - start)) s, all in $((SECONDS - start)) s)"
