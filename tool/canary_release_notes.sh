#!/usr/bin/env bash
# The caller has already classified the release tag as a canary.
set -euo pipefail
tag="${1:?expected a tag}"
sha="${2:?expected the prepared commit}"
if [[ "$(git rev-parse --verify HEAD)" != "$sha" ||
      "$(git rev-parse --verify "refs/tags/$tag^{commit}")" != "$sha" ]]; then
  echo "The checkout or tag differs from the prepared commit for $tag." >&2
  exit 1
fi

source_file="$sha:CANARY_RELEASE_NOTES.md"
if ! git show "$source_file" | awk -v heading="## Conest ${tag#v}" '
  NR == 1 { matched = ($0 == heading) }
  /^- [^[:space:]]/ { change = 1 }
  END { exit !(matched && change) }
'; then
  echo "CANARY_RELEASE_NOTES.md needs the heading for $tag and a change." >&2
  exit 1
fi
git show "$source_file"
