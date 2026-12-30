//! On x86-64 everything here is compiled for processors with AVX2 and BMI2. On an older one the programs would end at some instruction
//! with nothing but a number for an error, or worse: count zeros wrongly, because LZCNT runs as BSR there. So this looks
//! before any other code of theirs runs, and is written in the instructions that every x86-64 processor has. On ARM64 it is the instructions for CRC-32C that
//! the very first ones did not have.
pub use super::system::look_at_processor;

/// Whether this build does without AVX2: see `.cargo/avx.toml`.
#[cfg(target_arch = "x86_64")]
pub const FOR_OLDER: bool = cfg!(not(target_feature = "avx2"));
/// Leaf 1, ecx: FMA, MOVBE, AVX, F16C; for older ones SSSE3, SSE4.1, SSE4.2, POPCNT, AVX.
#[cfg(target_arch = "x86_64")]
pub const FACTS_1: u32 =
    if FOR_OLDER { 1 << 9 | 1 << 19 | 1 << 20 | 1 << 23 | 1 << 28 } else { 1 << 12 | 1 << 22 | 1 << 28 | 1 << 29 };
/// Leaf 7, ebx: BMI1, AVX2, BMI2.
#[cfg(target_arch = "x86_64")]
pub const FACTS_7: u32 = if FOR_OLDER { 0 } else { 1 << 3 | 1 << 5 | 1 << 8 };
/// Leaf 0x80000001, ecx: LZCNT.
#[cfg(target_arch = "x86_64")]
pub const FACTS_8: u32 = if FOR_OLDER { 0 } else { 1 << 5 };
/// In a console. The end of the line is that of the system.
pub const TOO_OLD: &str = if cfg!(target_arch = "aarch64") {
    "furl: this program needs a processor with instructions for CRC-32 (ARMv8.1, and most with ARMv8.0)\n"
} else if cfg!(all(windows, not(target_feature = "avx2"))) {
    "furl: this program needs a processor with AVX (Intel's and AMD's since 2011)\r\n"
} else if cfg!(not(target_feature = "avx2")) {
    "furl: this program needs a processor with AVX (Intel's and AMD's since 2011)\n"
} else if cfg!(windows) {
    "furl: this program needs a processor with AVX2 and BMI2 (Intel's since 2013, AMD's since 2015)\r\n"
} else {
    "furl: this program needs a processor with AVX2 and BMI2 (Intel's since 2013, AMD's since 2015)\n"
};

/// For the programs.
#[macro_export]
macro_rules! checks_processor {
    () => {
        $crate::before_everything!(LOOK_AT_PROCESSOR, $crate::base::processor::look_at_processor);
    };
}

#[cfg(test)]
mod tests {
    #[test]
    fn this_one_is_good_enough() {
        assert_eq!(unsafe { super::look_at_processor() }, 0);
    }
}
