#!/usr/bin/env bash
# release-plan-test.sh: release-binaries.yml's `plan` step gives each target its runner and job
# container image (each pinned by digest), says whether a Linux target is built and what its glibc
# floor is, signs only apple-darwin targets,
# and refuses a target it has no runner for, naming it and the supported ones (ledger #5130).
# The step's script is read out of release-binaries.yml itself (Ruby's YAML parser, as
# checkout-credentials.rb does), so this tests the text every caller runs, not a copy of it.
#
# Run: bash .github/scripts/release-plan-test.sh   (exit 0 = the step behaves; needs jq and ruby)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../workflows/release-binaries.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ruby -ryaml -e '
  doc = YAML.safe_load(File.read(ARGV[0]), aliases: false)
  step = doc["jobs"]["plan"]["steps"].find { |s| s["id"] == "plan" }
  abort "release-binaries.yml: no step with id `plan` in the plan job" unless step
  print step["run"]
' "$workflow" > "$tmp/step.sh"

fail() { echo "FAIL: $*"; echo "--- output"; cat "$tmp/out"; echo "--- GITHUB_OUTPUT"; cat "$tmp/gh-out"; exit 1; }

# run_plan TARGETS [SIGN]: the step with every signing secret reported as set, as a caller that
# passes all six would see it, and `linux-packages` from $PKGS (empty by default). Its exit status
# is the step's.
run_plan() {
  : > "$tmp/gh-out"
  local has=false
  [ "${2:-false}" = true ] && has=true
  env TARGETS="$1" TAG=selftest BINS=release-fixture SIGN="${2:-false}" ENTITLEMENTS= \
    LINUX_PACKAGES="${PKGS:-}" \
    GITHUB_OUTPUT="$tmp/gh-out" \
    HAS_MACOS_CERT_P12_BASE64=$has HAS_MACOS_CERT_PASSWORD=$has HAS_MACOS_SIGN_IDENTITY=$has \
    HAS_NOTARY_KEY_ID=$has HAS_NOTARY_ISSUER_ID=$has HAS_NOTARY_KEY_P8_BASE64=$has \
    bash -eo pipefail "$tmp/step.sh" > "$tmp/out" 2>&1
}
output() { sed -n "s/^$1=//p" "$tmp/gh-out"; }
expect() { [ "$(output "$1")" = "$2" ] || fail "$3: $1 is '$(output "$1")', expected '$2'"; }

# A darwin-only caller (every caller before ledger #5130): macos-latest, no Linux.
run_plan "aarch64-apple-darwin" || fail "the default target was refused"
expect targets '["aarch64-apple-darwin"]' "default"
expect runners '{"aarch64-apple-darwin":"macos-latest"}' "default"
expect containers '{"aarch64-apple-darwin":""}' "default"
expect linux false "default"
expect signed '[]' "default"
if grep -q '^Linux binaries' "$tmp/out"; then fail "default: a darwin-only plan printed a Linux floor line"; fi
if grep -q '^containers' "$tmp/out"; then fail "default: a darwin-only plan printed a containers line"; fi

# The three targets ikigai-cli will pass, signed: each Linux target on its own 24.04 runner, in
# the manylinux_2_28 image for its architecture, the floor 2.28, and only the darwin target signed.
run_plan "aarch64-apple-darwin x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu" true \
  || fail "the three supported targets were refused"
expect runners '{"aarch64-apple-darwin":"macos-latest","x86_64-unknown-linux-gnu":"ubuntu-24.04","aarch64-unknown-linux-gnu":"ubuntu-24.04-arm"}' "three"
containers="$(output containers)"
[ "$(jq -r '."aarch64-apple-darwin"' <<<"$containers")" = "" ] || fail "three: the darwin target has a container: $containers"
for pair in x86_64-unknown-linux-gnu=x86_64 aarch64-unknown-linux-gnu=aarch64; do
  target="${pair%%=*}"; arch="${pair#*=}"
  image="$(jq -r --arg t "$target" '.[$t]' <<<"$containers")"
  [[ "$image" =~ ^quay\.io/pypa/manylinux_2_28_${arch}@sha256:[0-9a-f]{64}$ ]] \
    || fail "three: $target's container is '$image', not quay.io/pypa/manylinux_2_28_$arch pinned by digest"
done
expect linux true "three"
expect glibc-floor 2.28 "three"
expect floor-os "the manylinux_2_28 image, AlmaLinux 8" "three"
expect floor-image almalinux:8 "three"
expect signed '["aarch64-apple-darwin"]' "three"
grep -qF 'Linux binaries: glibc 2.28 or newer (built in the manylinux_2_28 image, AlmaLinux 8, run in almalinux:8)' "$tmp/out" \
  || fail "three: no floor line"

# The step that runs each Linux binary in almalinux:8 pins that image by digest too.
floor_uses="$(ruby -ryaml -e '
  doc = YAML.safe_load(File.read(ARGV[0]), aliases: false)
  step = doc["jobs"]["build"]["steps"].find { |s| s["name"] == "runs in almalinux:8" }
  abort "release-binaries.yml: no step named `runs in almalinux:8` in the build job" unless step
  print step["uses"]
' "$workflow")"
[[ "$floor_uses" =~ ^docker://almalinux@sha256:[0-9a-f]{64}$ ]] \
  || fail "the almalinux:8 step uses '$floor_uses', not docker://almalinux pinned by digest"

# linux-packages (ledger #5145): with no Linux target it is ignored, in one notice, and never
# fails the plan; with a Linux target, or empty, the plan says nothing about it.
notice="::notice::linux-packages is set but no target is Linux, so nothing is installed and it is ignored."
PKGS="clang-devel" run_plan "aarch64-apple-darwin" || fail "linux-packages failed a darwin-only plan"
[ "$(grep -cxF "$notice" "$tmp/out")" = 1 ] || fail "darwin-only with linux-packages: not exactly one notice"
expect runners '{"aarch64-apple-darwin":"macos-latest"}' "darwin-only with linux-packages"
PKGS="clang-devel" run_plan "aarch64-apple-darwin x86_64-unknown-linux-gnu" || fail "linux-packages failed a Linux plan"
if grep -q 'linux-packages' "$tmp/out"; then fail "a Linux plan with linux-packages printed a notice"; fi
PKGS="  " run_plan "aarch64-apple-darwin" || fail "blank linux-packages failed a darwin-only plan"
if grep -q 'linux-packages' "$tmp/out"; then fail "darwin-only with blank linux-packages printed a notice"; fi

# x86_64-apple-darwin cross-builds on Apple silicon, as before.
run_plan "x86_64-apple-darwin" || fail "x86_64-apple-darwin was refused"
expect runners '{"x86_64-apple-darwin":"macos-latest"}' "x86_64-apple-darwin"

# A target with no runner fails the plan, before anything builds, naming it and the supported
# list. musl used to fall through to ubuntu-latest silently.
for bad in riscv64gc-unknown-linux-gnu x86_64-unknown-linux-musl; do
  if run_plan "aarch64-apple-darwin $bad"; then fail "$bad was accepted"; fi
  want="::error::release-binaries has no runner for these targets: $bad. Supported targets: aarch64-apple-darwin, x86_64-apple-darwin, x86_64-unknown-linux-gnu, aarch64-unknown-linux-gnu. Pass only those in targets."
  grep -qxF "$want" "$tmp/out" || fail "$bad: the error is not the expected sentence"
  [ -z "$(output runners)" ] || fail "$bad: runners was written for a refused plan"
done

echo "release-binaries plan: runners, containers, floor, signing and the unknown-target refusal all behave"
