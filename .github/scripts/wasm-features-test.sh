#!/usr/bin/env bash
# wasm-features-test.sh: rust.yml's `clippy (wasm32 lib)` step compiles the code behind every
# `wasm-features` name, or fails (ledger #4908). The step's script is read out of rust.yml
# itself, as conflict-markers-test.sh does, and runs here with the real cargo.
#
# The scratch workspace holds the shape that hid ikigai-core's `declare` from 2026-11-20: a
# package that dev-depends on itself. Its feature `broken` does not compile, so a run that
# passes with `broken` named did not lint it.
#
# Run: bash .github/scripts/wasm-features-test.sh   (exit 0 = the step behaves)
# Needs: ruby, cargo with clippy, and the wasm32-unknown-unknown target. No network.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../workflows/rust.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ruby -ryaml -e '
  doc = YAML.safe_load(File.read(ARGV[0]), aliases: false)
  step = doc["jobs"]["wasm-lib"]["steps"].find { |s| s["name"] == "clippy (wasm32 lib)" }
  abort "rust.yml: no `clippy (wasm32 lib)` step in the wasm-lib job" unless step
  print step["run"]
' "$workflow" > "$tmp/step.sh"

ws="$tmp/ws"
mkdir -p "$ws/selfdev/src" "$ws/plain/src"
printf '[workspace]\nresolver = "2"\nmembers = ["selfdev", "plain"]\n' > "$ws/Cargo.toml"
cat > "$ws/selfdev/Cargo.toml" <<'TOML'
[package]
name = "selfdev"
version = "0.0.0"
edition = "2021"
[features]
good = []
broken = []
testkit = []
[dev-dependencies]
selfdev = { path = ".", features = ["testkit"] }
TOML
cat > "$ws/plain/Cargo.toml" <<'TOML'
[package]
name = "plain"
version = "0.0.0"
edition = "2021"
[features]
good = []
TOML
printf '#[cfg(feature = "broken")]\ncompile_error!("broken was compiled");\n' > "$ws/selfdev/src/lib.rs"
: > "$ws/plain/src/lib.rs"

fail() { cat "$tmp/out"; echo "FAIL: $*"; exit 1; }
# step PACKAGES FEATURES: the step as the job runs it (`shell: bash` is `-eo pipefail`).
step() {
  (cd "$ws" && CARGO_TERM_COLOR=always WASM_PACKAGES="$1" WASM_FEATURES="$2" \
    bash --noprofile --norc -eo pipefail "$tmp/step.sh") > "$tmp/out" 2>&1
}
passes() { step "$1" "$2" || fail "the step refused packages='$1' features='$2'"; echo "ok: packages='$1' features='$2' passes"; }
refuses() {
  if step "$1" "$2"; then fail "the step passed packages='$1' features='$2'"; fi
  grep -qF -- "$3" "$tmp/out" || fail "packages='$1' features='$2' failed without saying: $3"
  echo "ok: packages='$1' features='$2' fails: $3"
}

passes "" ""
passes "selfdev" ""
passes "selfdev" "good"
passes "selfdev plain" "good"
passes "" "good"
# The defect: this passed while the step wrote `--features selfdev/broken`.
refuses "selfdev" "broken" "broken was compiled"
refuses "selfdev" "good broken" "broken was compiled"
refuses "selfdev" "good,broken" "broken was compiled"
refuses "" "broken" "broken was compiled"
# A feature cargo would leave off in one named package is refused by name, not skipped.
refuses "selfdev plain" "testkit" '::error::wasm-features: `testkit` is not on in plain (on: none)'
refuses "selfdev" "selfdev/good" '::error::wasm-features: `selfdev/good` is not on in selfdev'
refuses "selfdev" "absent" "absent"
