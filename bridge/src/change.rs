//! Making archives and changing them.
use std::collections::{HashMap, HashSet};
use std::fs;
use std::os::windows::fs::MetadataExt;
use std::path::{Path, PathBuf};

use furl_engine::{CreateOptions, Entry, Errc, Error, Input, Level, Stats, StopToken, UpdateRequest};

use crate::session::{Scratch, is_quiet, make_writable, open};
use crate::wire::Message;
use crate::{LEFT_OUT, NOT_ENCRYPTED, Outcome, Trouble, watch};

const MOVE: u32 = 1;
const ENCRYPT: u32 = 2;
const WITH_PATHS: u32 = 4;
const REPARSE_POINT: u32 = 0x400;

/// One of the names that Total Commander has given.
struct Given {
    source: PathBuf,
    /// Below the folder that is open, with `/`.
    name: String,
    folder: bool,
}

/// What is in a folder, as names below `name`. Nothing if there are links in it: Total Commander and the engine follow them in their own ways.
fn everything_in(folder: &Path, name: &str, all: &mut HashSet<String>) -> Option<()> {
    for e in fs::read_dir(folder).ok()? {
        let e = e.ok()?;
        let m = e.metadata().ok()?;
        if m.file_attributes() & REPARSE_POINT != 0 {
            return None;
        }
        let name = format!("{name}/{}", e.file_name().to_str()?);
        if m.is_dir() {
            everything_in(&e.path(), &name, all)?;
        }
        all.insert(name);
    }
    Some(())
}

/// Total Commander names every file and folder. If that is all there is in a folder, the engine gets the folder, with its date and attributes; else only
/// what was named goes in, as somebody may have chosen that.
fn inputs(given: &[Given], below: &str, empty: &Path) -> Vec<Input> {
    let in_archive = |name: &str| if below.is_empty() { name.to_string() } else { format!("{below}/{name}") };
    let input = |g: &Given| Input { source: g.source.clone(), archive_path: in_archive(&g.name) };
    let names: HashSet<&str> = given.iter().map(|g| &g.name[..]).collect();
    let folders: HashSet<&str> = given.iter().filter(|g| g.folder).map(|g| &g.name[..]).collect();
    let mut has_something: HashSet<&str> = HashSet::new();
    // named files by the uppermost folder that is named as well
    let mut members: HashMap<&str, Vec<&str>> = HashMap::new();
    for name in &names {
        let above = name.match_indices('/').map(|(i, _)| &name[..i]);
        let mut top = None;
        for a in above {
            has_something.insert(a);
            if top.is_none() && folders.contains(a) {
                top = Some(a);
            }
        }
        if let Some(top) = top {
            members.entry(top).or_default().push(name);
        }
    }
    let is_top = |name: &str| !name.match_indices('/').any(|(i, _)| folders.contains(&name[..i]));
    let mut whole: HashSet<&str> = HashSet::new();
    for g in given.iter().filter(|g| g.folder && is_top(&g.name)) {
        let mut all = HashSet::new();
        let link = fs::symlink_metadata(&g.source).is_ok_and(|m| m.file_attributes() & REPARSE_POINT != 0);
        if !link && everything_in(&g.source, &g.name, &mut all).is_some() {
            let named = members.get(&g.name[..]).map_or(&[][..], |v| v);
            if named.len() == all.len() && named.iter().all(|n| all.contains(*n)) {
                whole.insert(&g.name);
            }
        }
    }
    let mut out = Vec::new();
    for g in given {
        let inside = g.name.match_indices('/').any(|(i, _)| whole.contains(&g.name[..i]));
        if inside {
            continue;
        }
        if !g.folder || whole.contains(&g.name[..]) {
            out.push(input(g));
        } else if !has_something.contains(&g.name[..]) {
            // there is something in it that nobody has named, so an empty one stands for it
            out.push(Input { source: empty.to_path_buf(), archive_path: in_archive(&g.name) });
        }
    }
    out
}

fn name_all(what: &[(PathBuf, String)]) -> String {
    const MOST: usize = 10;
    let mut text: Vec<String> = what.iter().take(MOST).map(|(p, why)| format!("{}: {why}", p.display())).collect();
    if what.len() > MOST {
        text.push(format!("... + {}", what.len() - MOST));
    }
    text.join("\n")
}

pub fn add(m: &mut Message, stop: &StopToken) -> Outcome {
    let (archive, mut password, level, flags) = (m.path()?, m.text()?, m.number()?, m.number()?);
    let (base, below) = (m.path()?, m.text()?.replace('\\', "/"));
    let below = below.trim_matches('/');
    let mut given = Vec::new();
    for _ in 0..m.number()? {
        let name = m.text()?.replace('\\', "/");
        let folder = name.ends_with('/');
        let name = name.trim_end_matches('/');
        let source = base.join(name.replace('/', "\\"));
        let name = if flags & WITH_PATHS != 0 { name } else { name.rsplit('/').next().unwrap() };
        // without paths there are no folders either
        if !name.is_empty() && (!folder || flags & WITH_PATHS != 0) {
            given.push(Given { source, name: name.to_string(), folder });
        }
    }
    let scratch = Scratch::new(&std::env::temp_dir())?;
    let empty = scratch.0.join("empty"); // the other one is hidden, and that would go into the archive
    fs::create_dir(&empty)?;
    let inputs = inputs(&given, below, &empty);
    let there = archive.exists();
    if there && !open(&archive, &password, stop)?.info().encrypted {
        if flags & ENCRYPT != 0 {
            return Err(Trouble { number: NOT_ENCRYPTED, text: String::new() });
        }
        // The plugin may remember one from an archive of that name that has been replaced since. Nobody has asked for it now, and the engine refuses it.
        password.clear();
    }
    // nothing but Furl's own archives has the level Ultra
    let most = if furl_engine::format_of(&archive).is_none_or(|f| f.is_own()) { 4 } else { 3 };
    let options = CreateOptions {
        level: Level::ALL[(level as usize).min(most)],
        password: password.clone(),
        only_new: true, // not in the place of one that has come into being in the meantime
        ..Default::default()
    };
    let stats = watch(stop, |p| match there {
        true => {
            let request = UpdateRequest { add: inputs, ..Default::default() };
            furl_engine::update(&archive, &request, &options, Some(p), stop)
        }
        false => furl_engine::create(&archive, &inputs, &options, Some(p), stop),
    })?;
    let left_out: Vec<_> = stats.skipped.iter().map(|s| (s.path.clone(), s.reason.to_string())).collect();
    if !left_out.is_empty() {
        return Err(Trouble { number: LEFT_OUT, text: name_all(&left_out) });
    }
    if flags & MOVE != 0 {
        take_away(&given, below, &stats, &archive, &password, stop)?;
    }
    Ok(String::new())
}

