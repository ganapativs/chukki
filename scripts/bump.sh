#!/bin/sh
# Prepares a release: scripts/bump.sh patch|minor|major
# Writes the new number to VERSION and lists the commits since the last release in CHANGELOG.md. Tidy that list,
# commit, merge to main: the release follows by itself.
set -e
cd "$(dirname "$0")/.."
OLD=$(tr -d '[:space:]' < VERSION)
case $OLD in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "invalid VERSION: '$OLD' (expected X.Y.Z)"; exit 1 ;;
esac
NEW=$(printf '%s\n' "$OLD" | awk -F. -v p="$1" 'NF == 3 && p == "major" {print $1+1 ".0.0"} NF == 3 && p == "minor" {print $1 "." $2+1 ".0"} NF == 3 && p == "patch" {print $1 "." $2 "." $3+1}')
[ -n "$NEW" ] || {
  echo "usage: scripts/bump.sh patch|minor|major"; exit 1
}
git fetch -q --tags origin
git rev-parse -q --verify "refs/tags/v$OLD" >/dev/null || {
  echo "missing tag v$OLD"; exit 1
}
TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
LIST=$(git log --no-merges --format='- %s' "v$OLD..HEAD") NEW="$NEW" awk '!d && /^## / {print "## " ENVIRON["NEW"] "\n\n" ENVIRON["LIST"] "\n"; d = 1} {print}' CHANGELOG.md >"$TMP"
mv "$TMP" CHANGELOG.md
echo "$NEW" >VERSION
echo "$OLD -> $NEW: tidy CHANGELOG.md, commit, merge to main"
