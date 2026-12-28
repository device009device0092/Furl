//! The instructions of the processor, for all code that asks for them by name. With AVX2 they are what they are. A build for older processors, which
//! have AVX but no AVX2 (`.cargo/avx.toml`), gets those that are missing from `halves.rs`, under the same names and with the same results. So the
//! codecs exist only once, and archives are the same.
#[cfg(target_feature = "avx2")]
pub use core::arch::x86_64::*;

#[cfg(any(test, not(target_feature = "avx2")))]
mod halves;
#[cfg(not(target_feature = "avx2"))]
pub use halves::*;
