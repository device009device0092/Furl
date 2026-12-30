//! furl-bridge: the engine of Furl for the plugin of Total Commander, in a process of its own. So a 32-bit Total Commander can use it as well, its memory
//! comes back when the archive is closed, and whatever goes wrong in here does not take the file manager along.
//!
//! The plugin starts one for every archive that it opens, sends requests (`wire.rs`) one after the other, and closes the pipe in the end.
use std::io::stdin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::channel;
use std::sync::{Arc, Mutex};
use std::time::Instant;

use furl_engine::{Errc, Error, Progress, StopToken};
use wire::{Message, Reply, ask, tell};

mod change;
mod find;
mod session;
mod wire;

furl_engine::checks_processor!();

/// What the plugin gets as the number of an error. They must stay as they are: `Bridge.pas` has the same.
fn number_of(code: Errc) -> u32 {
    match code {
        Errc::Cancelled => 1,
        Errc::NotFound => 2,
        Errc::AccessDenied => 3,
        Errc::AlreadyExists => 4,
        Errc::DiskFull => 5,
        Errc::Io => 6,
        Errc::NotAnArchive => 7,
        Errc::UnsupportedVersion => 8,
        Errc::Corrupt => 9,
        Errc::PasswordRequired => 10,
        Errc::WrongPassword => 11,
        Errc::OutOfMemory => 12,
        Errc::InvalidArgument => 13,
        Errc::Unsupported => 14,
    }
}
/// The archive is there and has no password, but somebody wants one for what comes in.
pub const NOT_ENCRYPTED: u32 = 100;
/// It was done, but some files were left out. The text names them.
pub const LEFT_OUT: u32 = 101;

pub struct Trouble {
    pub number: u32,
    pub text: String,
}
impl From<Error> for Trouble {
    fn from(e: Error) -> Self {
        Self { number: number_of(e.code), text: e.to_string() }
    }
}
impl From<Errc> for Trouble {
    fn from(code: Errc) -> Self {
        Error::from(code).into()
    }
}
impl From<std::io::Error> for Trouble {
    fn from(e: std::io::Error) -> Self {
        use std::io::ErrorKind as Kind;
        let code = match e.kind() {
            Kind::NotFound => Errc::NotFound,
            Kind::PermissionDenied => Errc::AccessDenied,
            Kind::StorageFull => Errc::DiskFull,
            Kind::InvalidData => Errc::InvalidArgument,
            _ => Errc::Io,
        };
        Self { number: number_of(code), text: e.to_string() }
    }
}
/// What is done, and a text for people, which may be empty.
pub type Outcome = Result<String, Trouble>;

/// Tells the plugin how far a job is, some twenty times a second. That is also when it notices that nobody listens any more.
pub fn watch<R>(stop: &StopToken, run: impl FnOnce(&(dyn Fn(&Progress) + Sync)) -> R) -> R {
    let (begin, last) = (Instant::now(), AtomicU64::new(0));
    furl_engine::stay_awake(true); // the PC does not go to sleep in the middle of a job
    let done = run(&|p: &Progress| {
        let now = begin.elapsed().as_millis() as u64;
        if now < last.load(Ordering::Relaxed) + 50 {
            return;
        }
        last.store(now, Ordering::Relaxed);
        if !Reply::default().long(p.bytes_done).long(p.bytes_total).text(&p.current).send(tell::PROGRESS) {
            stop.stop();
        }
    });
    furl_engine::stay_awake(false);
    done
}

fn main() {
    furl_engine::load_nothing_from_current_folder();
    // A thread of its own listens, because "cancel" comes while something else is being done.
    let current = Arc::new(Mutex::new(StopToken::new()));
    let (to, requests) = channel::<(Message, StopToken)>();
    let listener = current.clone();
    std::thread::spawn(move || {
        let mut input = stdin().lock();
        while let Some(m) = Message::read(&mut input) {
            if m.kind == ask::CANCEL {
                listener.lock().unwrap().stop();
                continue;
            }
            let stop = StopToken::new();
            *listener.lock().unwrap() = stop.clone();
            if to.send((m, stop)).is_err() {
                return;
            }
        }
        listener.lock().unwrap().stop(); // nobody is there any more: what is going on clears up and ends
    });

    let mut session = None;
    for (mut m, stop) in requests {
        let outcome = match m.kind {
            ask::HELLO => Ok(format!("Furl {}", furl_engine::VERSION)),
            ask::OPEN => {
                session = None;
                session::Session::open(&mut m, &stop).map(|s| {
                    let flaw = s.flaw();
                    session = Some(s);
                    flaw
                })
            }
            ask::EXTRACT | ask::TEST | ask::FIND | ask::SHOW => match &mut session {
                Some(s) if m.kind == ask::EXTRACT => s.extract(&mut m, &stop),
                Some(s) if m.kind == ask::TEST => s.test(&mut m, &stop),
                Some(s) if m.kind == ask::FIND => find::find(s.archive(), &mut m, &stop),
                Some(s) => find::show(s.archive(), &mut m),
                None => Err(Errc::InvalidArgument.into()),
            },
            ask::ADD => change::add(&mut m, &stop),
            ask::DELETE => change::delete(&mut m, &stop),
            _ => Err(Errc::InvalidArgument.into()),
        };
        let heard = match outcome {
            Ok(text) => Reply::default().text(text).send(tell::DONE),
            Err(e) => Reply::default().number(e.number).text(e.text).send(tell::ERROR),
        };
        if !heard {
            break;
        }
    }
    drop(session); // its folder for files that were made in advance goes
}
