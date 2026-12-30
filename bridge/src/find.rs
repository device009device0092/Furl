//! Which files of an archive contain a phrase. The engine shows their contents while it unpacks them in memory; nothing goes to the disk.
//!
//! The phrase is looked for as UTF-8, as UTF-16 and in the old character set of Windows (1251 for Ukrainian), all at once: `Phrase` makes one pattern
//! of bytes out of them. Contents come in stretches, in any order and from many threads, so `State` keeps the ends of each, and what lies across a
//! border is found when the file is complete.
use std::collections::HashMap;
use std::sync::Mutex;

use furl_engine::{Archive, Errc, Look, StopToken};
use regex::bytes::{Regex, RegexBuilder};
use windows_sys::Win32::Globalization::{
    GetLocaleInfoEx, LOCALE_IDEFAULTANSICODEPAGE, LOCALE_RETURN_NUMBER, MultiByteToWideChar, WC_NO_BEST_FIT_CHARS,
    WideCharToMultiByte,
};

use crate::wire::{Message, Reply, tell};
use crate::{LEFT_OUT, Outcome, Trouble, watch};

const MATCH_CASE: u32 = 1;
/// In UTF-16 units.
const LONGEST_PHRASE: usize = 1000;
/// Of a large file only the beginning is shown.
const MOST_TO_SHOW: u64 = 64 << 20;
const MOST_LINES: usize = 1000;
/// Bytes of a line on either side of what was found.
const AROUND: usize = 160;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Letters {
    Utf8,
    Wide,
    Old,
}

/// What programs without Unicode use here, whatever this program says of itself.
fn old_set() -> u32 {
    let mut set = 0u32;
    // LOCALE_NAME_SYSTEM_DEFAULT
    let name: Vec<u16> = "!x-sys-default-locale\0".encode_utf16().collect();
    let what = LOCALE_IDEFAULTANSICODEPAGE | LOCALE_RETURN_NUMBER;
    match unsafe { GetLocaleInfoEx(name.as_ptr(), what, (&raw mut set).cast(), 2) } {
        0 => 1252,
        _ if set == 0 => 1252, // languages that never had one
        _ => set,
    }
}
/// Nothing if the set does not have this letter.
fn in_old_set(c: char, set: u32) -> Option<Vec<u8>> {
    let mut units = [0; 2];
    let units = c.encode_utf16(&mut units);
    let (mut bytes, mut lacks) = ([0u8; 8], 0);
    let n = unsafe {
        WideCharToMultiByte(
            set,
            WC_NO_BEST_FIT_CHARS,
            units.as_ptr(),
            units.len() as i32,
            bytes.as_mut_ptr(),
            bytes.len() as i32,
            std::ptr::null(),
            &mut lacks,
        )
    };
    (n > 0 && lacks == 0).then(|| bytes[..n as usize].to_vec())
}
fn from_old_set(bytes: &[u8], set: u32) -> String {
    let mut wide = vec![0u16; bytes.len()];
    let n = unsafe {
        MultiByteToWideChar(set, 0, bytes.as_ptr(), bytes.len() as i32, wide.as_mut_ptr(), wide.len() as i32)
    };
    String::from_utf16_lossy(&wide[..n.max(0) as usize])
}

/// The letter itself, and its other case if that is one letter as well.
fn cases(c: char, exact: bool) -> Vec<char> {
    let mut all = vec![c];
    if !exact {
        let single = |mut i: Box<dyn Iterator<Item = char>>| i.next().filter(|_| i.next().is_none());
        for x in [single(Box::new(c.to_lowercase())), single(Box::new(c.to_uppercase()))].into_iter().flatten() {
            if !all.contains(&x) {
                all.push(x);
            }
        }
    }
    all
}

