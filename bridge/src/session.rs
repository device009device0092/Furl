//! An open archive: what is in it, and its files one by one, as Total Commander wants them.
//!
//! It asks for every single file, but whoever unpacks a file from the middle of a block has unpacked the block. So files are made in batches: the one that is
//! wanted and those behind it in the list. The first one comes alone, as somebody may only want to look at it; then there are more and more of them, as long as
//! enough turn out to be wanted. They wait in a hidden folder beside the first one, on the same disk, and only have to be renamed when their turn comes.
use std::collections::{HashMap, HashSet};
use std::fs;
use std::os::windows::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

use furl_engine::{Archive, Entry, Errc, Error, ExtractOptions, StopToken};
use windows_sys::Win32::Storage::FileSystem::{FILE_ATTRIBUTE_HIDDEN, SetFileAttributesW};

use crate::wire::{Message, Reply, tell};
use crate::{Outcome, Trouble, watch};

/// Of files in a batch from the second one on. To unpack so few of them hardly takes longer than to unpack one, if they are small.
const FEWEST_FILES: usize = 32;
const MOST_FILES: usize = 4096;
/// What the others in a batch may have together, for each file that it may have.
const BYTES_FOR_ONE: u64 = 128 << 10;
/// Archives of other kinds are mostly read from the beginning for every batch: so there are few and large ones.
const FEWEST_OF_OTHERS: usize = 1024;
const BYTES_OF_OTHERS: u64 = 1 << 30;
/// `Archive::read` makes files of this size in memory when a damaged archive is tested.
const MOST_IN_MEMORY: u64 = 512 << 20;

/// Furl's own archives, and others that somebody has given to the plugin by their extension. But what is called ".furl" has to be one.
pub fn open(path: &Path, password: &str, stop: &StopToken) -> Result<Box<dyn Archive>, Trouble> {
    let archive = furl_engine::open(path, password, stop)?;
    let named_furl = path.extension().is_some_and(|e| e.eq_ignore_ascii_case("furl"));
    if named_furl && !archive.info().format.is_own() {
        return Err(Error::new(Errc::NotAnArchive, "", path).into());
    }
    Ok(archive)
}

/// A folder that nobody else has, and that goes with everything in it.
pub struct Scratch(pub PathBuf);
impl Scratch {
    pub fn new(beside: &Path) -> std::io::Result<Self> {
        for n in 0..1000 {
            let path = beside.join(format!(".furl-{}-{n}.tmp", std::process::id()));
            match fs::create_dir(&path) {
                Ok(()) => {
                    use std::os::windows::ffi::OsStrExt;
                    let name: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
                    unsafe { SetFileAttributesW(name.as_ptr(), FILE_ATTRIBUTE_HIDDEN) };
                    return Ok(Self(path));
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(e),
            }
        }
        Err(std::io::ErrorKind::AlreadyExists.into())
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        _ = clear(&self.0);
    }
}
/// Files that are marked as "read only" would stay otherwise.
fn clear(folder: &Path) -> std::io::Result<()> {
    if fs::remove_dir_all(folder).is_ok() {
        return Ok(());
    }
    for e in fs::read_dir(folder)?.flatten() {
        match e.file_type() {
            Ok(t) if t.is_dir() => _ = clear(&e.path()),
            _ => {
                make_writable(&e.path());
                _ = fs::remove_file(e.path());
            }
        }
    }
    fs::remove_dir(folder)
}
#[expect(clippy::permissions_set_readonly_false)] // on Windows that means what it says
pub fn make_writable(file: &Path) {
    if let Ok(m) = fs::symlink_metadata(file)
        && m.permissions().readonly()
    {
        let mut p = m.permissions();
        p.set_readonly(false);
        _ = fs::set_permissions(file, p);
    }
}

enum Tested {
    Good,
    /// All but these, by their names in the archive.
    But(HashMap<String, Error>),
    /// Something is wrong, but not which files.
    Bad,
}

pub struct Session {
    archive: Box<dyn Archive>,
    /// Files that are there before anybody has asked for them.
    waiting: HashMap<u32, PathBuf>,
    scratch: Option<Scratch>,
    /// Where the last file went: that folder is there.
    folder: PathBuf,
    /// How many files the current batch had, how many of them somebody wanted, and how many the next one may have.
    batch: usize,
    wanted: usize,
    most: usize,
    /// Files that cannot be read.
    bad: HashMap<u32, Trouble>,
    /// A whole batch has failed: then every file is made by itself, so that the right ones are to blame.
    careful: bool,
    /// What a test of everything has found.
    tested: Option<Tested>,
}

impl Session {
    pub fn open(m: &mut Message, stop: &StopToken) -> Result<Self, Trouble> {
        let (path, password) = (m.path()?, m.text()?);
        let archive = open(&path, &password, stop)?;
        for part in archive.entries().chunks(4096) {
            let mut r = Reply::default().number(part.len() as u32);
            for e in part {
                let attributes = e.attributes & 0xffff & !0x10 | if e.is_folder() { 0x10 } else { 0 };
                r = r.number(attributes).long(e.size).long(e.packed).long(e.modified).text(e.path.replace('/', "\\"));
            }
            debug_assert!(r.len() != 0);
            r.send(tell::ENTRIES);
        }
        let (waiting, scratch) = (HashMap::new(), None);
        Ok(Self {
            archive,
            folder: PathBuf::new(),
            waiting,
            scratch,
            batch: 0,
            wanted: 0,
            most: 1,
            bad: HashMap::new(),
            careful: false,
            tested: None,
        })
    }
    /// What people should know before they rely on what they see: that this is not the newest state of the archive, for example. Mostly nothing.
    pub fn flaw(&self) -> String {
        self.archive.info().flaw.clone()
    }
    pub fn archive(&self) -> &dyn Archive {
        &*self.archive
    }
    fn entry(&self, i: u32) -> Result<&Entry, Trouble> {
        self.archive.entries().get(i as usize).ok_or(Errc::InvalidArgument.into())
    }

