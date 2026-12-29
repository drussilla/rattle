//! How many threads antt may use, by its own rules (`Threads` in antt-elab), and by the memory that Windows says is
//! left. antt's version reads `/proc`, and finds no room here for more than one thread.

use std::sync::atomic::AtomicU64;
use std::sync::atomic::Ordering::SeqCst;
use std::time::Instant;

use antt_elab::session::Places;

const TAKEN: u64 = u64::MAX / 2;
/// Milliseconds, after which a free place counts as idle and memory is looked at again.
const A_WHILE: u64 = 20;
/// How much memory one more walk through a module, and one more helper in a long proof, may come to hold.
const A_WALK: u64 = 256 << 20;
const A_BODY: u64 = 1 << 30;

pub struct Jobs {
    /// Of each place: since when it is free, or `TAKEN`.
    free_since: Vec<AtomicU64>,
    /// When one was last wanted in vain.
    wanted: AtomicU64,
    began: Instant,
    /// When memory was last looked at, and what was left.
    looked: AtomicU64,
    left: AtomicU64,
}

impl Jobs {
    pub fn new(count: usize) -> Jobs {
        Jobs {
            free_since: (0..count.max(1)).map(|_| AtomicU64::new(0)).collect(),
            wanted: AtomicU64::new(0),
            began: Instant::now(),
            looked: AtomicU64::new(0),
            left: AtomicU64::new(memory_left()),
        }
    }

    fn now(&self) -> u64 {
        self.began.elapsed().as_millis() as u64 + A_WHILE
    }

    fn left(&self) -> u64 {
        let (then, now) = (self.looked.load(SeqCst), self.now());
        if then + A_WHILE <= now && self.looked.compare_exchange(then, now, SeqCst, SeqCst).is_ok() {
            self.left.store(memory_left(), SeqCst);
        }
        self.left.load(SeqCst)
    }
}

impl Places for Jobs {
    fn jobs(&self) -> usize {
        self.free_since.len()
    }

    fn one_is_idle(&self) -> bool {
        let now = self.now();
        self.free_since.iter().any(|it| it.load(SeqCst) + A_WHILE <= now) && !self.one_is_wanted()
    }

    fn one_is_wanted(&self) -> bool {
        self.left() < A_BODY || self.now() < self.wanted.load(SeqCst) + A_WHILE
    }

    fn have_room_beside(&self, walks: usize) -> bool {
        self.left() / (walks as u64 + 1) >= A_WALK
    }

    fn room_for(&self, most: usize) -> usize {
        (self.left() / A_WALK).saturating_sub(1).min(most as u64) as usize
    }

    fn have_room_to_fetch(&self) -> bool {
        self.left() >= A_WALK
    }

    fn take(&self) -> Option<usize> {
        let if_free = |since: u64| (since < TAKEN).then_some(TAKEN);
        let place = self.free_since.iter().position(|it| it.try_update(SeqCst, SeqCst, if_free).is_ok());
        if place.is_none() {
            self.wanted.store(self.now(), SeqCst);
        }
        place
    }

    fn give_back(&self, place: usize) {
        self.free_since[place].store(self.now(), SeqCst);
    }
}

#[repr(C)]
struct MemoryStatus {
    length: u32,
    load: u32,
    physical: u64,
    physical_left: u64,
    commit: u64,
    commit_left: u64,
    addresses: u64,
    addresses_left: u64,
    extended_left: u64,
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn GlobalMemoryStatusEx(status: *mut MemoryStatus) -> i32;
}

/// In bytes, so that a tenth of the machine's memory stays free. If Windows doesn't say, there is room for one thread.
fn memory_left() -> u64 {
    let length = size_of::<MemoryStatus>() as u32;
    let mut status = MemoryStatus {
        length,
        load: 0,
        physical: 0,
        physical_left: 0,
        commit: 0,
        commit_left: 0,
        addresses: 0,
        addresses_left: 0,
        extended_left: 0,
    };
    // SAFETY: Windows writes only the struct, whose length it is given.
    if unsafe { GlobalMemoryStatusEx(&mut status) } == 0 {
        return 0;
    }
    status.physical_left.min(status.commit_left).saturating_sub(status.physical / 10)
}
