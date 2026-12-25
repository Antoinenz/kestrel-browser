#!/bin/sh
# Rebuilds the table of bangs from Kagi's list. For a newer list, change the commit and run this again.
set -eu
cd "$(dirname "$0")/.."

commit=58f96cf1cd26b8b492b5d41e417adc5bbeacdb58

list=$(mktemp)
trap 'rm -f "$list"' EXIT
curl --fail --silent --show-error --output "$list" \
  "https://raw.githubusercontent.com/kagisearch/bangs/$commit/data/bangs.json"
cargo run --quiet -p browser-core --example bang-table -- "$list" crates/browser-core/src/bangs.tsv
cargo test --quiet -p browser-core
