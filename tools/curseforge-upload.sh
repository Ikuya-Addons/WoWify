#!/usr/bin/env bash
# Uploads a released addon archive to the project's CurseForge page.
#
#   tools/curseforge-upload.sh vX.Y.Z path/to/WoWify-X.Y.Z.zip path/to/notes.md
#
# Run inside this repository with the tag present. Needs curl, jq and unzip,
# and in the environment:
#   CF_API_TOKEN   a CurseForge API token; only ever sent as a header
#   CF_PROJECT_ID  the number on the project's page (not needed for a dry run)
#   CF_DRY_RUN     "true" checks everything and uploads nothing
#
# The archive is the one the GitHub release holds, unchanged. The game version
# is read from the "## Interface:" line of the addon at that tag.
#
# One run can never leave two files on the page: the upload is tried again (up
# to three times in all) only when the connection failed before any of it was
# sent. Exit codes:
#   0  uploaded, or a dry run that found nothing wrong
#   1  nothing was uploaded; safe to run again once the cause is fixed
#   2  the upload was sent and its outcome is unknown; look at the project's
#      page before running again
set -euo pipefail

site="https://wow.curseforge.com"
# The id CurseForge gives the WoW: Forever line of game versions.
forever_type=88568

fail() { echo "curseforge-upload: $1" >&2; exit 1; }

tag="${1:-}"
archive="${2:-}"
notes="${3:-}"
dry="${CF_DRY_RUN:-false}"

[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'$tag' is not a vX.Y.Z tag"
[ -f "$archive" ] || fail "the archive is missing"
[ -f "$notes" ] || fail "the notes file is missing"
[ -n "${CF_API_TOKEN:-}" ] || fail "CF_API_TOKEN must be set"
if [ "$dry" != "true" ]; then
  [[ ${CF_PROJECT_ID:-} =~ ^[0-9]+$ ]] || fail "CF_PROJECT_ID must be set to the project's number"
fi

# The archive must be this version's, whole, and laid out as the game expects.
[ "$(basename "$archive")" = "WoWify-${tag#v}.zip" ] || fail "the archive is not WoWify-${tag#v}.zip"
unzip -tqq "$archive" >/dev/null 2>&1 || fail "the archive is damaged"
listing="$(unzip -Z1 "$archive")"
for need in WoWify/WoWify.toc WoWify_FullPlayer/WoWify_FullPlayer.toc; do
  grep -Fxq "$need" <<<"$listing" || fail "$need is missing from the archive"
done
if grep -Evq '^(WoWify|WoWify_FullPlayer)/' <<<"$listing"; then
  fail "the archive holds files outside the two addon folders"
fi
if grep -Eiq '\.(exe|dll|bat|cmd|ps1|sh|msi|scr|com)$' <<<"$listing"; then
  fail "the archive holds a program or a script"
fi
if ! unzip -p "$archive" WoWify/WoWify.toc | grep -Eq "^## Version: ${tag#v}[[:space:]]*\$"; then
  fail "the addon in the archive is not version ${tag#v}"
fi

# 16001 is game version 1.60.1.
interface="$(git show "$tag:addon/WoWify/WoWify.toc" | sed -n 's/^## Interface:[[:space:]]*\([0-9]*\).*/\1/p' | head -n 1)"
[[ $interface =~ ^[0-9]{5,6}$ ]] || fail "no usable '## Interface:' line in the addon at $tag"
want="$((10#$interface / 10000)).$((10#$interface / 100 % 100)).$((10#$interface % 100))"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Reading the list changes nothing, so this one may be retried.
curl -sS --retry 3 --retry-delay 10 -o "$work/versions.json" \
  -H "x-api-token: $CF_API_TOKEN" "$site/api/game/wow/versions" ||
  fail "CurseForge could not be reached"
jq -e 'type == "array"' "$work/versions.json" >/dev/null 2>&1 ||
  fail "CurseForge did not return its list of game versions (is the token valid?)"

# Only the exact game version will do: a file listed under the wrong one is a
# wrong upload.
picked="$(jq -c --arg v "$want" --argjson t "$forever_type" \
  'map(select(.gameVersionTypeID == $t and .name == $v)) | first // empty' "$work/versions.json")"
if [ -z "$picked" ]; then
  echo "curseforge-upload: CurseForge lists no WoW: Forever game version named $want. It lists:" >&2
  jq -r --argjson t "$forever_type" 'map(select(.gameVersionTypeID == $t) | .name) | join(", ")' \
    "$work/versions.json" >&2
  exit 1
fi
version_id="$(jq -r '.id' <<<"$picked")"
[[ $version_id =~ ^[0-9]+$ ]] || fail "CurseForge's game version has no usable id"

jq -n --arg name "WoWify $tag" --argjson id "$version_id" --rawfile log "$notes" \
  '{displayName: $name, gameVersions: [$id], releaseType: "release", changelog: $log, changelogType: "markdown"}' \
  > "$work/metadata.json"

echo "File:          $(basename "$archive") ($(wc -c < "$archive" | tr -d ' ') bytes, $(wc -l <<<"$listing" | tr -d ' ') entries)"
echo "Shown as:      WoWify $tag, release"
echo "Game version:  $want (CurseForge id $version_id)"
echo "Changelog:"
sed 's/^/    /' "$notes"

if [ "$dry" = "true" ]; then
  echo "Dry run: nothing was uploaded."
  exit 0
fi

# Tried again only when the connection failed before a single byte of the
# upload left this machine, so CurseForge cannot have the file. Once anything
# was sent, a lost answer is not retried: that could put the same file up twice.
attempt=1
while :; do
  rc=0
  report="$(curl -sS --connect-timeout 30 -w '%{http_code} %{size_upload}' -o "$work/result.json" \
    -H "x-api-token: $CF_API_TOKEN" \
    -F "metadata=<$work/metadata.json" -F "file=@$archive" \
    "$site/api/projects/$CF_PROJECT_ID/upload-file")" || rc=$?
  code="${report%% *}"
  sent="${report##* }"
  [ "$rc" -eq 0 ] && break
  if [ "$code" = "000" ] && [ "$sent" = "0" ] && [ "$attempt" -lt 3 ]; then
    echo "curseforge-upload: could not connect and nothing was sent; trying again in 15 seconds" >&2
    attempt=$((attempt + 1))
    sleep "${CF_RETRY_WAIT:-15}"
    continue
  fi
  if [ "$code" = "000" ] && [ "$sent" = "0" ]; then
    fail "could not connect to CurseForge after $attempt tries; nothing was sent"
  fi
  echo "curseforge-upload: the upload was sent but no answer came back" >&2
  exit 2
done
case "$code" in
  200)
    echo "Uploaded: file $(jq -r '.id // "?"' "$work/result.json" 2>/dev/null || echo '?')."
    ;;
  4??)
    echo "curseforge-upload: CurseForge refused the upload ($code)" >&2
    head -c 2000 "$work/result.json" >&2 || true
    echo >&2
    exit 1
    ;;
  *)
    echo "curseforge-upload: CurseForge answered $code; the upload may or may not have gone through" >&2
    exit 2
    ;;
esac