pub struct Phrase {
    any: Regex,
    each: Vec<(Letters, Regex)>,
    /// Bytes of the longest thing that it can match.
    longest: usize,
    /// Whether a match can begin inside of another one, as "abab" in "ababab". Then it takes all places of a file to count them.
    overlaps: bool,
    set: u32,
}
impl Phrase {
    fn new(text: &str, exact: bool, set: u32) -> Result<Self, Trouble> {
        if text.is_empty() || text.encode_utf16().count() > LONGEST_PHRASE {
            return Err(Errc::InvalidArgument.into());
        }
        let encode = |letters: Letters, c: char| match letters {
            Letters::Utf8 => Some(c.to_string().into_bytes()),
            Letters::Wide => Some(c.encode_utf16(&mut [0; 2]).iter().flat_map(|u| u.to_le_bytes()).collect()),
            Letters::Old => in_old_set(c, set),
        };
        let mut ways: Vec<(Letters, Vec<Vec<Vec<u8>>>)> = Vec::new();
        for letters in [Letters::Utf8, Letters::Wide, Letters::Old] {
            // for each letter of the phrase, how it can stand there
            let places: Option<Vec<Vec<Vec<u8>>>> = text
                .chars()
                .map(|c| {
                    let mut all: Vec<Vec<u8>> =
                        cases(c, exact).into_iter().filter_map(|x| encode(letters, x)).collect();
                    all.sort();
                    all.dedup();
                    // what is typed has to be there itself, not only its other case
                    encode(letters, c).map(|_| all)
                })
                .collect();
            if let Some(places) = places
                && ways.iter().all(|(_, p)| *p != places)
            {
                ways.push((letters, places));
            }
        }
        let pattern = |places: &[Vec<Vec<u8>>]| -> String {
            let bytes = |b: &Vec<u8>| b.iter().map(|x| format!("\\x{x:02X}")).collect::<String>();
            places.iter().map(|p| format!("(?:{})", p.iter().map(bytes).collect::<Vec<_>>().join("|"))).collect()
        };
        let compile = |p: &str| {
            let made = RegexBuilder::new(p).unicode(false).size_limit(64 << 20).dfa_size_limit(16 << 20).build();
            made.map_err(|_| Trouble::from(Errc::InvalidArgument))
        };
        let patterns: Vec<String> = ways.iter().map(|(_, places)| pattern(places)).collect();
        let longest = |places: &Vec<Vec<Vec<u8>>>| places.iter().map(|p| p.iter().map(Vec::len).max().unwrap()).sum();
        Ok(Self {
            any: compile(&patterns.join("|"))?,
            each: ways
                .iter()
                .zip(&patterns)
                .map(|((l, _), p)| Ok((*l, compile(p)?)))
                .collect::<Result<_, Trouble>>()?,
            longest: ways.iter().map(|(_, places)| longest(places)).max().unwrap(),
            overlaps: ways.iter().any(|(_, places)| can_overlap(places)),
            set,
        })
    }
    /// The phrase, then flags.
    pub fn read(m: &mut Message) -> Result<Self, Trouble> {
        let (text, flags) = (m.text()?, m.number()?);
        Self::new(&text, flags & MATCH_CASE != 0, old_set())
    }
    /// How a match is written that begins here.
    fn letters_at(&self, data: &[u8], at: usize, end: usize) -> Letters {
        let is = |r: &Regex| r.find_at(data, at).is_some_and(|m| m.start() == at && m.end() == end);
        self.each.iter().find(|(_, r)| is(r)).map_or(Letters::Utf8, |(l, _)| *l)
    }
}
/// Whether the end of the phrase can be its beginning.
fn can_overlap(places: &[Vec<Vec<u8>>]) -> bool {
    let meet = |a: &Vec<Vec<u8>>, b: &Vec<Vec<u8>>| a.iter().any(|x| b.contains(x));
    (1..places.len()).any(|shift| places[shift..].iter().zip(places).all(|(a, b)| meet(a, b)))
}

/// The two ends of a stretch, as much of them as can belong to a match that goes on beyond.
struct Ends {
    offset: u64,
    size: u64,
    head: Vec<u8>,
    tail: Vec<u8>,
}
/// What is known of a file that is not complete yet.
#[derive(Default)]
struct State {
    count: u64,
    /// Where all matches begin and end, if they can overlap.
    places: Vec<(u64, u64)>,
    ends: Vec<Ends>,
}
impl State {
    fn found(&mut self, phrase: &Phrase, at: u64, size: usize) {
        self.count += 1;
        if phrase.overlaps {
            self.places.push((at, at + size as u64));
        }
    }
    fn finish(mut self, phrase: &Phrase) -> u64 {
        self.ends.sort_unstable_by_key(|e| e.offset);
        let ends = std::mem::take(&mut self.ends);
        let reach = phrase.longest - 1;
        let mut window = Vec::new();
        for (i, e) in ends.iter().enumerate() {
            window.clear();
            window.extend_from_slice(&e.tail);
            let border = window.len();
            let mut next = e.offset + e.size;
            for f in &ends[i + 1..] {
                if f.offset != next || window.len() >= border + reach {
                    break;
                }
                window.extend_from_slice(&f.head);
                next += f.size;
            }
            // those that begin in this stretch and end behind it
            each_match(phrase, &window, true, |at, end| {
                if at < border && end > border {
                    self.found(phrase, e.offset + e.size - border as u64 + at as u64, end - at);
                }
                at < border
            });
        }
        if !phrase.overlaps {
            return self.count;
        }
        // from the first one on, those that do not lie in the one before
        self.places.sort_unstable();
        let mut free = 0;
        self.places
            .iter()
            .filter(|(at, end)| {
                *at >= free && {
                    free = *end;
                    true
                }
            })
            .count() as u64
    }
}
/// `all`: also those that begin inside of another one. Goes on as long as it is told to.
fn each_match(phrase: &Phrase, data: &[u8], all: bool, mut f: impl FnMut(usize, usize) -> bool) {
    let mut from = 0;
    while let Some(m) = phrase.any.find_at(data, from) {
        if !f(m.start(), m.end()) {
            return;
        }
        from = if all { m.start() + 1 } else { m.end() };
    }
}

