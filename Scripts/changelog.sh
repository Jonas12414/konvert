#!/usr/bin/env bash
# T17w: a CHANGELOG.md section from the PRs merged since the last v<x.y.z> tag, read from git only (no network):
#   squash merges  "T17u: first-run welcome … (#20)"     → the subject as it is
#   merge commits  "Merge pull request #4 from a/b"       → the PR title (first body line) + " (#4)"
#   other commits on the first-parent line are skipped unless --include-commits.
# Prints the section; --write puts it at the top of CHANGELOG.md (refuses when that version has a section already).
# Release flow: bump VERSION → Scripts/changelog.sh --write → edit the wording → commit → git tag v<version>.
# The app's What's new window shows the section of the running version (Changelog.userFacing drops "T17u: " and "(#20)").
#
#   Scripts/changelog.sh [--version 0.3.0] [--since <tag-or-ref>] [--date 2026-10-21] [--include-commits] [--write]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

VERSION=""
SINCE=""
DATE=$(date +%F)
INCLUDE_COMMITS=0
WRITE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION=$2; shift 2 ;;
    --since) SINCE=$2; shift 2 ;;
    --date) DATE=$2; shift 2 ;;
    --include-commits) INCLUDE_COMMITS=1; shift ;;
    --write) WRITE=1; shift ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# The next release: the VERSION file (first line that isn't empty or a comment).
if [[ -z "$VERSION" ]]; then
  VERSION=$(grep -v '^[[:space:]]*#' VERSION | grep -v '^[[:space:]]*$' | head -n 1 | tr -d '[:space:]')
fi
[[ -n "$VERSION" ]] || { echo "no version: pass --version or fill VERSION" >&2; exit 2; }

if [[ -z "$SINCE" ]]; then
  SINCE=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
fi
RANGE=HEAD
[[ -n "$SINCE" ]] && RANGE="$SINCE..HEAD"

ENTRIES=""
for commit in $(git rev-list --first-parent "$RANGE"); do
  subject=$(git log -1 --format=%s "$commit")
  line=""
  if [[ "$subject" =~ ^Merge\ pull\ request\ \#([0-9]+)\  ]]; then
    number=${BASH_REMATCH[1]}
    title=$(git log -1 --format=%b "$commit" | sed -n '/[^[:space:]]/{p;q;}')
    [[ -n "$title" ]] || title=$subject
    line="$title (#$number)"
  elif [[ "$subject" =~ \(\#[0-9]+\)$ ]]; then
    line=$subject
  elif [[ "$subject" =~ ^Merge\  ]]; then
    continue
  elif [[ $INCLUDE_COMMITS -eq 1 ]]; then
    line=$subject
  fi
  [[ -n "$line" ]] && ENTRIES+="- $line"$'\n'
done

SECTION="## $VERSION — $DATE"$'\n'
if [[ -n "$ENTRIES" ]]; then
  SECTION+="$ENTRIES"
else
  SECTION+="- No merged pull requests since ${SINCE:-the first commit}."$'\n'
fi

if [[ $WRITE -eq 0 ]]; then
  printf '%s' "$SECTION"
  exit 0
fi

FILE="$ROOT/CHANGELOG.md"
if [[ ! -f "$FILE" ]]; then
  printf '# Changelog\n\nOne section per release, newest first. Written by Scripts/changelog.sh from the merged PR titles,\nthen edited by hand; the app'"'"'s What'"'"'s new window shows the section of the running version.\n' > "$FILE"
fi
ESCAPED=$(printf '%s' "$VERSION" | sed 's/[.]/\\./g')
if grep -Eq "^## \[?v?${ESCAPED}\]?( |$)" "$FILE"; then
  echo "CHANGELOG.md already has a $VERSION section; edit it by hand" >&2
  exit 1
fi

# New section above the first "## " heading (or at the end when there is none yet).
WORK=$(mktemp -d)
printf '%s' "$SECTION" > "$WORK/section.md"
awk -v section="$WORK/section.md" '
  !done && /^## / { while ((getline line < section) > 0) print line; print ""; done = 1 }
  { print }
  END { if (!done) { print ""; while ((getline line < section) > 0) print line } }
' "$FILE" > "$WORK/CHANGELOG.md"
cat "$WORK/CHANGELOG.md" > "$FILE"
echo "CHANGELOG.md: added $VERSION ($(printf '%s' "$ENTRIES" | grep -c '^- ' || true) entries since ${SINCE:-the first commit})"
