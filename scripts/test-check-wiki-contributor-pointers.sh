#!/usr/bin/env bash
# Tests for scripts/check-wiki-contributor-pointers.sh. Needs bash, grep, find,
# mktemp; no network. Run by CI before the guard itself; locally:
#   bash scripts/test-check-wiki-contributor-pointers.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
guard="$here/check-wiki-contributor-pointers.sh"

work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/wiki-pointer-guard-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   $*"; }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }

run_guard() {
  set +e
  out="$(bash "$guard" "$@" 2>&1)"
  rc=$?
  set -e
}

expect_rc() { # expect_rc WANT LABEL DIR
  local want="$1" label="$2" dir="$3"
  run_guard "$dir"
  if [[ "$rc" == "$want" ]]; then ok "$label (rc $rc)"; else bad "$label: want rc $want, got $rc: $out"; fi
}

# 1. the real wiki is clean
expect_rc 0 "the real docs/wiki has no pointer" "$root/docs/wiki"

# 2. each way the pointer can come back is caught, one at a time
shape() { # shape LABEL LINE
  local d="$work/shape-$pass-$fail"
  mkdir -p "$d/guides"
  printf '# Page\n\nIntro.\n' > "$d/README.md"
  printf '# Guide\n\n%s\n' "$2" > "$d/guides/page.md"
  expect_rc 1 "catches: $1" "$d"
  if [[ "$rc" == 1 && "$out" != *"guides/page.md:3:"* ]]; then bad "$1: hit not reported as path:line: $out"; fi
}
shape "a relative link"           'See [the notes](../../../CLAUDE.md) for the catalog.'
shape "a code-span name"          'see the bridge-build note in `CLAUDE.md`.'
shape "a table row"               '| [`CLAUDE.md`](../../CLAUDE.md) | Contributor onboarding. | — |'
shape "a lower-case spelling"     'see claude.md'
shape "the .claude directory"     'Rules live in [.claude/](../../.claude/CLAUDE.md).'

# 3. words that are not the pointer pass
d="$work/neutral"; mkdir -p "$d"
printf '# Page\n\nThe contributor guide is in CONTRIBUTING.md.\n' > "$d/README.md"
expect_rc 0 "an unrelated file name passes" "$d"

# 4. a NUL byte in a page does not blind the guard
d="$work/nul"; mkdir -p "$d"
printf '# Page\n\x00\nSee CLAUDE.md.\n' > "$d/README.md"
expect_rc 1 "a NUL byte does not hide a hit" "$d"

# 5. a missing or empty wiki is an error, not a pass
expect_rc 2 "a missing directory is an error" "$work/does-not-exist"
mkdir -p "$work/empty"
expect_rc 2 "a directory with no Markdown is an error" "$work/empty"

# 6. a copy of the real wiki with one pointer restored is red
cp -r "$root/docs/wiki" "$work/mutant"
printf '\nSee [CLAUDE.md](../../../CLAUDE.md) for the full failure-mode catalog.\n' >> "$work/mutant/guides/godot-developer.md"
expect_rc 1 "the real wiki with the old Godot pointer restored is red" "$work/mutant"

echo "passed $pass, failed $fail"
[[ "$fail" == 0 ]]
