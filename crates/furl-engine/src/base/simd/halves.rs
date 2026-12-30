//! What AVX2 and BMI have and AVX has not. The first AVX has registers of 256 bits, but calculates with whole numbers in 128 bits only: every
//! instruction for them becomes two, one for each half. The compiler sees through that and keeps the halves apart as long as nobody needs them
//! together.
//!
//! These have the names of the real ones and hide them, all others are passed on. If the engine needs another one that is not here, a processor without
//! AVX2 ends the program there: `tools/avx_check.py` looks for that.
pub use core::arch::x86_64::*;

#[inline(always)]
unsafe fn low(a: __m256i) -> __m128i {
    _mm256_castsi256_si128(a)
}
#[inline(always)]
unsafe fn high(a: __m256i) -> __m128i {
    _mm256_extractf128_si256::<1>(a)
}
#[inline(always)]
unsafe fn join(low: __m128i, high: __m128i) -> __m256i {
    _mm256_insertf128_si256::<1>(_mm256_castsi128_si256(low), high)
}

macro_rules! of_two {
    ($($name:ident = $half:ident;)*) => { $(
        #[inline(always)]
        pub unsafe fn $name(a: __m256i, b: __m256i) -> __m256i {
            join($half(low(a), low(b)), $half(high(a), high(b)))
        }
    )* };
}
of_two! {
    _mm256_add_epi8 = _mm_add_epi8;
    _mm256_add_epi16 = _mm_add_epi16;
    _mm256_add_epi32 = _mm_add_epi32;
    _mm256_add_epi64 = _mm_add_epi64;
    _mm256_adds_epi8 = _mm_adds_epi8;
    _mm256_adds_epi16 = _mm_adds_epi16;
    _mm256_adds_epu8 = _mm_adds_epu8;
    _mm256_adds_epu16 = _mm_adds_epu16;
    _mm256_sub_epi8 = _mm_sub_epi8;
    _mm256_sub_epi16 = _mm_sub_epi16;
    _mm256_sub_epi32 = _mm_sub_epi32;
    _mm256_subs_epi16 = _mm_subs_epi16;
    _mm256_avg_epu16 = _mm_avg_epu16;
    _mm256_cmpeq_epi8 = _mm_cmpeq_epi8;
    _mm256_cmpeq_epi16 = _mm_cmpeq_epi16;
    _mm256_cmpeq_epi32 = _mm_cmpeq_epi32;
    _mm256_cmpgt_epi8 = _mm_cmpgt_epi8;
    _mm256_cmpgt_epi16 = _mm_cmpgt_epi16;
    _mm256_cmpgt_epi32 = _mm_cmpgt_epi32;
    _mm256_cmpgt_epi64 = _mm_cmpgt_epi64;
    _mm256_hadd_epi32 = _mm_hadd_epi32;
    _mm256_madd_epi16 = _mm_madd_epi16;
    _mm256_maddubs_epi16 = _mm_maddubs_epi16;
    _mm256_max_epi16 = _mm_max_epi16;
    _mm256_max_epi32 = _mm_max_epi32;
    _mm256_max_epu8 = _mm_max_epu8;
    _mm256_max_epu16 = _mm_max_epu16;
    _mm256_max_epu32 = _mm_max_epu32;
    _mm256_min_epu8 = _mm_min_epu8;
    _mm256_min_epu16 = _mm_min_epu16;
    _mm256_min_epu32 = _mm_min_epu32;
    _mm256_mul_epu32 = _mm_mul_epu32;
    _mm256_mulhi_epi16 = _mm_mulhi_epi16;
    _mm256_mulhi_epu16 = _mm_mulhi_epu16;
    _mm256_mulhrs_epi16 = _mm_mulhrs_epi16;
    _mm256_mullo_epi16 = _mm_mullo_epi16;
    _mm256_mullo_epi32 = _mm_mullo_epi32;
    _mm256_packs_epi16 = _mm_packs_epi16;
    _mm256_packs_epi32 = _mm_packs_epi32;
    _mm256_packus_epi16 = _mm_packus_epi16;
    _mm256_packus_epi32 = _mm_packus_epi32;
    _mm256_sad_epu8 = _mm_sad_epu8;
    _mm256_shuffle_epi8 = _mm_shuffle_epi8;
    _mm256_unpackhi_epi8 = _mm_unpackhi_epi8;
    _mm256_unpackhi_epi16 = _mm_unpackhi_epi16;
    _mm256_unpackhi_epi32 = _mm_unpackhi_epi32;
    _mm256_unpackhi_epi64 = _mm_unpackhi_epi64;
    _mm256_unpacklo_epi8 = _mm_unpacklo_epi8;
    _mm256_unpacklo_epi16 = _mm_unpacklo_epi16;
    _mm256_unpacklo_epi32 = _mm_unpacklo_epi32;
    _mm256_unpacklo_epi64 = _mm_unpacklo_epi64;
}

