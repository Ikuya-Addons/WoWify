#!/usr/bin/env bash
# Tests addon-version.sh and release-notes.sh against a throwaway repository.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
git init -q .
git config user.email test@example.invalid
git config user.name test
git config commit.gpgsign false
git config core.autocrlf false

fails=0
expect() { # name want got
  if [ "$2" != "$3" ]; then
    echo "FAIL $1: want [$2] got [$3]" >&2
    fails=$((fails + 1))
  else
    echo "ok   $1"
  fi
}
commit() { # message file
  mkdir -p "$(dirname "$2")"
  echo "$RANDOM" >>"$2"
  git add "$2"
  git commit -q -m "$1"
}
av() { bash "$here/addon-version.sh" "$@" | tr '\n' ' '; }

commit "Add the addon" addon/WoWify/a.lua
commit "Add the companion" companion/main.go
git tag v0.1.0
commit "Companion fix" companion/main.go
git tag v0.2.0
git tag notes-draft
commit "Addon fix" addon/WoWify/a.lua
commit "Both halves" addon/WoWify/b.lua
echo x >>companion/main.go
git add companion/main.go
git commit -q -m "Both halves, companion part" -- companion/main.go
commit "Docs only" README.md
git tag v0.3.0
commit "Spicetify change" spicetify/wowify.js
git tag v0.10.0

expect "oldest tag is its own addon version" "version=0.1.0 changed=true " "$(av v0.1.0)"
expect "companion-only tag keeps the older addon version" "version=0.1.0 changed=false " "$(av v0.2.0)"
expect "addon change makes a new addon version" "version=0.3.0 changed=true " "$(av v0.3.0)"
expect "companion-only after addon change" "version=0.3.0 changed=false " "$(av v0.10.0)"
expect "default is the tag at HEAD" "version=0.3.0 changed=false " "$(av)"

if bash "$here/addon-version.sh" notes-draft >/dev/null 2>&1; then
  expect "non-version tag is refused" "fail" "ok"
else
  expect "non-version tag is refused" "fail" "fail"
fi
if bash "$here/addon-version.sh" v9.9.9 >/dev/null 2>&1; then
  expect "missing tag is refused" "fail" "ok"
else
  expect "missing tag is refused" "fail" "fail"
fi

# Release notes.
notes="$(bash "$here/release-notes.sh" v0.3.0)"
# Docs-only touches neither half, so it must not appear.
want="Addon version: 0.3.0

## Addon

- Both halves
- Addon fix

## Companion

- Both halves, companion part"
expect "notes for an addon release" "$want" "$notes"

notes="$(bash "$here/release-notes.sh" v0.10.0)"
want="Addon version: 0.3.0 (the addon is unchanged since that version)

## Companion

- Spicetify change"
expect "notes for a companion-only release" "$want" "$notes"

notes="$(bash "$here/release-notes.sh" v0.1.0)"
want="Addon version: 0.1.0

## Addon

- Add the addon

## Companion

- Add the companion"
expect "notes for the first tag list every commit" "$want" "$notes"

if bash "$here/release-notes.sh" notes-draft >/dev/null 2>&1; then
  expect "notes refuse a non-version tag" "fail" "ok"
else
  expect "notes refuse a non-version tag" "fail" "fail"
fi

[ "$fails" -eq 0 ] || { echo "$fails failure(s)" >&2; exit 1; }
echo "all passed"
