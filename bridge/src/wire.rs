//! What the plugin and this program say to each other, through the two standard pipes. A message is its size (4 bytes, without these five), its kind
//! (1 byte) and what belongs to it. Numbers are little endian, text is UTF-16 with the number of its units (4 bytes) in front, as Windows has it.
use std::ffi::{OsStr, OsString};
use std::io::{self, Read, Write};
use std::os::windows::ffi::{OsStrExt, OsStringExt};
use std::path::PathBuf;
use std::sync::Mutex;

/// From the plugin.
pub mod ask {
    pub const OPEN: u8 = 1;
    pub const EXTRACT: u8 = 2;
    pub const TEST: u8 = 3;
    pub const ADD: u8 = 4;
    pub const DELETE: u8 = 5;
    /// For what is going on. Has no answer of its own.
    pub const CANCEL: u8 = 6;
    pub const HELLO: u8 = 7;
    pub const FIND: u8 = 8;
    pub const SHOW: u8 = 9;
}
/// To the plugin. Every request ends with `ERROR` or `DONE`.
pub mod tell {
    pub const ERROR: u8 = 1;
    pub const ENTRIES: u8 = 2;
    pub const DONE: u8 = 3;
    pub const PROGRESS: u8 = 4;
    /// A file that has the phrase, and how many times.
    pub const FOUND: u8 = 5;
    /// Lines of a file that have it.
    pub const LINES: u8 = 6;
}
/// No message is larger. The longest one names all files that go into an archive.
const MOST: usize = 1 << 30;

pub struct Message {
    pub kind: u8,
    data: Vec<u8>,
    at: usize,
}
impl Message {
    /// Nothing if the plugin is gone.
    pub fn read(from: &mut impl Read) -> Option<Self> {
        let mut head = [0; 5];
        from.read_exact(&mut head).ok()?;
        let size = u32::from_le_bytes(head[..4].try_into().unwrap()) as usize;
        if size > MOST {
            return None;
        }
        let mut data = vec![0; size];
        from.read_exact(&mut data).ok()?;
        Some(Self { kind: head[4], data, at: 0 })
    }
    fn take(&mut self, n: usize) -> io::Result<&[u8]> {
        let end = self.at.checked_add(n).filter(|&e| e <= self.data.len()).ok_or(io::ErrorKind::InvalidData)?;
        let part = &self.data[self.at..end];
        self.at = end;
        Ok(part)
    }
    pub fn number(&mut self) -> io::Result<u32> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    fn wide(&mut self) -> io::Result<OsString> {
        let n = self.number()? as usize;
        let units: Vec<u16> = self.take(n * 2)?.chunks_exact(2).map(|x| u16::from_le_bytes([x[0], x[1]])).collect();
        Ok(OsString::from_wide(&units))
    }
    pub fn path(&mut self) -> io::Result<PathBuf> {
        self.wide().map(PathBuf::from)
    }
    pub fn text(&mut self) -> io::Result<String> {
        self.wide().map(|s| s.to_string_lossy().into_owned())
    }
}

#[derive(Default)]
pub struct Reply(Vec<u8>);
impl Reply {
    pub fn number(mut self, x: u32) -> Self {
        self.0.extend(x.to_le_bytes());
        self
    }
    pub fn long(mut self, x: u64) -> Self {
        self.0.extend(x.to_le_bytes());
        self
    }
    pub fn text(mut self, s: impl AsRef<OsStr>) -> Self {
        let at = self.0.len();
        self.0.extend([0; 4]);
        s.as_ref().encode_wide().for_each(|x| self.0.extend(x.to_le_bytes()));
        let units = ((self.0.len() - at - 4) / 2) as u32;
        self.0[at..at + 4].copy_from_slice(&units.to_le_bytes());
        self
    }
    pub fn len(&self) -> usize {
        self.0.len()
    }
    /// Whether anybody listens.
    pub fn send(self, kind: u8) -> bool {
        static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());
        let _turn = ONE_AT_A_TIME.lock();
        let mut all = Vec::with_capacity(self.0.len() + 5);
        all.extend((self.0.len() as u32).to_le_bytes());
        all.push(kind);
        all.extend(self.0);
        let mut out = io::stdout().lock();
        out.write_all(&all).and_then(|()| out.flush()).is_ok()
    }
}
