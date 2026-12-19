#!/usr/bin/env bash
# release-floor-test.sh: release-binaries.yml's `needs no glibc newer than the floor` step passes a
# binary whose glibc symbol versions are all at or below the floor and fails one that needs a newer
# one, naming each and the newest (ledger #5130). The selftest fixture needs exactly GLIBC_2.28, so
# the real build never takes the failing branch; this does, with a stub `objdump` first on PATH
# that prints canned `objdump -T` and `objdump -p` output. The step's script is read out of
# release-binaries.yml itself, as release-plan-test.sh reads the plan step.
#
# Run: bash .github/scripts/release-floor-test.sh   (exit 0 = the step behaves; needs ruby)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../workflows/release-binaries.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ruby -ryaml -e '
  doc = YAML.safe_load(File.read(ARGV[0]), aliases: false)
  step = doc["jobs"]["build"]["steps"].find { |s| s["name"] == "needs no glibc newer than the floor" }
  abort "release-binaries.yml: no step named `needs no glibc newer than the floor` in the build job" unless step
  print step["run"]
' "$workflow" > "$tmp/step.sh"

# The stub: `objdump -T <bin>` prints $tmp/symbols, `objdump -p <bin>` prints $tmp/dynamic.
mkdir -p "$tmp/bin" "$tmp/release"
cat > "$tmp/bin/objdump" <<EOF
#!/usr/bin/env bash
case "\$1" in
  -T) cat "$tmp/symbols" ;;
  -p) cat "$tmp/dynamic" ;;
  *) echo "stub objdump: unexpected \$*" >&2; exit 2 ;;
esac
EOF
chmod +x "$tmp/bin/objdump"
printf '#!/bin/sh\n' > "$tmp/release/release-fixture"
chmod +x "$tmp/release/release-fixture"

fail() { echo "FAIL: $*"; echo "--- output"; cat "$tmp/out"; exit 1; }

# symbol LINE...: one `objdump -T` line per version, as objdump prints a dynamic symbol.
symbols() {
  {
    echo "release-fixture:     file format elf64-x86-64"
    echo
    echo "DYNAMIC SYMBOL TABLE:"
    for v in "$@"; do echo "0000000000000000      DF *UND*  0000000000000000 ($v) sym_$v"; done
  } > "$tmp/symbols"
}
# needs LIB...: the `NEEDED` lines of `objdump -p`.
needs() { { echo "Dynamic Section:"; for l in "$@"; do echo "  NEEDED               $l"; done; } > "$tmp/dynamic"; }

# run_step: the step as the build job runs it, for one binary, floor 2.28. Its status is the step's.
run_step() {
  rm -rf "$tmp/ws"; mkdir -p "$tmp/ws"
  env PATH="$tmp/bin:$PATH" BINS=release-fixture GLIBC_FLOOR=2.28 \
    RELEASE_DIR="$tmp/release" GITHUB_WORKSPACE="$tmp/ws" \
    bash -eo pipefail "$tmp/step.sh" > "$tmp/out" 2>&1
}

# (a) Versions up to the floor pass; GLIBC_PRIVATE is not a version. With libstdc++ NEEDED, the
# newest GLIBCXX_ version is logged, and the binary is staged for the almalinux:8 run.
symbols GLIBC_2.2.5 GLIBC_2.17 GLIBC_2.28 GLIBC_PRIVATE GLIBCXX_3.4.21 GLIBCXX_3.4.9
needs libc.so.6 libstdc++.so.6
run_step || fail "(a) versions up to GLIBC_2.28 were refused"
grep -qxF "release-fixture: the newest glibc symbol version it needs is GLIBC_2.28; the floor is GLIBC_2.28" "$tmp/out" \
  || fail "(a) the newest glibc line is not GLIBC_2.28"
grep -qxF "release-fixture links libstdc++; the newest GLIBCXX_ version it needs is GLIBCXX_3.4.21 (logged only)" "$tmp/out" \
  || fail "(a) the GLIBCXX_ line is missing or wrong"
[ -x "$tmp/ws/.release-binaries-floor/release-fixture" ] && [ -f "$tmp/ws/.release-binaries-floor/run.sh" ] \
  || fail "(a) the binary and run.sh were not staged for the almalinux:8 step"

# (b) GLIBC_2.29 and GLIBC_2.34 are above the floor: the step fails, naming both and 2.34 as newest.
symbols GLIBC_2.2.5 GLIBC_2.17 GLIBC_2.34 GLIBC_2.29 GLIBC_2.28
needs libc.so.6
if run_step; then fail "(b) GLIBC_2.29 and GLIBC_2.34 were accepted under a 2.28 floor"; fi
grep -qxF "::error::release-fixture needs GLIBC_2.29 GLIBC_2.34, newer than the floor GLIBC_2.28, so it would not run on glibc 2.28. The newest is GLIBC_2.34." "$tmp/out" \
  || fail "(b) the error is not the expected sentence"

# (c) GLIBC_2.2.5 alone passes: version order, not string order (2.2.5 < 2.28).
symbols GLIBC_2.2.5
needs libc.so.6
run_step || fail "(c) GLIBC_2.2.5 alone was refused"
grep -qxF "release-fixture: the newest glibc symbol version it needs is GLIBC_2.2.5; the floor is GLIBC_2.28" "$tmp/out" \
  || fail "(c) the newest glibc line is not GLIBC_2.2.5"
grep -qxF "release-fixture does not link libstdc++" "$tmp/out" || fail "(c) the no-libstdc++ line is missing"

# (d) GLIBC_2.3 and GLIBC_2.3.4 pass: they sort after 2.28 as strings but are older as versions,
# so a comparison that lost `sort -V` would refuse them.
symbols GLIBC_2.3 GLIBC_2.3.4 GLIBC_2.2.5
needs libc.so.6
run_step || fail "(d) GLIBC_2.3 and GLIBC_2.3.4 were refused: the comparison is not by version"
grep -qxF "release-fixture: the newest glibc symbol version it needs is GLIBC_2.3.4; the floor is GLIBC_2.28" "$tmp/out" \
  || fail "(d) the newest glibc line is not GLIBC_2.3.4"

echo "release-binaries floor check: passes up to GLIBC_2.28, refuses GLIBC_2.29 and GLIBC_2.34 by name"