    pub fn extract(&mut self, m: &mut Message, stop: &StopToken) -> Outcome {
        let (i, to) = (m.number()?, m.path()?);
        if self.entry(i)?.is_folder() {
            fs::create_dir_all(&to)?;
            return Ok(String::new());
        }
        let parent = to.parent().ok_or(Errc::InvalidArgument)?;
        if self.folder != parent {
            fs::create_dir_all(parent)?;
            self.folder = parent.to_path_buf();
        }
        if !self.waiting.contains_key(&i) && !self.bad.contains_key(&i) {
            let files = self.next_batch(i);
            let made = self.make(&files, parent, stop);
            if let Err(e) = made {
                if files.len() == 1 || e.number == 1 {
                    return Err(e);
                }
                self.careful = true;
                self.make(&[i], parent, stop)?;
            }
        }
        let from = match self.waiting.remove(&i) {
            Some(from) => from,
            None => return Err(self.bad.remove(&i).unwrap_or(Errc::Io.into())),
        };
        self.wanted += 1;
        self.place(&from, &to)?;
        Ok(String::new())
    }
    /// The file that is wanted, and others that probably are as well.
    fn next_batch(&mut self, i: u32) -> Vec<u32> {
        let own = self.archive.info().format.is_own();
        let fewest = if own { FEWEST_FILES } else { FEWEST_OF_OTHERS };
        self.most = match () {
            _ if self.batch == 0 || self.careful => 1,
            _ if self.wanted * 3 >= self.batch => (self.most * 4).clamp(fewest, MOST_FILES),
            _ if self.wanted * 8 >= self.batch => self.most,
            _ => (self.most / 4).max(fewest),
        };
        let entries = self.archive.entries();
        let key = |i: u32| entries[i as usize].path.to_lowercase();
        // two names that are the same for Windows would get into each other's way
        let (mut files, mut names) = (vec![i], HashSet::from([key(i)]));
        let mut left = if own { self.most as u64 * BYTES_FOR_ONE } else { BYTES_OF_OTHERS };
        for k in i + 1..entries.len() as u32 {
            let e = &entries[k as usize];
            if files.len() >= self.most || e.size > left {
                break;
            }
            if !e.is_folder() {
                if !names.insert(key(k)) {
                    break;
                }
                left -= e.size;
                files.push(k);
            }
        }
        files
    }
    /// Unpacks these files into a new folder in `beside`. Those that turn out to be damaged come to `bad`.
    fn make(&mut self, files: &[u32], beside: &Path, stop: &StopToken) -> Result<(), Trouble> {
        self.waiting.clear();
        self.scratch = None; // what nobody wanted goes
        (self.batch, self.wanted) = (files.len(), 0);
        let scratch = Scratch::new(beside)?;
        let done = watch(stop, |p| self.archive.extract(files, &scratch.0, &ExtractOptions::default(), Some(p), stop))?;
        let mut skipped: HashMap<PathBuf, Error> = done.skipped.into_iter().map(|s| (s.path, s.reason)).collect();
        for &i in files {
            let mut path = scratch.0.clone();
            path.extend(self.archive.entries()[i as usize].path.split('/'));
            if let Some(why) = skipped.remove(&path) {
                self.bad.insert(i, why.into());
                continue;
            }
            if !path.is_file() {
                // the disk does not take that name, so the engine has chosen another
                path = match files.len() {
                    1 => only_file(&scratch.0).ok_or(Errc::Io)?,
                    _ => return Err(Errc::Io.into()),
                };
            }
            self.waiting.insert(i, path);
        }
        // nobody knows which file that is about
        if let Some(why) = skipped.into_values().next() {
            self.waiting.clear();
            self.bad.clear();
            return Err(why.into());
        }
        self.scratch = Some(scratch);
        Ok(())
    }
    /// Total Commander has asked already whether a file that is there may be replaced.
    fn place(&self, from: &Path, to: &Path) -> Result<(), Trouble> {
        // hardly ever is there anything, and to look for it takes longer than all the rest
        if fs::symlink_metadata(to).is_ok() {
            if let (Ok(a), Ok(b)) = (fs::canonicalize(to), fs::canonicalize(self.archive.path()))
                && a == b
            {
                return Err(Error::new(Errc::InvalidArgument, "An archive cannot replace itself.", to).into());
            }
            make_writable(to);
        }
        let Err(e) = fs::rename(from, to) else { return Ok(()) };
        // another disk after all
        if e.kind() != std::io::ErrorKind::CrossesDevices {
            return Err(e.into());
        }
        fs::copy(from, to)?;
        make_writable(from);
        _ = fs::remove_file(from);
        Ok(())
    }