macro_rules! by_a_constant {
    ($($name:ident = $half:ident;)*) => { $(
        #[inline(always)]
        pub unsafe fn $name<const N: i32>(a: __m256i) -> __m256i {
            join($half::<N>(low(a)), $half::<N>(high(a)))
        }
    )* };
}
by_a_constant! {
    _mm256_slli_epi16 = _mm_slli_epi16;
    _mm256_slli_epi32 = _mm_slli_epi32;
    _mm256_slli_epi64 = _mm_slli_epi64;
    _mm256_slli_si256 = _mm_slli_si128;
    _mm256_srai_epi16 = _mm_srai_epi16;
    _mm256_srai_epi32 = _mm_srai_epi32;
    _mm256_srli_epi16 = _mm_srli_epi16;
    _mm256_srli_epi32 = _mm_srli_epi32;
    _mm256_srli_epi64 = _mm_srli_epi64;
    _mm256_srli_si256 = _mm_srli_si128;
}

macro_rules! bit_by_bit {
    ($($name:ident = $float:ident;)*) => { $(
        #[inline(always)]
        pub unsafe fn $name(a: __m256i, b: __m256i) -> __m256i {
            _mm256_castps_si256($float(_mm256_castsi256_ps(a), _mm256_castsi256_ps(b)))
        }
    )* };
}
// bits are bits: those for floats do the same, and in one piece
bit_by_bit! {
    _mm256_and_si256 = _mm256_and_ps;
    _mm256_andnot_si256 = _mm256_andnot_ps;
    _mm256_or_si256 = _mm256_or_ps;
    _mm256_xor_si256 = _mm256_xor_ps;
}