/// Counts in all files at once.
struct Finder<'a> {
    phrase: &'a Phrase,
    /// Files that are being unpacked. Several maps, so that threads hardly ever wait for each other.
    open: Vec<Mutex<HashMap<u32, State>>>,
    found: &'a (dyn Fn(u32, u64) + Sync),
}
impl<'a> Finder<'a> {
    fn new(phrase: &'a Phrase, found: &'a (dyn Fn(u32, u64) + Sync)) -> Self {
        Self { phrase, open: (0..64).map(|_| Mutex::default()).collect(), found }
    }
    fn states(&self, entry: u32) -> std::sync::MutexGuard<'_, HashMap<u32, State>> {
        self.open[entry as usize % self.open.len()].lock().unwrap_or_else(|e| e.into_inner())
    }
}
impl Look for Finder<'_> {
    fn part(&self, entry: u32, offset: u64, data: &[u8]) {
        let mut here = State::default();
        each_match(self.phrase, data, self.phrase.overlaps, |at, end| {
            here.found(self.phrase, offset + at as u64, end - at);
            true
        });
        let n = data.len().min(self.phrase.longest - 1);
        let (head, tail) = (data[..n].to_vec(), data[data.len() - n..].to_vec());
        let mut states = self.states(entry);
        let s = states.entry(entry).or_default();
        s.count += here.count;
        s.places.append(&mut here.places);
        s.ends.push(Ends { offset, size: data.len() as u64, head, tail });
    }
    fn again(&self, entry: u32) {
        self.states(entry).remove(&entry);
    }
    fn end(&self, entry: u32, _good: bool) {
        let state = self.states(entry).remove(&entry);
        let count = state.map_or(0, |s| s.finish(self.phrase));
        if count != 0 {
            (self.found)(entry, count);
        }
    }
}

/// "*.txt *.md | old*": names that match one of the first and none of those behind the line. With a slash in it a pattern is about the whole path.
struct Mask {
    wanted: Vec<String>,
    not: Vec<String>,
}
impl Mask {
    fn new(text: &str) -> Self {
        let list = |s: &str| -> Vec<String> {
            s.split([' ', ';']).filter(|x| !x.is_empty()).map(|x| x.replace('\\', "/")).collect()
        };
        let (wanted, not) = text.split_once('|').unwrap_or((text, ""));
        Self { wanted: list(wanted), not: list(not) }
    }
    fn takes(&self, path: &str) -> bool {
        let name = path.rsplit('/').next().unwrap_or(path);
        // people write "*.*" for everything
        let is = |p: &String| p == "*.*" || furl_engine::matches(p, if p.contains('/') { path } else { name });
        (self.wanted.is_empty() || self.wanted.iter().any(is)) && !self.not.iter().any(is)
    }
}

/// Tells the plugin of every file that has the phrase, as soon as it is known, with the number of times.
pub fn find(archive: &dyn Archive, m: &mut Message, stop: &StopToken) -> Outcome {
    let phrase = Phrase::read(m)?;
    let mask = Mask::new(&m.text()?);
    let entries = archive.entries().iter().enumerate();
    let which: Vec<u32> =
        entries.filter(|(_, e)| !e.is_folder() && mask.takes(&e.path)).map(|(i, _)| i as u32).collect();
    if which.is_empty() {
        return Ok(String::new()); // for the engine that would be everything
    }
    let found = |entry: u32, count: u64| {
        if !Reply::default().number(entry).long(count).send(tell::FOUND) {
            stop.stop();
        }
    };
    let finder = Finder::new(&phrase, &found);
    let done = watch(stop, |p| archive.look(&which, &finder, Some(p), stop))?;
    match done.skipped.first() {
        None => Ok(String::new()),
        Some(first) => {
            let names: Vec<String> =
                done.skipped.iter().take(10).map(|s| s.path.to_string_lossy().into_owned()).collect();
            let more = if done.skipped.len() > names.len() { "\n..." } else { "" };
            Err(Trouble { number: LEFT_OUT, text: format!("{}\n{}{more}", first.reason, names.join("\n")) })
        }
    }
}

