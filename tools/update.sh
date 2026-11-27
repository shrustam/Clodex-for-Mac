#!/bin/zsh
# Clodex's self-update from a GitHub release (Clodex/Updater.swift runs it): tools/update.sh SOURCE TAG
# The release tag is fast-forwarded into the clean checkout SOURCE (the user's Local.xcconfig and Private/ are not
# tracked and stay), ./run.sh builds — before it touches the installed app — and installs and starts the new one.
# A failed build puts the checkout back (the old app keeps working); a new app that does not start within 30 s is
# replaced by the previous one (run.sh keeps it in $TMPDIR/Clodex-previous.app).
set -u
SOURCE=$1
TAG=$2
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
say() { print -r -- "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }
cd "$SOURCE" || { say "no source folder $SOURCE"; exit 2; }
say "update to $TAG in $SOURCE"
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then say "the checkout has changes: not updating"; exit 3; fi
OLD=$(git rev-parse HEAD)
git fetch --tags --force origin || { say "fetch failed"; exit 4; }
NEW=$(git rev-parse "refs/tags/$TAG^{commit}") || { say "no tag $TAG"; exit 5; }
# only a release on the official main, and only forward
git merge-base --is-ancestor "$NEW" origin/main || { say "$TAG is not on origin/main: refused"; exit 6; }
git merge-base --is-ancestor "$OLD" "$NEW" || { say "$TAG is not ahead of $OLD: refused"; exit 7; }
git merge --ff-only "$NEW" || { say "fast-forward failed"; exit 8; }
if ! ./run.sh; then
  say "build failed: back to $OLD"
  git reset --hard "$OLD"
  exit 9
fi
sleep 30
if pgrep -xq Clodex; then
  say "updated to $TAG ($NEW)"
  exit 0
fi
say "the new app did not start: back to the previous one"
DEST=/Applications; [[ -w $DEST ]] || DEST=~/Applications
PREVIOUS="${TMPDIR:-/tmp}/Clodex-previous.app"
if [[ -d $PREVIOUS ]]; then
  mv "$DEST/Clodex.app" "${TMPDIR:-/tmp}/Clodex-broken-$(date +%s).app" 2>/dev/null
  mv "$PREVIOUS" "$DEST/Clodex.app" && open "$DEST/Clodex.app"
fi
git reset --hard "$OLD"
exit 10