#[inline(always)]
pub unsafe fn _mm256_abs_epi8(a: __m256i) -> __m256i {
    join(_mm_abs_epi8(low(a)), _mm_abs_epi8(high(a)))
}
#[inline(always)]
pub unsafe fn _mm256_abs_epi16(a: __m256i) -> __m256i {
    join(_mm_abs_epi16(low(a)), _mm_abs_epi16(high(a)))
}
#[inline(always)]
pub unsafe fn _mm256_alignr_epi8<const N: i32>(a: __m256i, b: __m256i) -> __m256i {
    join(_mm_alignr_epi8::<N>(low(a), low(b)), _mm_alignr_epi8::<N>(high(a), high(b)))
}
#[inline(always)]
pub unsafe fn _mm256_blend_epi16<const N: i32>(a: __m256i, b: __m256i) -> __m256i {
    join(_mm_blend_epi16::<N>(low(a), low(b)), _mm_blend_epi16::<N>(high(a), high(b)))
}
#[inline(always)]
pub unsafe fn _mm256_blendv_epi8(a: __m256i, b: __m256i, mask: __m256i) -> __m256i {
    join(_mm_blendv_epi8(low(a), low(b), low(mask)), _mm_blendv_epi8(high(a), high(b), high(mask)))
}
#[inline(always)]
pub unsafe fn _mm256_sra_epi16(a: __m256i, count: __m128i) -> __m256i {
    join(_mm_sra_epi16(low(a), count), _mm_sra_epi16(high(a), count))
}
#[inline(always)]
pub unsafe fn _mm256_srl_epi32(a: __m256i, count: __m128i) -> __m256i {
    join(_mm_srl_epi32(low(a), count), _mm_srl_epi32(high(a), count))
}
/// Every number by its own count: all four by each count, and from each the one that is meant.
#[inline(always)]
pub unsafe fn _mm_srlv_epi32(a: __m128i, counts: __m128i) -> __m128i {
    let zero = _mm_setzero_si128();
    let of_0 = _mm_srl_epi32(a, _mm_blend_epi16::<0b1111_1100>(counts, zero));
    let of_1 = _mm_srl_epi32(a, _mm_srli_epi64::<32>(counts));
    let of_2 = _mm_srl_epi32(a, _mm_unpackhi_epi32(counts, zero));
    let of_3 = _mm_srl_epi32(a, _mm_srli_si128::<12>(counts));
    _mm_blend_epi16::<0b1111_0000>(
        _mm_blend_epi16::<0b0000_1100>(of_0, of_1),
        _mm_blend_epi16::<0b1100_0000>(of_2, of_3),
    )
}
#[inline(always)]
pub unsafe fn _mm256_srlv_epi32(a: __m256i, counts: __m256i) -> __m256i {
    join(_mm_srlv_epi32(low(a), low(counts)), _mm_srlv_epi32(high(a), high(counts)))
}
#[inline(always)]
pub unsafe fn _mm256_shuffle_epi32<const N: i32>(a: __m256i) -> __m256i {
    _mm256_castps_si256(_mm256_permute_ps::<N>(_mm256_castsi256_ps(a)))
}
#[inline(always)]
pub unsafe fn _mm256_movemask_epi8(a: __m256i) -> i32 {
    _mm_movemask_epi8(low(a)) | _mm_movemask_epi8(high(a)) << 16
}

// ---- wider ones from narrower ones

#[inline(always)]
pub unsafe fn _mm256_broadcastsi128_si256(a: __m128i) -> __m256i {
    join(a, a)
}
#[inline(always)]
pub unsafe fn _mm256_broadcastb_epi8(a: __m128i) -> __m256i {
    let all = _mm_shuffle_epi8(a, _mm_setzero_si128());
    join(all, all)
}
#[inline(always)]
pub unsafe fn _mm256_broadcastw_epi16(a: __m128i) -> __m256i {
    let all = _mm_shuffle_epi8(a, _mm_set1_epi16(0x0100));
    join(all, all)
}
#[inline(always)]
pub unsafe fn _mm256_broadcastss_ps(a: __m128) -> __m256 {
    let all = _mm_shuffle_ps::<0>(a, a);
    _mm256_insertf128_ps::<1>(_mm256_castps128_ps256(all), all)
}
#[inline(always)]
pub unsafe fn _mm256_cvtepi8_epi16(a: __m128i) -> __m256i {
    join(_mm_cvtepi8_epi16(a), _mm_cvtepi8_epi16(_mm_srli_si128::<8>(a)))
}
#[inline(always)]
pub unsafe fn _mm256_cvtepu8_epi16(a: __m128i) -> __m256i {
    join(_mm_cvtepu8_epi16(a), _mm_cvtepu8_epi16(_mm_srli_si128::<8>(a)))
}
#[inline(always)]
pub unsafe fn _mm256_cvtepu8_epi32(a: __m128i) -> __m256i {
    join(_mm_cvtepu8_epi32(a), _mm_cvtepu8_epi32(_mm_srli_si128::<4>(a)))
}
#[inline(always)]
pub unsafe fn _mm256_cvtepu16_epi32(a: __m128i) -> __m256i {
    join(_mm_cvtepu16_epi32(a), _mm_cvtepu16_epi32(_mm_srli_si128::<8>(a)))
}
#[inline(always)]
pub unsafe fn _mm256_cvtepi16_epi32(a: __m128i) -> __m256i {
    join(_mm_cvtepi16_epi32(a), _mm_cvtepi16_epi32(_mm_srli_si128::<8>(a)))
}

// ---- what goes from one half to the other