/// A line for people: its number, its text, and where in it (UTF-16 units) the phrase stands.
#[derive(Debug, PartialEq)]
struct Line {
    number: u32,
    text: String,
    marks: Vec<(u32, u32)>,
}
fn lines_with(phrase: &Phrase, data: &[u8]) -> Vec<Line> {
    let mut lines: Vec<Line> = Vec::new();
    // the line that is being looked at, in bytes, and what was found in it
    let (mut counted, mut number) = (0, 1);
    let mut matches = Vec::new();
    each_match(phrase, data, false, |at, end| {
        matches.push((at, end));
        matches.len() < 100_000
    });
    let mut i = 0;
    while i < matches.len() && lines.len() < MOST_LINES {
        let (at, end) = matches[i];
        let wide = phrase.letters_at(data, at, end) == Letters::Wide;
        let step = if wide { 2 } else { 1 };
        let is_break = |k: usize| data[k] == b'\n' && (!wide || data.get(k + 1) == Some(&0));
        // steps from the match, so that UTF-16 is looked at in the right places
        let mut begin = at;
        while begin >= step && at - begin < AROUND * step && !is_break(begin - step) {
            begin -= step;
        }
        let mut stop = end;
        while stop + step <= data.len() && stop - end < AROUND * step && !is_break(stop) {
            stop += step;
        }
        let cut_before = begin >= step && !is_break(begin - step);
        let cut_behind = stop + step <= data.len() && !is_break(stop);
        if !wide {
            // not through the middle of a letter
            while cut_before && begin < at && data[begin] & 0xc0 == 0x80 {
                begin += 1;
            }
            while cut_behind && stop > end && stop < data.len() && data[stop] & 0xc0 == 0x80 {
                stop -= 1;
            }
        }
        while counted < at {
            number += u32::from(data[counted] == b'\n');
            counted += 1;
        }
        let utf8 = !wide && std::str::from_utf8(&data[begin..stop]).is_ok();
        let decode = |part: &[u8]| -> String {
            let text = match () {
                _ if wide => {
                    let units: Vec<u16> = part.chunks_exact(2).map(|x| u16::from_le_bytes([x[0], x[1]])).collect();
                    String::from_utf16_lossy(&units)
                }
                _ if utf8 => String::from_utf8_lossy(part).into_owned(),
                _ => from_old_set(part, phrase.set),
            };
            // one for one, or the marks would not fit any more
            let plain = |c: char| match c {
                '\t' => ' ',
                c if c.is_control() || matches!(c, '\u{2028}' | '\u{2029}' | '\u{feff}') => '\u{b7}',
                c => c,
            };
            text.trim_end_matches('\r').chars().map(plain).collect()
        };
        let units = |s: &str| s.encode_utf16().count() as u32;
        let mut line = Line { number, text: String::new(), marks: Vec::new() };
        if cut_before {
            line.text.push('\u{2026}');
        }
        let mut done = begin;
        while let Some(&(a, b)) = matches.get(i).filter(|m| m.1 <= stop) {
            line.text += &decode(&data[done..a]);
            let from = units(&line.text);
            line.text += &decode(&data[a..b]);
            line.marks.push((from, units(&line.text) - from));
            done = b;
            i += 1;
        }
        line.text += &decode(&data[done..stop]);
        if cut_behind {
            line.text.push('\u{2026}');
        }
        lines.push(line);
    }
    lines
}

