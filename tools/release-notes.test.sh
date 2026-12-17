#!/usr/bin/env bash
# Checks tools/release-notes.sh against a throwaway repository.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
git init -q
git config user.email test@example.invalid
git config user.name test
mkdir -p addon/WoWify

commit() { echo "$1" >> "$2"; git add "$2"; git commit -q -m "$1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

commit "Add the addon" addon/WoWify/a.lua
git tag v0.1.0
out="$(bash "$here/release-notes.sh" v0.1.0)"
[ "$out" = "The first release from this repository." ] || fail "first release: $out"

commit "Fix the player" addon/WoWify/a.lua
commit "Docs only" README.md
git tag v0.1.1
out="$(bash "$here/release-notes.sh" v0.1.1)"
printf '%s\n' "$out" | grep -qx -- '- Fix the player' || fail "missing subject: $out"
printf '%s\n' "$out" | grep -q 'Docs only' && fail "a commit outside addon/ is listed: $out"
printf '%s\n' "$out" | grep -q 'Add the addon' && fail "older subject listed: $out"

commit "More docs" README.md
git tag v0.1.2
out="$(bash "$here/release-notes.sh" v0.1.2)"
[ "$out" = "The addons are unchanged since v0.1.1." ] || fail "no addon change: $out"

if bash "$here/release-notes.sh" 0.1.2 2>/dev/null; then fail "a tag without v was accepted"; fi
if bash "$here/release-notes.sh" v9.9.9 2>/dev/null; then fail "a missing tag was accepted"; fi

echo "release-notes: ok"
