//! Calls `std::time::Instant::now()` only off wasm32, the shape of ikigai-store's
//! Deadline fix (ledger #4851). The wasm test below would panic with "time not
//! implemented on this platform" if the cfg were dropped, which a compile-only wasm
//! gate cannot see.

/// Milliseconds since `start`, or `None` on wasm32, where there is no wall clock.
pub fn elapsed_ms() -> Option<u128> {
    #[cfg(not(target_family = "wasm"))]
    {
        let start = std::time::Instant::now();
        Some(start.elapsed().as_millis())
    }
    #[cfg(target_family = "wasm")]
    {
        None
    }
}
