#!/bin/zsh
# Clodex's update from GitHub's main (owner 30.11.2026: no releases; Settings → General → Updates → Update runs it):
# tools/update.sh SOURCE [COMMIT]
# COMMIT: the commit of main Clodex showed the user with what is new (owner 30.11.2026: its date, time and hash); it is
# installed, not a main that moved since the check. A main that no longer has it (rewritten) updates nothing (exit 14).
# Clodex's main, fetched by its URL into refs/remotes/clodex/main, comes into the checkout SOURCE on its branch main
# (owner 30.11.2026: one branch; users and their agents work in main; a checkout left on another branch — a pull
# request's — goes back to main, that branch's commits stay in it): fast-forwarded, or — when the user's own
# committed changes are there (owner 28.11.2026: users improve their own Clodex) — merged into them. A merge that
# conflicts is aborted and the old app keeps working (exit 11: the user's AI agent merges it by hand and runs ./run.sh;
# the new app sees its new version by itself). Uncommitted changes stop the update (exit 3); an untracked file in the
# way too (exit 13). Local.xcconfig and Private/ are not tracked and stay. ./run.sh builds — before it touches the
# installed app — and installs and starts the new one. A failed build puts the checkout back (the old app keeps
# working); a new app that does not start within 30 s is replaced by the previous one (run.sh keeps it in
# $TMPDIR/Clodex-previous.app). CLODEX_UPSTREAM overrides the URL (tests).
set -u
SOURCE=$1 TARGET=${2:-}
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
# a stalled transfer ends by itself (git's own limit; Clodex kills no process)
git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 fetch --quiet "$UPSTREAM" +main:refs/remotes/clodex/main \
  || { say "fetch failed"; exit 4; }
NEW=$(git rev-parse refs/remotes/clodex/main)
if [[ -n $TARGET ]]; then
  if ! git merge-base --is-ancestor "$TARGET" "$NEW" 2>/dev/null; then
    say "main ($NEW) no longer has the commit shown ($TARGET): not updating"; exit 14
  fi
  TARGET=$(git rev-parse "$TARGET^{commit}")
  [[ $TARGET == "$NEW" ]] || say "main moved since the check: installing the commit shown, $TARGET"
  NEW=$TARGET
fi
if [[ $BRANCH != main ]]; then
  # owner 30.11.2026: an agent left the checkout on its pull request's branch, and Update refused. Nothing is
  # uncommitted (above), so going back to main loses nothing: the branch keeps its commits.
  if [[ -z $BRANCH ]] && ! git merge-base --is-ancestor HEAD main 2>/dev/null; then
    BRANCH=detached-$(date +%Y%m%d-%H%M%S)   # not on a branch: its commits get one, not only the reflog
    git branch "$BRANCH" HEAD
  fi
  say "on the branch ${BRANCH:-(detached HEAD)}: back to main (its commits stay in it)"
  git switch -q main 2>/dev/null || git switch -q -c main "$NEW" || { say "could not switch to main"; exit 12; }
  BRANCH=main
fi
OLD=$(git rev-parse HEAD)
# git's own words when an untracked file stands where main brings one: nothing was changed
in_the_way() { [[ $1 == *"untracked working tree files would be overwritten"* ]] }
say "step merge: main into $BRANCH"
if git merge-base --is-ancestor "$NEW" "$OLD"; then
  # the app asks only when its build lacks main: main came into the checkout another way (a pull, an agent's merge)
  # and was not built (30.11.2026: it ended «up to date» on the old build), so it is built now
  say "main ($NEW) is in the checkout already: building it"
elif git merge-base --is-ancestor "$OLD" "$NEW"; then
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
DEST=/Applications; [[ -w $DEST ]] || DEST=~/Applications
# the app itself: its binary started with no arguments. Clodex --watch, --codex-turn and the other helpers run the same
# binary (its name alone counted them, 30.11.2026: a new app that did not start passed while a helper ran); the ones
# running before the install are not the new app
app_pids() { pgrep -fx "$DEST/Clodex.app/Contents/MacOS/Clodex" | sort }
BEFORE=$(app_pids)
say "step build: ./run.sh"
if ! ./run.sh; then
  say "build failed: back to $OLD"
  git reset -q --hard "$OLD"
  exit 9
fi
sleep 30
if [[ -n $(comm -13 <(print -r -- "$BEFORE") <(app_pids)) ]]; then
  say "updated to main $NEW"
  exit 0
fi
say "the new app did not start: back to the previous one"
PREVIOUS="${TMPDIR:-/tmp}/Clodex-previous.app"
if [[ -d $PREVIOUS ]]; then
  mv "$DEST/Clodex.app" "${TMPDIR:-/tmp}/Clodex-broken-$(date +%s).app" 2>/dev/null
  mv "$PREVIOUS" "$DEST/Clodex.app" && open -g "$DEST/Clodex.app"
fi
git reset -q --hard "$OLD"
exit 10
