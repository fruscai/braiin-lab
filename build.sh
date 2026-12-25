#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
tmp=$(mktemp -d "./.build-lab.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
number=$(/usr/bin/plutil -extract CFBundleVersion raw Info.plist)
case "$number" in ""|*[!0-9]*) echo "Invalid build number" >&2; exit 1;; esac
display=$(printf 'Braiin Lab %02d' "$number")
name="$display.app"
bundle="$tmp/$name"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
plist="$bundle/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleName -string "$display" "$plist"
/usr/bin/plutil -replace CFBundleDisplayName -string "$display" "$plist"
if [ -f braiin-wordmark.png ]; then cp braiin-wordmark.png "$bundle/Contents/Resources/"; fi
if [ -f LocalBundleID.txt ]; then /usr/bin/plutil -replace CFBundleIdentifier -string "$(cat LocalBundleID.txt)" "$plist"; fi
if [ -f LocalMarks.json ]; then /usr/bin/plutil -insert LocalMarks -json "$(cat LocalMarks.json)" "$plist"; fi
if [ -f Threads.txt ]; then /usr/bin/plutil -insert HuddleThreadIDs -string "$(cat Threads.txt)" "$plist"; fi
if [ -f Tracked.txt ]; then /usr/bin/plutil -insert BraiinTracked -string "$(cat Tracked.txt)" "$plist"; fi
set -- Windows.swift Replies.swift DesktopActivity.swift Reader.swift DesktopGoal.swift GoalEditor.swift Stack.swift main.swift
# Inspect the compiler's output for this exact source set before replacement.
# Missing controls or action references stop packaging. Live testing is separate.
/usr/bin/swiftc -whole-module-optimization -emit-silgen "$@" -o "$tmp/controls.sil"
for label in openAccessibility reloadPanel resizePanel minimizePanel restorePanel "Compact Size" "Hide Braiin" "Quit Braiin Lab" \
  "Check for Updates" Agents Threads Documents "Read full message" "Needs input" openParent \
  "Use six-point framework" "Save & Start" "Pause Goal" "Resume Goal" "Remove Goal" "Open chat" "Close chat window"; do
  grep -Fq "string_literal utf8 \"$label\"" "$tmp/controls.sil" || { echo "Missing control: $label" >&2; exit 1; }
done
for action in Feed.openAccessibility App.drag App.toggleVisibility App.toggleFold App.compactPanel Feed.setFolded Feed.setLarge \
  Feed.respond Feed.toggleGoal Feed.removeGoal Feed.edit Feed.open Feed.closeChat Feed.reload Feed.pin \
  Feed.undo Feed.checkForUpdates Feed.readActivity; do
  grep -Fq "function_ref $action(" "$tmp/controls.sil" || { echo "Missing action: $action" >&2; exit 1; }
done
echo "Compiled control and action inventory passed"
/usr/bin/swiftc -O "$@" -o "$bundle/Contents/MacOS/BraiinLab"
# Check the linked executable too, including any future helper source.
/usr/bin/nm -u "$bundle/Contents/MacOS/BraiinLab" > "$tmp/imports"
if grep -Eq '_(CGWarpMouseCursorPosition|CGDisplayMoveCursorToPoint|CGEventPost|CGEventCreateMouseEvent|CGEventCreateKeyboardEvent|CGPostMouseEvent|CGPostKeyboardEvent|CGPostScrollWheelEvent)' "$tmp/imports"; then
  echo "Unexpected cursor or keyboard control in Lab. Existing app unchanged." >&2
  exit 1
fi
echo "Input injection import check passed"
/usr/bin/codesign --force -s "${BRAIIN_SIGN_IDENTITY:--}" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
if [ -e "$name" ]; then
  if /usr/bin/pgrep -x BraiinLab >/dev/null; then
    echo "Quit Braiin Lab before replacing the app. Your installed copy is unchanged." >&2
    exit 1
  fi
  [ ! -L "$name" ] && [ -f "$name/Contents/MacOS/BraiinLab" ] || exit 1
  backup=".previous-lab-$(date +%Y%m%d%H%M%S).app"
  [ ! -e "$backup" ] || exit 1
  mv "$name" "$backup"
  mv "$bundle" "$name" || { mv "$backup" "$name"; exit 1; }
else
  mv "$bundle" "$name"
fi
echo "Built and verified $name"
if [ "${BRAIIN_SKIP_INDEX:-0}" != 1 ]; then
  app="$(pwd -P)/$name"
  registry=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  if [ -x "$registry" ]; then "$registry" "$app" || echo "App registration unavailable" >&2; fi
  /usr/bin/mdimport -i "$app" || echo "Spotlight import unavailable" >&2
  attempt=0
  while [ "$attempt" -lt 75 ]; do
    if /usr/bin/mdfind "kMDItemDisplayName == '$display'cd && kMDItemContentType == 'com.apple.application-bundle'" | grep -Fxq "$app"; then
      echo "Spotlight found $display"
      exit 0
    fi
    attempt=$((attempt+1))
    if [ "$attempt" -eq 12 ]; then /usr/bin/mdimport -i "$app" || true; fi
    sleep 1
  done
  echo "Spotlight has not indexed $display yet." >&2
fi