    /// The first file that is tested stands for all of them. Only if something is wrong each has to show whether it is good.
    pub fn test(&mut self, m: &mut Message, stop: &StopToken) -> Outcome {
        let i = m.number()?;
        if self.tested.is_none() {
            let entries = self.archive.entries();
            self.tested = Some(match watch(stop, |p| self.archive.test(Some(p), stop)) {
                Err(e) if e.code == Errc::Cancelled => return Err(e.into()),
                Err(_) => Tested::Bad,
                Ok(r) if r.skipped.is_empty() => Tested::Good,
                Ok(r) => {
                    let name = |p: &Path| p.to_string_lossy().replace('\\', "/");
                    let bad: HashMap<String, Error> =
                        r.skipped.into_iter().map(|s| (name(&s.path), s.reason)).collect();
                    let known = entries.iter().filter(|e| !e.is_folder() && bad.contains_key(&e.path)).count();
                    if known == bad.len() { Tested::But(bad) } else { Tested::Bad }
                }
            });
        }
        let e = self.entry(i)?;
        match &self.tested {
            _ if e.is_folder() => {}
            Some(Tested::But(bad)) => {
                if let Some(why) = bad.get(&e.path) {
                    return Err(why.clone().into());
                }
            }
            Some(Tested::Bad) if e.size > MOST_IN_MEMORY => return Err(Errc::Corrupt.into()),
            Some(Tested::Bad) => _ = self.archive.read(i, u64::MAX)?,
            _ => {}
        }
        Ok(String::new())
    }
}
fn only_file(folder: &Path) -> Option<PathBuf> {
    let e = fs::read_dir(folder).ok()?.next()?.ok()?;
    if e.file_type().ok()?.is_dir() { only_file(&e.path()) } else { Some(e.path()) }
}

/// Whether somebody else is writing to a file: it can be opened only if nobody is.
pub fn is_quiet(file: &Path) -> bool {
    const SHARE_READ: u32 = 1;
    fs::OpenOptions::new().read(true).share_mode(SHARE_READ).open(file).is_ok()
}
