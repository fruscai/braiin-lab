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
BRAIIN_SKIP_INDEX=1 sh build.sh
number=$(/usr/bin/plutil -extract CFBundleVersion raw Info.plist)
bundle=$(printf 'Braiin Lab %02d.app' "$number")
plist="$bundle/Contents/Info.plist"
/usr/bin/plutil -lint "$plist"
for key in CFBundleName CFBundleDisplayName; do
  test "$(/usr/bin/plutil -extract "$key" raw "$plist").app" = "$bundle"
done
test "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$plist")" = "app.braiin.lab"
test "$(/usr/bin/plutil -extract CFBundleExecutable raw "$plist")" = "BraiinLab"
for key in LocalMarks BraiinTracked HuddleThreadIDs; do
  if /usr/bin/plutil -type "$key" "$plist" >/dev/null 2>&1; then
    echo "Private setting in public build: $key" >&2
    exit 1
  fi
done
/usr/bin/plutil -convert xml1 -o "$tmp/source.plist" Info.plist
/usr/bin/plutil -convert xml1 -o "$tmp/public.plist" "$plist"
cmp "$tmp/source.plist" "$tmp/public.plist"
(
  cd "$bundle"
  find . ! -type d -print > "$tmp/files"
  LC_ALL=C sort "$tmp/files" > "$tmp/contents"
  printf '%s\n' ./Contents/Info.plist ./Contents/MacOS/BraiinLab ./Contents/_CodeSignature/CodeResources | cmp - "$tmp/contents"
  test -z "$(find . -type l -print)"
)
/usr/bin/codesign --verify --deep --strict "$bundle"
test -x "$bundle/Contents/MacOS/BraiinLab"
echo "Clean bundle verification passed"