/// The lines of one file that have the phrase. The answer is not empty if there are more.
pub fn show(archive: &dyn Archive, m: &mut Message) -> Outcome {
    let entry = m.number()?;
    let phrase = Phrase::read(m)?;
    let size = archive.entries().get(entry as usize).filter(|e| !e.is_folder()).ok_or(Errc::InvalidArgument)?.size;
    let data = archive.read(entry, MOST_TO_SHOW)?;
    let lines = lines_with(&phrase, &data);
    for part in lines.chunks(100) {
        let mut r = Reply::default().number(part.len() as u32);
        for l in part {
            r = r.number(l.number).text(&l.text).number(l.marks.len() as u32);
            for (at, n) in &l.marks {
                r = r.number(*at).number(*n);
            }
        }
        r.send(tell::LINES);
    }
    Ok(if size > MOST_TO_SHOW || lines.len() == MOST_LINES { "more".into() } else { String::new() })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn phrase(text: &str, exact: bool) -> Phrase {
        Phrase::new(text, exact, 1251).unwrap_or_else(|t| panic!("{}", t.text))
    }
    fn wide(s: &str) -> Vec<u8> {
        s.encode_utf16().flat_map(u16::to_le_bytes).collect()
    }
    fn old(s: &str) -> Vec<u8> {
        s.chars().flat_map(|c| in_old_set(c, 1251).unwrap()).collect()
    }
    /// The file in stretches that end at these places, given in another order.
    fn count(p: &Phrase, data: &[u8], cuts: &[usize]) -> u64 {
        let total = Mutex::new(0);
        let found = |_: u32, n: u64| *total.lock().unwrap() += n;
        let finder = Finder::new(p, &found);
        let mut borders = vec![0];
        borders.extend(cuts);
        borders.push(data.len());
        for pair in borders.windows(2).rev() {
            if pair[0] != pair[1] {
                finder.part(7, pair[0] as u64, &data[pair[0]..pair[1]]);
            }
        }
        finder.end(7, true);
        drop(finder);
        total.into_inner().unwrap()
    }

    #[test]
    fn all_character_sets_and_cases() {
        let text = "Їжак і ЇЖАК, їжак";
        for data in [text.as_bytes().to_vec(), wide(text), old(text)] {
            assert_eq!(count(&phrase("їжак", false), &data, &[]), 3);
            assert_eq!(count(&phrase("їжак", true), &data, &[]), 1);
            assert_eq!(count(&phrase("їжаки", false), &data, &[]), 0);
        }
        assert_eq!(count(&phrase("a.c", false), b"abc a.c A.C", &[]), 2, "a dot is a dot");
        // what the old set does not have is still found in the others
        assert_eq!(count(&phrase("日本", false), "x日本".as_bytes(), &[]), 1);
        assert!(Phrase::new("", false, 1251).is_err());
    }
    /// The same number wherever the engine cuts, also into single bytes.
    #[test]
    fn across_borders() {
        for (what, text) in [
            ("ababab", "xabababababab ababab"),
            ("аа", "ааааа б аа"),
            ("слово", "слово словослово СЛОВО"),
            ("--", "-------"),
        ] {
            let p = phrase(what, false);
            for data in [text.as_bytes().to_vec(), wide(text), old(text)] {
                let whole = count(&p, &data, &[]);
                assert!(whole > 0);
                let naive = text.to_lowercase().matches(what).count() as u64;
                assert_eq!(whole, naive, "{what}");
                for a in 0..=data.len() {
                    for b in a..=data.len() {
                        assert_eq!(count(&p, &data, &[a, b]), whole, "{what} {a} {b}");
                    }
                }
                let single: Vec<usize> = (1..data.len()).collect();
                assert_eq!(count(&p, &data, &single), whole, "{what}, byte by byte");
            }
        }
    }
    #[test]
    fn masks() {
        let takes = |mask: &str, path: &str| Mask::new(mask).takes(path);
        assert!(takes("", "a/b.txt") && takes("*.*", "a/README") && takes("*.md;*.TXT", "a/b.txt"));
        assert!(!takes("*.md", "a/b.txt") && !takes("*.txt | b*", "a/b.txt") && takes("*.txt | c*", "a/b.txt"));
        assert!(takes("a\\*.txt", "a/b.txt") && !takes("c\\*.txt", "a/b.txt"));
    }
    #[test]
    fn lines() {
        let text = "one\r\ntwo\tслово і Слово\r\n\r\nслово";
        for data in [text.as_bytes().to_vec(), wide(text), old(text)] {
            let have = lines_with(&phrase("слово", false), &data);
            let want = [
                Line { number: 2, text: "two слово і Слово".into(), marks: vec![(4, 5), (12, 5)] },
                Line { number: 4, text: "слово".into(), marks: vec![(0, 5)] },
            ];
            assert_eq!(have, want);
        }
        let long = format!("{}слово{}", "я".repeat(1000), "ю".repeat(1000));
        for data in [long.as_bytes().to_vec(), wide(&long), old(&long)] {
            let have = lines_with(&phrase("слово", false), &data);
            assert_eq!(have.len(), 1);
            let (at, n) = have[0].marks[0];
            let units: Vec<u16> = have[0].text.encode_utf16().collect();
            assert_eq!(String::from_utf16_lossy(&units[at as usize..(at + n) as usize]), "слово");
            assert!(!have[0].text.contains('\u{fffd}') && units.len() < 400, "{}", have[0].text);
        }
    }
}
