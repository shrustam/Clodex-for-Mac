#!/bin/zsh
# Build Clodex for Mac, put it into /Applications (~/Applications without write access there) and start it.
# One build for everyone (owner 29.11.2026): tools/build-clt.sh, swiftc with the Command Line Tools — CI builds the
# same way; Xcode is not needed (project.yml stays for opening the project in Xcode). Usage: ./run.sh
set -e
cd "${0:A:h}"
# the Command Line Tools when installed, as in CI's clt job, even where Xcode is selected; else what is selected
[[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]] && export DEVELOPER_DIR=/Library/Developer/CommandLineTools
[[ -f Local.xcconfig ]] || cp Local.xcconfig.example Local.xcconfig
# ONNX Runtime for the dictation (not in git: 48 MB), checked by NuGet's SHA-512
[[ -f Vendor/onnxruntime/lib/libonnxruntime.1.dylib ]] || python3 -B Shared/Speech/onnxruntime.py --mac Vendor/onnxruntime
# Clodex's main from GitHub by its URL (a fork as origin does not matter): the build's version is the commit of it the
# checkout stands on (tools/build-clt.sh). Offline the last one fetched is used.
# At most 60 s: a network that holds the connection must not hold the build (30.11.2026); a fetch still going then is
# left to end by itself (no process is killed), the build counts from the last fetched main.
GIT_TERMINAL_PROMPT=0 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 fetch --quiet \
  https://github.com/shrustam/Clodex-for-Mac.git +main:refs/remotes/clodex/main >/dev/null 2>&1 &
fetch=$!
for i in {1..120}; do kill -0 $fetch 2>/dev/null || break; sleep 0.5; done
if kill -0 $fetch 2>/dev/null; then echo "GitHub is slow to answer: the version is counted from the last fetched main"
elif ! wait $fetch; then echo "GitHub did not answer: the version is counted from the last fetched main"; fi
tools/build-clt.sh
APP=build/clt/Clodex.app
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
# the Claude chat that installed Clodex (owner 01.12.2026: the default dispatcher), recorded at the first install only;
# a Codex installer is not recorded (no thread id is known to be given to its commands)
INSTALLER="$HOME/Library/Application Support/Clodex/installer.json"
if [[ ! -e "$INSTALLER" && "${CLAUDE_CODE_HOST_SESSION_ID:-}" =~ '^local_[A-Za-z0-9-]{1,64}$' ]]; then
  mkdir -p "${INSTALLER:h}"
  printf '{"agent":"claude","id":"%s","at":"%s"}\n' "$CLAUDE_CODE_HOST_SESSION_ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$INSTALLER"
fi
open -g "$DEST/Clodex.app"   # in the background: a restart does not take the user's screen (owner 28.11.2026)
echo "Clodex: $DEST/Clodex.app"