/// After "move to archive": the originals go, but only those that are certainly in there. The archive is read once more for that, from the first byte to
/// the last, and every file has to be as it was when it was packed.
fn take_away(
    given: &[Given],
    below: &str,
    stats: &Stats,
    archive: &Path,
    password: &str,
    stop: &StopToken,
) -> Result<(), Trouble> {
    let made = if stats.archive.as_os_str().is_empty() { archive } else { &stats.archive };
    let made = open(made, password, stop)?;
    // it also comes back without an error when only some files are damaged
    if let Some(bad) = watch(stop, |p| made.test(Some(p), stop))?.skipped.into_iter().next() {
        return Err(bad.reason.into());
    }
    let entries: HashMap<String, &Entry> =
        made.entries().iter().filter(|e| !e.is_folder()).map(|e| (e.path.to_lowercase(), e)).collect();
    // other kinds of archives only have whole seconds, ZIP files two of them
    let apart = if made.info().format.is_own() { 0 } else { 20_000_000 };
    let mut stay = Vec::new();
    for g in given.iter().filter(|g| !g.folder) {
        let name = if below.is_empty() { g.name.clone() } else { format!("{below}/{}", g.name) };
        let same = fs::metadata(&g.source).is_ok_and(|m| {
            let e = entries.get(&name.to_lowercase());
            e.is_some_and(|e| e.size == m.file_size() && e.modified.abs_diff(m.last_write_time()) <= apart)
        });
        if !same || !is_quiet(&g.source) {
            stay.push((g.source.clone(), "changed or in use".to_string()));
            continue;
        }
        make_writable(&g.source);
        if let Err(e) = fs::remove_file(&g.source) {
            stay.push((g.source.clone(), e.to_string()));
        }
    }
    // the innermost first; one that is not empty stays, and that is right
    let mut folders: Vec<&Given> = given.iter().filter(|g| g.folder).collect();
    folders.sort_by_key(|g| std::cmp::Reverse(g.name.len()));
    for g in folders {
        _ = fs::remove_dir(&g.source);
    }
    if stay.is_empty() { Ok(()) } else { Err(Trouble { number: LEFT_OUT, text: name_all(&stay) }) }
}

pub fn delete(m: &mut Message, stop: &StopToken) -> Outcome {
    let (archive, password) = (m.path()?, m.text()?);
    let mut names = Vec::new();
    for _ in 0..m.number()? {
        // a folder comes as "folder\*.*"
        let given = m.text()?.replace('\\', "/");
        let name = given.strip_suffix("*.*").filter(|n| n.ends_with('/')).unwrap_or(&given);
        let (folder, name) = (name.ends_with('/'), name.trim_end_matches('/').to_string());
        if !name.is_empty() {
            names.push((name, folder));
        }
    }
    // An archive can have a file and a folder of the same name. For the engine "notes/" is always the folder.
    let remove = {
        let old = open(&archive, &password, stop)?;
        let (mut files, mut folders) = (HashMap::new(), HashMap::new());
        for e in old.entries() {
            let above = e.path.match_indices('/').map(|(i, _)| &e.path[..i]);
            above.for_each(|a| _ = folders.insert(a.to_lowercase(), a));
            let all = if e.is_folder() { &mut folders } else { &mut files };
            all.insert(e.path.to_lowercase(), &e.path[..]);
        }
        let exact: HashSet<&str> = old.entries().iter().filter(|e| !e.is_folder()).map(|e| &e.path[..]).collect();
        let file = |n: &str| {
            if exact.contains(n) { Some(n.to_string()) } else { files.get(&n.to_lowercase()).map(|x| x.to_string()) }
        };
        let inside = |n: &str| folders.get(&n.to_lowercase()).map(|x| format!("{x}/"));
        let find = |(n, folder): (String, bool)| {
            let found = if folder { inside(&n).or_else(|| file(&n)) } else { file(&n).or_else(|| inside(&n)) };
            found.ok_or_else(|| Error::new(Errc::NotFound, "", &n))
        };
        names.into_iter().map(find).collect::<Result<Vec<String>, Error>>()?
    };
    if remove.is_empty() {
        return Err(Errc::NotFound.into());
    }
    let options = CreateOptions { password, ..Default::default() };
    let request = UpdateRequest { remove, ..Default::default() };
    watch(stop, |p| furl_engine::update(&archive, &request, &options, Some(p), stop))?;
    Ok(String::new())
}