#[inline(always)]
pub unsafe fn _mm256_extracti128_si256<const N: i32>(a: __m256i) -> __m128i {
    _mm256_extractf128_si256::<N>(a)
}
#[inline(always)]
pub unsafe fn _mm256_inserti128_si256<const N: i32>(a: __m256i, b: __m128i) -> __m256i {
    _mm256_insertf128_si256::<N>(a, b)
}
#[inline(always)]
pub unsafe fn _mm256_permute2x128_si256<const N: i32>(a: __m256i, b: __m256i) -> __m256i {
    _mm256_permute2f128_si256::<N>(a, b)
}
#[inline(always)]
pub unsafe fn _mm256_permute4x64_pd<const N: i32>(a: __m256d) -> __m256d {
    // both halves on both sides, from each the one that is meant if it comes from there, and then the right ones. All of it is constant.
    let place = |k: i32| i64::from(N >> (2 * k) & 3);
    let odd = _mm256_setr_epi64x(place(0) << 1, place(1) << 1, place(2) << 1, place(3) << 1);
    let upper = _mm256_setr_epi64x(place(0) << 62, place(1) << 62, place(2) << 62, place(3) << 62);
    let from_low = _mm256_permutevar_pd(_mm256_permute2f128_pd::<0x00>(a, a), odd);
    let from_high = _mm256_permutevar_pd(_mm256_permute2f128_pd::<0x11>(a, a), odd);
    _mm256_blendv_pd(from_low, from_high, _mm256_castsi256_pd(upper))
}
#[inline(always)]
pub unsafe fn _mm256_permute4x64_epi64<const N: i32>(a: __m256i) -> __m256i {
    _mm256_castpd_si256(_mm256_permute4x64_pd::<N>(_mm256_castsi256_pd(a)))
}
#[inline(always)]
pub unsafe fn _mm256_permutevar8x32_ps(a: __m256, places: __m256i) -> __m256 {
    let from_low = _mm256_permutevar_ps(_mm256_permute2f128_ps::<0x00>(a, a), places);
    let from_high = _mm256_permutevar_ps(_mm256_permute2f128_ps::<0x11>(a, a), places);
    _mm256_blendv_ps(from_low, from_high, _mm256_castsi256_ps(_mm256_slli_epi32::<29>(places)))
}
#[inline(always)]
pub unsafe fn _mm256_permutevar8x32_epi32(a: __m256i, places: __m256i) -> __m256i {
    _mm256_castps_si256(_mm256_permutevar8x32_ps(_mm256_castsi256_ps(a), places))
}

// ---- BMI. TZCNT must not be used as such: older processors take it for BSF, which leaves the result open for 0.

#[inline(always)]
pub unsafe fn _tzcnt_u32(x: u32) -> u32 {
    x.trailing_zeros()
}
#[inline(always)]
pub unsafe fn _tzcnt_u64(x: u64) -> u64 {
    x.trailing_zeros().into()
}
#[inline(always)]
pub unsafe fn _blsr_u64(x: u64) -> u64 {
    x & x.wrapping_sub(1)
}
#[inline(always)]
pub unsafe fn _bzhi_u32(a: u32, index: u32) -> u32 {
    let n = index & 0xff;
    if n < 32 { a & ((1 << n) - 1) } else { a }
}
#[inline(always)]
pub unsafe fn _bzhi_u64(a: u64, index: u32) -> u64 {
    let n = index & 0xff;
    if n < 64 { a & ((1 << n) - 1) } else { a }
}

/// The bits of `x` that `mask` names, side by side.
#[inline(always)]
pub unsafe fn _pext_u32(x: u32, mask: u32) -> u32 {
    if mask == 0xf0f0 {
        return x >> 4 & 0xf | x >> 8 & 0xf0; // the only one that the kernels ask for, and the compiler knows that
    }
    let (mut r, mut left, mut n) = (0, mask, 0);
    while left != 0 {
        r |= (x >> left.trailing_zeros() & 1) << n;
        left &= left - 1;
        n += 1;
    }
    r
}

#[cfg(test)]
mod tests {
    use super::*;

