#!/usr/bin/env bash
# conflict-markers-test.sh: rust.yml's `conflict markers` step passes a clean repository and
# refuses one with a conflict block, naming each file and line. The step's script is read out
# of rust.yml itself (Ruby's YAML parser, as checkout-credentials.rb does), so this tests the
# text every caller runs, not a copy of it.
#
# Run: bash .github/scripts/conflict-markers-test.sh   (exit 0 = the step behaves)
#
# No marker is written literally at the start of a line here: this file is tracked, and the
# step would find it. Each marker is built from its character.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../workflows/rust.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ruby -ryaml -e '
  doc = YAML.safe_load(File.read(ARGV[0]), aliases: false)
  step = doc["jobs"]["check"]["steps"].find { |s| s["name"] == "conflict markers" }
  abort "rust.yml: no `conflict markers` step in the check job" unless step
  print step["run"]
' "$workflow" > "$tmp/step.sh"

seven() { printf "$1%.0s" 1 2 3 4 5 6 7; }
OPEN="$(seven '<')"; SEP="$(seven '=')"; CLOSE="$(seven '>')"; BASE="$(seven '|')"

fail() { echo "FAIL: $*"; exit 1; }
run_step() { (cd "$1" && bash -eo pipefail "$tmp/step.sh") > "$tmp/out" 2>&1; }

repo="$tmp/repo"
git init -q "$repo"
g() { git -C "$repo" -c user.name=selftest -c user.email=selftest@example.invalid "$@"; }

# A clean repository, with the look-alikes that must NOT fire: a Markdown heading rule, an
# indented marker, a marker in the middle of a line.
printf 'Title\n%s\n\n    %s HEAD\ntext %s x\n' "$SEP" "$OPEN" "$CLOSE" > "$repo/README.md"
g add README.md && g commit -q -m clean
run_step "$repo" || { cat "$tmp/out"; fail "the step refused a clean repository"; }
grep -q '^no conflict markers in tracked files$' "$tmp/out" || { cat "$tmp/out"; fail "no clean line"; }
echo "ok: clean repository passes"

# A diff3-style block in a tracked file whose name has a space, a bare open marker in TOML, an
# untracked file with markers (never counts), and a binary file with markers (skipped by -I).
printf '# Changelog\n\n%s HEAD\n- ours\n%s base\n- base\n%s\n- theirs\n%s e2ef9de (tmp-squash)\nafter\n%s\n' \
  "$OPEN" "$BASE" "$SEP" "$CLOSE" "$SEP" > "$repo/CHANGE LOG.md"
printf 'a = 1\n%s\n' "$OPEN" > "$repo/Cargo.toml"
printf '%s HEAD\n%s\n' "$OPEN" "$CLOSE" > "$repo/untracked.txt"
printf '\0%s HEAD\n' "$OPEN" > "$repo/blob.bin"
g add "CHANGE LOG.md" Cargo.toml blob.bin && g commit -q -m markers
if run_step "$repo"; then cat "$tmp/out"; fail "the step passed a repository with conflict markers"; fi
cat "$tmp/out"
expect=(
  "CHANGE LOG.md:3: $OPEN HEAD"
  "CHANGE LOG.md:5: $BASE base"
  "CHANGE LOG.md:7: $SEP"
  "CHANGE LOG.md:9: $CLOSE e2ef9de (tmp-squash)"
  "Cargo.toml:2: $OPEN"
  "::error file=CHANGE LOG.md,line=3::CHANGE LOG.md line 3 is a merge conflict marker ($OPEN HEAD). Resolve the merge in that file and commit the result."
  "::error::Conflict markers in 2 tracked file(s), 5 line(s), listed above. Resolve each merge and commit the result."
)
for e in "${expect[@]}"; do grep -qxF -- "$e" "$tmp/out" || fail "missing line: $e"; done
# The separator after the block closed (line 11) is a heading rule, not a marker.
grep -q '^CHANGE LOG.md:11:' "$tmp/out" && fail "reported the separator outside the block"
grep -q 'untracked.txt' "$tmp/out" && fail "reported an untracked file"
grep -q 'blob.bin' "$tmp/out" && fail "reported a binary file"
echo "ok: markers refused, each file and line named; untracked, binary and out-of-block lines not"
