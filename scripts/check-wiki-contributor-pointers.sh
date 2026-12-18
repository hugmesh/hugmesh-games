#!/usr/bin/env bash
# Fails when a wiki page links or names the repository's root contributor-notes
# file for coding assistants (the uppercase CLAUDE.md at the repo root, or the
# .claude/ directory). Those notes are for driving an assistant, not for wiki
# readers; anything a wiki reader needs belongs in the wiki itself.
#
#   bash scripts/check-wiki-contributor-pointers.sh [WIKI_DIR]
#
# WIKI_DIR defaults to docs/wiki. Exit 0 when clean, 1 on a hit (each hit is
# printed as path:line), 2 when WIKI_DIR is missing or holds no Markdown.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
wiki="${1:-$root/docs/wiki}"

if [[ ! -d "$wiki" ]]; then
  echo "check-wiki-contributor-pointers: no such directory: $wiki" >&2
  exit 2
fi
if ! find "$wiki" -type f -name '*.md' -print -quit | grep -q .; then
  echo "check-wiki-contributor-pointers: no Markdown files under $wiki" >&2
  exit 2
fi

# -a: a stray NUL byte must not turn a page into "binary file matches".
pattern='claude\.md|\.claude/'
if hits="$(grep -rnaiE --include='*.md' "$pattern" "$wiki")"; then
  echo "check-wiki-contributor-pointers: the wiki points at the assistant contributor notes;" >&2
  echo "move what the reader needs into the wiki and drop the pointer:" >&2
  echo "$hits" >&2
  exit 1
fi
echo "check-wiki-contributor-pointers: $wiki is clean"