    fn numbers() -> impl Iterator<Item = [u32; 8]> {
        let mut x = 0x9e37_79b9_7f4a_7c15u64;
        (0..2000).map(move |i| {
            core::array::from_fn(|k| {
                x = x.wrapping_mul(0x2545_f491_4f6c_dd1d) ^ x >> 29;
                match (i + k) % 5 {
                    0 => [0, !0, 0x8000_7fff, 0x7fff_8000, 0x80ff_7f01, 0x00ff_ff00][x as usize % 6],
                    _ => (x >> 32) as u32,
                }
            })
        })
    }
    fn wide(x: [u32; 8]) -> __m256i {
        unsafe { core::mem::transmute(x) }
    }
    fn plain(x: __m256i) -> [u32; 8] {
        unsafe { core::mem::transmute(x) }
    }

    /// Against what the handbook says, on any processor: those that are more than twice the same.
    #[test]
    fn from_half_to_half() {
        for x in numbers() {
            let a = wide(x);
            let pairs: [u64; 4] = unsafe { core::mem::transmute(x) };
            macro_rules! permute {
                ($($n:literal)*) => { $(
                    let want: [u64; 4] = core::array::from_fn(|k| pairs[$n >> (2 * k) & 3]);
                    let got: [u64; 4] = unsafe { core::mem::transmute(_mm256_permute4x64_epi64::<$n>(a)) };
                    assert_eq!(got, want, "{:x}", $n);
                )* };
            }
            permute!(0x00 0x1b 0x44 0x4e 0x55 0x93 0x39 0xd8 0xe4 0xee 0xfa 0xff 0x72 0x8d 0x27);
            let places = core::array::from_fn(|k| x[k].rotate_left(7));
            let want: [u32; 8] = core::array::from_fn(|k| x[places[k] as usize & 7]);
            assert_eq!(plain(unsafe { _mm256_permutevar8x32_epi32(a, wide(places)) }), want);
            let bytes: [u8; 32] = unsafe { core::mem::transmute(x) };
            let mask = (0..32).fold(0, |m, k| m | u32::from(bytes[k] >> 7) << k);
            assert_eq!(unsafe { _mm256_movemask_epi8(a) } as u32, mask);
            let half = unsafe { low(a) };
            let halves: [u16; 16] = unsafe { core::mem::transmute(x) };
            assert_eq!(plain(unsafe { _mm256_cvtepu8_epi32(half) }), core::array::from_fn(|k| bytes[k].into()));
            assert_eq!(plain(unsafe { _mm256_cvtepu16_epi32(half) }), core::array::from_fn(|k| halves[k].into()));
            assert_eq!(
                plain(unsafe { _mm256_cvtepi16_epi32(half) }),
                core::array::from_fn(|k| halves[k] as i16 as u32)
            );
            let words: [u16; 16] = core::array::from_fn(|k| bytes[k].into());
            let got: [u16; 16] = unsafe { core::mem::transmute(_mm256_cvtepu8_epi16(half)) };
            assert_eq!(got, words);
            assert_eq!(plain(unsafe { _mm256_broadcastw_epi16(half) }), [u32::from(halves[0]) * 0x10001; 8]);
        }
    }
    #[test]
    fn single_bits() {
        unsafe {
            assert_eq!((_tzcnt_u32(0), _tzcnt_u64(0), _tzcnt_u32(8), _tzcnt_u64(1 << 40)), (32, 64, 3, 40));
            assert_eq!((_blsr_u64(0), _blsr_u64(0b1100)), (0, 0b1000));
            assert_eq!((_bzhi_u32(!0, 0), _bzhi_u32(!0, 5), _bzhi_u32(!0, 32), _bzhi_u32(!0, 0x101)), (0, 31, !0, 1));
            assert_eq!((_bzhi_u64(!0, 0), _bzhi_u64(!0, 40), _bzhi_u64(!0, 64)), (0, (1 << 40) - 1, !0));
        }
    }
    /// Against the real ones, where there are any.
    #[cfg(target_feature = "avx2")]
    #[test]
    fn same_as_the_real_ones() {
        use core::arch::x86_64 as real;
        let mut last = [0; 8];
        for x in numbers() {
            let (a, b) = (wide(x), wide(last));
            last = x;
            macro_rules! same {
                ($($name:ident)*) => { $( assert_eq!(plain(unsafe { $name(a, b) }), plain(unsafe { real::$name(a, b) }), stringify!($name)); )* };
            }
            same!(_mm256_adds_epi8 _mm256_adds_epi16 _mm256_subs_epi16 _mm256_hadd_epi32 _mm256_maddubs_epi16 _mm256_max_epi16 _mm256_mulhi_epi16 _mm256_unpackhi_epi8 _mm256_unpackhi_epi32 _mm256_unpackhi_epi64 _mm256_unpacklo_epi8 _mm256_unpacklo_epi32 _mm256_unpacklo_epi64 _mm256_srlv_epi32 _mm256_add_epi8 _mm256_add_epi16 _mm256_add_epi32 _mm256_add_epi64 _mm256_adds_epu8 _mm256_adds_epu16 _mm256_sub_epi8 _mm256_sub_epi16 _mm256_sub_epi32 _mm256_avg_epu16 _mm256_cmpeq_epi8 _mm256_cmpeq_epi16 _mm256_cmpeq_epi32 _mm256_cmpgt_epi8 _mm256_cmpgt_epi16 _mm256_cmpgt_epi32 _mm256_cmpgt_epi64 _mm256_madd_epi16 _mm256_max_epi32 _mm256_max_epu8 _mm256_max_epu16 _mm256_max_epu32 _mm256_min_epu8 _mm256_min_epu16 _mm256_min_epu32 _mm256_mul_epu32 _mm256_mulhi_epu16 _mm256_mulhrs_epi16 _mm256_mullo_epi16 _mm256_mullo_epi32 _mm256_packs_epi16 _mm256_packs_epi32 _mm256_packus_epi16 _mm256_packus_epi32 _mm256_sad_epu8 _mm256_shuffle_epi8 _mm256_unpackhi_epi16 _mm256_unpacklo_epi16 _mm256_and_si256 _mm256_andnot_si256 _mm256_or_si256 _mm256_xor_si256);
            macro_rules! shifted {
                ($($name:ident)*) => { $( assert_eq!(plain(unsafe { $name::<5>(a) }), plain(unsafe { real::$name::<5>(a) }), stringify!($name)); )* };
            }
            shifted!(_mm256_slli_epi16 _mm256_slli_si256 _mm256_srai_epi32 _mm256_srli_si256 _mm256_slli_epi32 _mm256_slli_epi64 _mm256_srai_epi16 _mm256_srli_epi16 _mm256_srli_epi32 _mm256_srli_epi64 _mm256_shuffle_epi32);
            unsafe {
                assert_eq!(plain(_mm256_abs_epi8(a)), plain(real::_mm256_abs_epi8(a)));
                assert_eq!(plain(_mm256_abs_epi16(a)), plain(real::_mm256_abs_epi16(a)));
                assert_eq!(plain(_mm256_alignr_epi8::<13>(a, b)), plain(real::_mm256_alignr_epi8::<13>(a, b)));
                assert_eq!(plain(_mm256_blend_epi16::<0xa5>(a, b)), plain(real::_mm256_blend_epi16::<0xa5>(a, b)));
                assert_eq!(
                    plain(_mm256_blendv_epi8(a, b, wide(x.map(|x| x.rotate_left(9))))),
                    plain(real::_mm256_blendv_epi8(a, b, wide(x.map(|x| x.rotate_left(9)))))
                );
                let count = _mm_cvtsi32_si128(x[0] as i32 & 15);
                assert_eq!(plain(_mm256_sra_epi16(a, count)), plain(real::_mm256_sra_epi16(a, count)));
                assert_eq!(
                    plain(_mm256_permute2x128_si256::<0x21>(a, b)),
                    plain(real::_mm256_permute2x128_si256::<0x21>(a, b))
                );
            }
        }
    }
}
