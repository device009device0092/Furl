//! Everything here is compiled for processors with AVX2 and BMI2, or, in the build for older ones (`.cargo/avx.toml`), with AVX and SSE4.2. On one that
//! is older still the programs would end at some instruction with nothing but a number for an error, or worse: count zeros wrongly, because LZCNT runs as
//! BSR there. So this looks before any other code of theirs runs, and is written in the instructions that every x86-64 processor has.
//!
//! On Windows a program that needs AVX2 and finds none looks for its brother first: `furl.exe` starts `furl-avx.exe`, if that lies beside it, with the same
//! command line, and ends as that one does.
pub use super::system::look_at_processor;

/// Whether this build does without AVX2.
pub const FOR_OLDER: bool = cfg!(not(target_feature = "avx2"));

/// Leaf 1, ecx: FMA, MOVBE, AVX, F16C; for older ones SSSE3, SSE4.1, SSE4.2, POPCNT, AVX.
pub const FACTS_1: u32 =
    if FOR_OLDER { 1 << 9 | 1 << 19 | 1 << 20 | 1 << 23 | 1 << 28 } else { 1 << 12 | 1 << 22 | 1 << 28 | 1 << 29 };
/// Leaf 7, ebx: BMI1, AVX2, BMI2.
pub const FACTS_7: u32 = if FOR_OLDER { 0 } else { 1 << 3 | 1 << 5 | 1 << 8 };
/// Leaf 0x80000001, ecx: LZCNT.
pub const FACTS_8: u32 = if FOR_OLDER { 0 } else { 1 << 5 };
/// In a console. The end of the line is that of the system.
pub const TOO_OLD: &str = match (cfg!(windows), FOR_OLDER) {
    (true, false) => {
        "furl: this program needs a processor with AVX2 and BMI2 (Intel's since 2013, AMD's since 2015)\r\n"
    }
    (false, false) => {
        "furl: this program needs a processor with AVX2 and BMI2 (Intel's since 2013, AMD's since 2015)\n"
    }
    (true, true) => "furl: this program needs a processor with AVX (Intel's and AMD's since 2011)\r\n",
    (false, true) => "furl: this program needs a processor with AVX (Intel's and AMD's since 2011)\n",
};

/// For the programs. `$brother`: whether to look for the build for older processors. Not for `Furl.sfx`: that is started among downloads, where anybody
/// may have put a program with such a name.
#[macro_export]
macro_rules! checks_processor {
    ($brother:expr) => {
        $crate::before_everything!(LOOK_AT_PROCESSOR, $crate::base::processor::look_at_processor::<{ $brother }>);
    };
}

#[cfg(test)]
mod tests {
    #[test]
    fn this_one_is_good_enough() {
        assert_eq!(unsafe { super::look_at_processor::<false>() }, 0);
    }
}
