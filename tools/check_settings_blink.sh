#!/bin/zsh
# Checks on the running Clodex that every settings section can be lit and really blinks (owner 28.11.2026): each one
# is shown with `Clodex --show-settings <tab> <section>`, eight screenshots are taken while it blinks, and the light
# orange of the lit rows is counted on each; a section blinks when the count rises and falls. Needs macOS's Screen
# Recording for the terminal or agent that runs it. Extra sections: tools/check_settings_blink.sh "Tab|Section" …
set -u
cd "${0:A:h}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
swiftc -O orange_pixels.swift -o "$work/orange" || exit 2
app=/Applications/Clodex.app/Contents/MacOS/Clodex
sections=(
  "General|Mac" "General|Permissions" "General|Updates"
  "AI|Provider" "AI|Assistant Prompt" "AI|MCP servers"
  "Speech|Conversation" "Speech|Recognizer" "Speech|Dictation" "Speech|Voice"
  "Corrector|Correcting" "Corrector|Prompt"
  "Keyboard|Shift" "Keyboard|Fn" "Keyboard|Status"
  "Executors|Your agents" "Executors|Project executors"
  "Other|Menu bar" "Other|Welcome"
  "$@"
)
failed=0
for item in $sections; do
  tab=${item%%|*}; section=${item#*|}
  rm -f $work/*.png
  $app --show-settings "$tab" "$section"
  sleep 0.6
  for i in {1..8}; do screencapture -x -D1 -t png $work/$i.png; sleep 0.18; done
  counts=($($work/orange $work/*.png))
  min=${counts[1]}; max=${counts[1]}
  for c in $counts; do (( c < min )) && min=$c; (( c > max )) && max=$c; done
  if (( max - min > 3000 )); then print "ok    $tab → $section"; else print "FAIL  $tab → $section (no blink seen)"; (( failed++ )); fi
  sleep 3.2   # the blink ends before the next one
done
print "settings blink: $(( ${#sections} - failed )) of ${#sections} sections blink"
exit $(( failed > 0 ))
