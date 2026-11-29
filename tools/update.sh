#!/bin/zsh
# Clodex's update from GitHub's main (owner 30.11.2026: no releases; Settings → General → Updates → Update runs it):
# tools/update.sh SOURCE
# Clodex's main, fetched by its URL into refs/remotes/clodex/main, comes into the checkout SOURCE on the branch main or
# mine only (another branch — a pull request's — is left alone, exit 12, unless main has all of it: then back to mine,
# or main): fast-forwarded, or — when the user's own
# committed changes are there (owner 28.11.2026: users improve their own Clodex) — merged into them. A merge that
# conflicts is aborted and the old app keeps working (exit 11: the user's AI agent merges it by hand and runs ./run.sh;
# the new app sees its new version by itself). Uncommitted changes stop the update (exit 3); an untracked file in the
# way too (exit 13). Local.xcconfig and Private/ are not tracked and stay. ./run.sh builds — before it touches the
# installed app — and installs and starts the new one. A failed build puts the checkout back (the old app keeps
# working); a new app that does not start within 30 s is replaced by the previous one (run.sh keeps it in
# $TMPDIR/Clodex-previous.app). CLODEX_UPSTREAM overrides the URL (tests).
set -u
SOURCE=$1
UPSTREAM=${CLODEX_UPSTREAM:-https://github.com/shrustam/Clodex-for-Mac.git}
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" GIT_TERMINAL_PROMPT=0
say() { print -r -- "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }
cd "$SOURCE" || { say "no source folder $SOURCE"; exit 2; }
BRANCH=$(git symbolic-ref -q --short HEAD)
say "update from main in $SOURCE (${BRANCH:-detached})"
changed=$(git status --porcelain --untracked-files=no)
if [[ -n $changed ]]; then say "the checkout has uncommitted changes: not updating"; print -r -- "$changed" | head -10; exit 3; fi
# «step …:» lines: Clodex follows them in this log for its progress bar (Updater.stage)
say "step fetch: downloading Clodex's main"
git fetch --quiet "$UPSTREAM" +main:refs/remotes/clodex/main || { say "fetch failed"; exit 4; }
NEW=$(git rev-parse refs/remotes/clodex/main)
if [[ $BRANCH != main && $BRANCH != mine ]]; then
  # owner 30.11.2026: an agent left the checkout on its pull request's branch, and Update refused. A branch whose
  # changes are all in main already (its pull request merged, squashed or not: merging it into main changes nothing)
  # loses nothing: back to mine (main without it). A branch with changes main lacks is work in progress: left alone.
  HOME_BRANCH=main
  git show-ref -q --verify refs/heads/mine && HOME_BRANCH=mine
  merged=$(git merge-tree --write-tree "$NEW" HEAD 2>/dev/null | head -1)
  if [[ -n $merged && $merged == $(git rev-parse "$NEW^{tree}") ]]; then
    say "the branch ${BRANCH:-(detached HEAD)} has nothing Clodex's main lacks: back to $HOME_BRANCH"
    git switch -q "$HOME_BRANCH" || { say "could not switch to $HOME_BRANCH"; exit 12; }
    BRANCH=$HOME_BRANCH
  else
    say "on the branch ${BRANCH:-(detached HEAD)}, with changes Clodex's main lacks: updates come to main or mine only"
    exit 12
  fi
fi
OLD=$(git rev-parse HEAD)
if git merge-base --is-ancestor "$NEW" "$OLD"; then say "main ($NEW) is in the checkout already"; exit 7; fi

# git's own words when an untracked file stands where main brings one: nothing was changed
in_the_way() { [[ $1 == *"untracked working tree files would be overwritten"* ]] }
say "step merge: main into $BRANCH"
if git merge-base --is-ancestor "$OLD" "$NEW"; then
  out=$(git merge --ff-only "$NEW" 2>&1) || {
    print -r -- "$out"
    in_the_way "$out" && { say "an untracked file is in the way: not updated"; exit 13; }
    say "fast-forward failed"; exit 8
  }
else
  # the user's own commits: main merged into them
  say "the checkout has its own commits ($(git rev-list --count --no-merges "$NEW..$OLD")): merging main into them"
  out=$(git merge --no-edit -m "Merge Clodex main into $BRANCH" "$NEW" 2>&1) || {
    print -r -- "$out"
    git merge --abort 2>/dev/null; git reset -q --hard "$OLD"
    in_the_way "$out" && { say "an untracked file is in the way: not updated"; exit 13; }
    say "the user's changes conflict with main: not updated (the old app keeps working)"
    exit 11
  }
fi
say "step build: ./run.sh"
if ! ./run.sh; then
  say "build failed: back to $OLD"
  git reset -q --hard "$OLD"
  exit 9
fi
sleep 30
if pgrep -xq Clodex; then
  say "updated to main $NEW"
  exit 0
fi
say "the new app did not start: back to the previous one"
DEST=/Applications; [[ -w $DEST ]] || DEST=~/Applications
PREVIOUS="${TMPDIR:-/tmp}/Clodex-previous.app"
if [[ -d $PREVIOUS ]]; then
  mv "$DEST/Clodex.app" "${TMPDIR:-/tmp}/Clodex-broken-$(date +%s).app" 2>/dev/null
  mv "$PREVIOUS" "$DEST/Clodex.app" && open -g "$DEST/Clodex.app"
fi
git reset -q --hard "$OLD"
exit 10
