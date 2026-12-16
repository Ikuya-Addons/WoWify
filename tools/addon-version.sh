#!/usr/bin/env bash
# Prints the addon version at a release tag: the version of the newest tag
# (at or before the given one) at which anything under addon/ changed.
#
#   tools/addon-version.sh [vX.Y.Z]     default: the version tag at HEAD
#
# Output, two lines:
#   version=A.B.C
#   changed=true|false     true when the given tag itself changed addon/
#
# Needs the full history and the tags (fetch-depth: 0).
set -euo pipefail

tag_re='^v[0-9]+\.[0-9]+\.[0-9]+$'

tag="${1:-}"
if [ -z "$tag" ]; then
  tag="$(git tag --points-at HEAD | grep -E "$tag_re" | sort -V | tail -n 1 || true)"
  if [ -z "$tag" ]; then
    echo "addon-version: no version tag at HEAD" >&2
    exit 1
  fi
fi
if ! printf '%s\n' "$tag" | grep -Eq "$tag_re"; then
  echo "addon-version: '$tag' is not a vX.Y.Z tag" >&2
  exit 1
fi
if ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  echo "addon-version: tag '$tag' does not exist" >&2
  exit 1
fi

# Version tags reachable from the given one, newest first, starting at it.
mapfile -t tags < <(git tag --merged "$tag" --list 'v[0-9]*' --sort=-v:refname | grep -E "$tag_re" |
  awk -v t="$tag" '$0 == t { on = 1 } on')

result="${tags[0]}"
for ((i = 0; i + 1 < ${#tags[@]}; i++)); do
  result="${tags[i]}"
  if ! git diff --quiet "${tags[i+1]}" "${tags[i]}" -- addon/; then
    break
  fi
  result="${tags[i+1]}"
done

echo "version=${result#v}"
if [ "$result" = "$tag" ]; then
  echo "changed=true"
else
  echo "changed=false"
fi
