#!/bin/sh
# Prepares a release: scripts/bump.sh patch|minor|major
# Writes the new number to VERSION and lists the commits since the last release in CHANGELOG.md. Tidy that list,
# commit, merge to main: the release follows by itself.
set -e
cd "$(dirname "$0")/.."
OLD=$(cat VERSION)
NEW=$(awk -F. -v p="$1" 'p == "major" {print $1+1 ".0.0"} p == "minor" {print $1 "." $2+1 ".0"} p == "patch" {print $1 "." $2 "." $3+1}' VERSION)
[ -n "$NEW" ] || {
  echo "usage: scripts/bump.sh patch|minor|major"; exit 1
}
git fetch -q --tags origin
LIST=$(git log --no-merges --format='- %s' "v$OLD..HEAD") NEW=$NEW awk '!d && /^## / {print "## " ENVIRON["NEW"] "\n\n" ENVIRON["LIST"] "\n"; d = 1} {print}' CHANGELOG.md >CHANGELOG.new
mv CHANGELOG.new CHANGELOG.md
echo "$NEW" >VERSION
echo "$OLD -> $NEW: tidy CHANGELOG.md, commit, merge to main"
