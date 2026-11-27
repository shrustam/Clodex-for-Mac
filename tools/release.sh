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
gh release create "v$VERSION" --title "Clodex for Mac $VERSION" --notes "$NOTES"
echo "released v$VERSION"
