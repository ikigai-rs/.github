#!/usr/bin/env bash
# release-packages-test.sh: release-binaries.yml's `install linux-packages` step hands each valid
# name to dnf as its own argument, refuses anything else before dnf runs, and does nothing for an
# empty input (ledger #5145). The step's script is read out of release-binaries.yml itself, as
# release-floor-test.sh reads its step, and runs with a stub `dnf` and `rpm` first on PATH: the
# stub dnf writes each argument it got on its own line, so a name split or joined wrongly shows.
#
# Run: bash .github/scripts/release-packages-test.sh   (exit 0 = the step behaves; needs ruby)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../workflows/release-binaries.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ruby -ryaml -e '
  doc = YAML.safe_load(File.read(ARGV[0]), aliases: false)
  step = doc["jobs"]["build"]["steps"].find { |s| s["name"] == "install linux-packages" }
  abort "release-binaries.yml: no step named `install linux-packages` in the build job" unless step
  abort "release-binaries.yml: `install linux-packages` is not Linux-only" unless step["if"].to_s.include?("-linux-gnu")
  abort "release-binaries.yml: `install linux-packages` does not take the input through env" \
    unless step.dig("env", "LINUX_PACKAGES") == "${{ inputs.linux-packages }}"
  abort "release-binaries.yml: `install linux-packages` expands an expression inside run:" if step["run"].include?("${{")
  print step["run"]
' "$workflow" > "$tmp/step.sh"

# The stubs. dnf: one argument per line into $tmp/dnf.args; exits $DNF_STATUS (default 0).
# rpm -q --whatprovides NAME: prints NAME-1.0-1.el8.x86_64, or fails for a name in $RPM_MISSING.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/dnf" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$tmp/dnf.args"
exit "\${DNF_STATUS:-0}"
EOF
cat > "$tmp/bin/rpm" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -q ] && [ "$2" = --whatprovides ] || { echo "stub rpm: unexpected $*" >&2; exit 2; }
[ "$3" != "${RPM_MISSING:-}" ] || { echo "no package provides $3"; exit 1; }
echo "$3-1.0-1.el8.x86_64"
EOF
chmod +x "$tmp/bin/dnf" "$tmp/bin/rpm"

fail() { echo "FAIL: $*"; echo "--- output"; cat "$tmp/out"; exit 1; }

# run_step VALUE: the step as a Linux build job runs it, in a scratch directory (so a `$(touch …)`
# that ran would leave a file there) holding one decoy file, `clang-decoy`, that `clang*` would
# match if the step globbed. Its status is the step's.
run_step() {
  rm -rf "$tmp/ws" "$tmp/dnf.args"; mkdir -p "$tmp/ws"; : > "$tmp/ws/clang-decoy"
  (cd "$tmp/ws" && env PATH="$tmp/bin:$PATH" LINUX_PACKAGES="$1" bash -eo pipefail "$tmp/step.sh") > "$tmp/out" 2>&1
}

# (a) Valid names, separated by runs of spaces, a tab and a newline, with `.`, `+`, `_` and `-`
# inside: dnf gets `install -y` and then each name as its own argument, in order; each is queried.
run_step "clang-devel   gcc-c++	zlib-devel
  python3.11 lib_x" || fail "(a) valid names were refused"
printf '%s\n' install -y clang-devel gcc-c++ zlib-devel python3.11 lib_x > "$tmp/want"
cmp -s "$tmp/want" "$tmp/dnf.args" || { echo "--- dnf got"; cat "$tmp/dnf.args"; fail "(a) dnf did not get install -y and each name as its own argument"; }
for name in clang-devel gcc-c++ zlib-devel python3.11 lib_x; do
  grep -qxF "linux-packages: $name is $name-1.0-1.el8.x86_64" "$tmp/out" || fail "(a) no installed-version line for $name"
done
grep -q '^linux-packages: installed in [0-9][0-9]* s$' "$tmp/out" || fail "(a) no install-time line"

# (b) A space separates names, so "a b" is two names; no argument dnf gets holds a space.
run_step "clang-devel a b" || fail "(b) three valid names were refused"
printf '%s\n' install -y clang-devel a b > "$tmp/want"
cmp -s "$tmp/want" "$tmp/dnf.args" || fail "(b) \"a b\" did not reach dnf as two arguments"

# (c) Each of these is refused by name, before dnf runs, and runs nothing: a name holding a
# carriage return or a no-break space (whitespace the split does not take), `;`, `$(`, a backtick,
# a leading `-` (an option), a slash (a path), a glob, a pipe and a quote.
nbsp="$(printf 'a\302\240b')"
for bad in "clang-devel$(printf '\r')" "$nbsp" "clang-devel;touch" "pwned;" '$(touch' 'x`touch`' \
  -y --nogpgcheck /usr/bin/clang ../x "clang*" "a|b" "a'b" '"a"' "a=b" "+x" ".x"; do
  if run_step "clang-devel $bad zlib-devel"; then fail "(c) \"$bad\" was accepted"; fi
  [ ! -e "$tmp/dnf.args" ] || fail "(c) dnf ran although \"$bad\" was given"
  [ "$(ls -A "$tmp/ws")" = clang-decoy ] || fail "(c) \"$bad\" ran something: $(ls -A "$tmp/ws")"
  grep -qxF "::error::linux-packages: \"$bad\" is not a package name. Give dnf package names, separated by spaces." "$tmp/out" \
    || fail "(c) the error for \"$bad\" is not the expected sentence"
  if grep -q 'clang-devel\" is not\|zlib-devel\" is not' "$tmp/out"; then fail "(c) a valid name beside \"$bad\" was refused"; fi
done
# `$(touch x)` split by the spaces it holds: both halves are refused, and no x appears.
if run_step '$(touch x)'; then fail "(c) \$(touch x) was accepted"; fi
[ ! -e "$tmp/dnf.args" ] && [ ! -e "$tmp/ws/x" ] || fail "(c) \$(touch x) reached dnf or ran"
grep -qxF '::error::linux-packages: "$(touch" is not a package name. Give dnf package names, separated by spaces.' "$tmp/out" \
  && grep -qxF '::error::linux-packages: "x)" is not a package name. Give dnf package names, separated by spaces.' "$tmp/out" \
  || fail "(c) the errors for \$(touch x) do not name both halves"

# (d) Empty, or only whitespace: dnf is not called, and the step says so in one line.
for empty in "" "   " "
	 "; do
  run_step "$empty" || fail "(d) an empty input failed the step"
  [ ! -e "$tmp/dnf.args" ] || fail "(d) dnf ran for an empty input"
  [ "$(cat "$tmp/out")" = "linux-packages: none requested; nothing installed" ] || fail "(d) the output is not the one line"
done

# (e) A failing dnf fails the step; a name no installed package provides fails it, by name.
if DNF_STATUS=1 run_step "clang-devel"; then fail "(e) a failing dnf passed the step"; fi
if RPM_MISSING=zlib-devel run_step "clang-devel zlib-devel"; then fail "(e) a name nothing provides passed the step"; fi
grep -qxF '::error::linux-packages: dnf finished, but no installed package provides "zlib-devel".' "$tmp/out" \
  || fail "(e) the not-provided error is not the expected sentence"

echo "release-binaries linux-packages: names reach dnf one per argument, bad names are refused before dnf, empty installs nothing"
