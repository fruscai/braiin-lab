#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
tmp=$(mktemp -d "./.build-lab.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
name="Braiin Lab.app"
bundle="$tmp/$name"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
plist="$bundle/Contents/Info.plist"
if [ -f braiin-wordmark.png ]; then cp braiin-wordmark.png "$bundle/Contents/Resources/"; fi
if [ -f LocalBundleID.txt ]; then /usr/bin/plutil -replace CFBundleIdentifier -string "$(cat LocalBundleID.txt)" "$plist"; fi
if [ -f LocalMarks.json ]; then /usr/bin/plutil -insert LocalMarks -json "$(cat LocalMarks.json)" "$plist"; fi
if [ -f Threads.txt ]; then /usr/bin/plutil -insert HuddleThreadIDs -string "$(cat Threads.txt)" "$plist"; fi
if [ -f Tracked.txt ]; then /usr/bin/plutil -insert BraiinTracked -string "$(cat Tracked.txt)" "$plist"; fi
/usr/bin/swiftc -O Windows.swift Replies.swift DesktopActivity.swift Reader.swift DesktopGoal.swift GoalEditor.swift Stack.swift main.swift -o "$bundle/Contents/MacOS/BraiinLab"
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
