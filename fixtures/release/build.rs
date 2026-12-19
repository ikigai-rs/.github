//! For a Linux target, the build needs the package selftest.yml passes in `linux-packages`
//! (ledger #5145), so a run that drops that input, or a workflow that stops installing it before
//! the build, fails to build the fixture, as dropping `features` does. The binary itself links
//! nothing from it: the almalinux:8 run, which has no such package, proves that.
use std::process::Command;

const PACKAGE: &str = "clang-devel";

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("linux") {
        return;
    }
    let query = Command::new("rpm").args(["-q", PACKAGE]).output();
    match query {
        Ok(out) if out.status.success() => {
            let version = String::from_utf8_lossy(&out.stdout);
            println!(
                "cargo:warning=linux-packages reached the build: {}",
                version.trim()
            );
        }
        Ok(out) => panic!(
            "{PACKAGE} is not installed ({}), so linux-packages did not reach the build. \
             selftest.yml passes linux-packages: {PACKAGE}.",
            String::from_utf8_lossy(&out.stdout).trim()
        ),
        Err(err) => panic!("rpm could not be run ({err}), so {PACKAGE} cannot be checked."),
    }
}
