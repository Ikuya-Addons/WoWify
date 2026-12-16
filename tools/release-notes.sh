#!/usr/bin/env bash
# Writes the release notes for a version tag to stdout: the addon version, then
# the commit subjects since the previous version tag, split into an Addon
# section (commits touching addon/) and a Companion section (commits touching
# companion/ or spicetify/). A commit touching both is listed in both.
#
#   tools/release-notes.sh vX.Y.Z
#
# Needs the full history and the tags. Subjects are only ever printed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tag_re='^v[0-9]+\.[0-9]+\.[0-9]+$'
tag="${1:-}"
if ! printf '%s\n' "$tag" | grep -Eq "$tag_re"; then
  echo "release-notes: '$tag' is not a vX.Y.Z tag" >&2
  exit 1
fi

info="$(bash "$here/addon-version.sh" "$tag")"
addon_version="$(printf '%s\n' "$info" | sed -n 's/^version=//p')"
changed="$(printf '%s\n' "$info" | sed -n 's/^changed=//p')"

prev="$(git tag --merged "$tag" --list 'v[0-9]*' --sort=-v:refname | grep -E "$tag_re" |
  awk -v t="$tag" 'on { print; exit } $0 == t { on = 1 }')"
range="$tag"
[ -n "$prev" ] && range="$prev..$tag"

addon_lines=""
comp_lines=""
nl=$'\n'
while IFS= read -r hash; do
  [ -n "$hash" ] || continue
  subject="$(git log -1 --format=%s "$hash")"
  files="$(git diff-tree --no-commit-id --name-only -r --root "$hash")"
  if printf '%s\n' "$files" | grep -q '^addon/'; then
    addon_lines+="- ${subject}${nl}"
  fi
  if printf '%s\n' "$files" | grep -Eq '^(companion|spicetify)/'; then
    comp_lines+="- ${subject}${nl}"
  fi
done < <(git log --no-merges --format=%H "$range")

if [ "$changed" = "true" ]; then
  echo "Addon version: ${addon_version}"
else
  echo "Addon version: ${addon_version} (the addon is unchanged since that version)"
fi
if [ -n "$addon_lines" ]; then
  printf '\n## Addon\n\n%s' "$addon_lines"
fi
if [ -n "$comp_lines" ]; then
  printf '\n## Companion\n\n%s' "$comp_lines"
fi
