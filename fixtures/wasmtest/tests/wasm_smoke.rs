//! Run by rust.yml's `wasm32 test` job under wasm-bindgen-test-runner. On the host this
//! file is empty, so the native `cargo test` builds it and runs nothing.
#![cfg(target_arch = "wasm32")]

use wasm_bindgen_test::wasm_bindgen_test;

#[wasm_bindgen_test]
fn runs_without_a_wall_clock() {
    assert_eq!(wasmtest_fixture::elapsed_ms(), None);
}
