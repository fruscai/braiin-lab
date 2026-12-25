#!/bin/sh
# Build only the reviewed index in a temporary folder. Never launch the app.
set -eu
cd "$(dirname "$0")"
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git diff --cached --check
git ls-files --stage | while read -r mode object stage path; do
  case "$mode" in 100644|100755) ;; *) echo "Unexpected Git file mode"; exit 1;; esac
  case "$path" in
    .gitignore|build.sh|verify.sh|README.md|SECURITY.md|Info.plist|main.swift|Reader.swift|Replies.swift|DesktopGoal.swift|DesktopActivity.swift|GoalEditor.swift|Stack.swift|Windows.swift) ;;
    *) echo "Unexpected path in public index"; exit 1;;
  esac
done
git checkout-index -a --prefix="$tmp/"
cd "$tmp"
# Heuristics only. Review the staged patch separately before publication.
if LC_ALL=C grep -El '(/U[s]ers/[^/]+/|/var/fol[d]ers/|[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}|gh[pousr]_[[:alnum:]]{20,}|github_pat_[[:alnum:]_]{20,}|sk-[[:alnum:]_-]{20,}|BEGIN [A-Z ]*PRIVATE KEY|AKIA[A-Z0-9]{16}|[[:alnum:]_.+-]+@[[:alnum:]_.-]+[.][a-z]{2,})' .gitignore *.sh *.md *.swift Info.plist; then
  echo "Review possible private data"; exit 1
fi
echo "Source allowlist and pattern scan passed"
/usr/bin/swiftc -D BRAIIN_PANEL_CHECK *.swift -o "$tmp/size-check"
"$tmp/size-check" --check
sh build.sh
number=$(/usr/bin/plutil -extract CFBundleVersion raw Info.plist)
bundle=$(printf 'Braiin Lab %02d.app' "$number")
test "$(/usr/bin/plutil -extract CFBundleDisplayName raw "$bundle/Contents/Info.plist").app" = "$bundle"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/codesign --verify --deep --strict "$bundle"
test -x "$bundle/Contents/MacOS/BraiinLab"
if /usr/bin/plutil -extract LocalMarks json -o - "$bundle/Contents/Info.plist" >/dev/null 2>&1; then exit 1; fi
echo "Clean bundle verification passed"
