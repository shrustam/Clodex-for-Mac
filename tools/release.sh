#!/bin/zsh
# Publish a release of Clodex for Mac: tools/release.sh X.Y.Z "what changed"
# The version goes into project.yml, a commit and the tag vX.Y.Z go to origin/main, and a GitHub release is made from
# the tag. Every Clodex with auto-update on (Settings → General) installs it within 6 hours (Clodex/Updater.swift).
set -e
cd "${0:A:h}/.."
VERSION=$1
NOTES=${2:-"Clodex for Mac $VERSION"}
[[ $VERSION =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "usage: tools/release.sh X.Y.Z \"notes\""; exit 1; }
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "commit your changes first"; exit 1; }
[[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || { echo "release from main"; exit 1; }
git pull --ff-only
BUILD=$(( $(sed -n 's/^ *CFBundleVersion: "\([0-9]*\)".*/\1/p' project.yml) + 1 ))
sed -i '' -e "s/^\( *CFBundleShortVersionString: \)\"[^\"]*\"/\1\"$VERSION\"/" -e "s/^\( *CFBundleVersion: \)\"[^\"]*\"/\1\"$BUILD\"/" project.yml
git commit -q -m "Release v$VERSION" project.yml
git tag -a "v$VERSION" -m "Clodex for Mac $VERSION"
git push -q origin main "v$VERSION"
# the ready app: built from a clean clone of the tag (no Private/, no local signing) as every Clodex builds itself
# (tools/build-clt.sh), signed to run locally (ad hoc)
WORK=$(mktemp -d)
git clone -q --branch "v$VERSION" "$(git remote get-url origin)" "$WORK/src"
cp Local.xcconfig.example "$WORK/src/Local.xcconfig"
[[ -d Vendor/onnxruntime ]] && mkdir -p "$WORK/src/Vendor" && cp -R Vendor/onnxruntime "$WORK/src/Vendor/"
(cd "$WORK/src" && [[ -f Vendor/onnxruntime/lib/libonnxruntime.1.dylib ]] || python3 -B Shared/Speech/onnxruntime.py --mac Vendor/onnxruntime
 [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]] && export DEVELOPER_DIR=/Library/Developer/CommandLineTools
 tools/build-clt.sh)
ZIP="$WORK/Clodex-$VERSION-macOS-arm64.zip"
ditto -c -k --keepParent "$WORK/src/build/clt/Clodex.app" "$ZIP"
SUM=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
gh release create "v$VERSION" --title "Clodex for Mac $VERSION" "$ZIP" \
  --notes "$NOTES"$'\n\n'"Ready app (Apple silicon, macOS 15+, ad hoc signed): $(basename $ZIP), SHA-256 $SUM. Install steps: README."
rm -rf "$WORK"
echo "released v$VERSION"
