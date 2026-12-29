//! antt's allocator, mimalloc, made safe for threads that Rust didn't start.
//!
//! On Windows, mimalloc 3 gives a thread its heap when the thread first allocates. `mi_realloc` reads that heap before
//! it is there, if the block needs no other place. A thread of Rust's own always allocates first. One of Rattle's may
//! begin by growing what another thread made. So that case is decided here, by mimalloc's own rule.

use std::alloc::{GlobalAlloc, Layout};

use mimalloc::MiMalloc;

unsafe extern "C" {
    safe fn mi_usable_size(block: *const std::ffi::c_void) -> usize;
}

pub struct Allocator;

// SAFETY: each block is mimalloc's.
unsafe impl GlobalAlloc for Allocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        // SAFETY: as the caller promises.
        unsafe { MiMalloc.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        // SAFETY: as the caller promises.
        unsafe { MiMalloc.alloc_zeroed(layout) }
    }

    unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
        // SAFETY: as the caller promises.
        unsafe { MiMalloc.dealloc(block, layout) }
    }

    unsafe fn realloc(&self, block: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        let room = mi_usable_size(block.cast());
        if size <= room && size >= room / 2 {
            return block;
        }
        // SAFETY: as the caller promises.
        unsafe { MiMalloc.realloc(block, layout, size) }
    }
}

#[cfg(test)]
mod tests {
    use std::ffi::c_void;
    use std::ptr::{null, null_mut};

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn CreateThread(
            security: *const c_void,
            stack: usize,
            start: unsafe extern "system" fn(*mut c_void) -> u32,
            argument: *mut c_void,
            flags: u32,
            id: *mut u32,
        ) -> *mut c_void;
        fn WaitForSingleObject(handle: *mut c_void, milliseconds: u32) -> u32;
        fn GetExitCodeThread(handle: *mut c_void, code: *mut u32) -> i32;
        fn CloseHandle(handle: *mut c_void) -> i32;
    }

    /// Reallocates the block, before this thread has allocated anything.
    unsafe extern "system" fn begin<const SIZE: usize>(block: *mut c_void) -> u32 {
        // SAFETY: the thread that made it is waiting for this one.
        let block = unsafe { &mut *block.cast::<Vec<u8>>() };
        block.reserve_exact(SIZE - block.len());
        block.shrink_to_fit();
        block.resize(SIZE, 7);
        block.iter().map(|&it| u32::from(it)).sum()
    }

    fn sum_after<const SIZE: usize>(length: usize) -> u32 {
        let mut block = Vec::with_capacity(length);
        block.resize(length, 7u8);
        let mut sum = 0;
        // SAFETY: `block` outlives the thread, which alone uses it meanwhile.
        unsafe {
            let argument = (&raw mut block).cast();
            let thread = CreateThread(null(), 0, begin::<SIZE>, argument, 0, null_mut());
            assert!(!thread.is_null());
            assert_eq!(WaitForSingleObject(thread, 60_000), 0);
            assert_ne!(GetExitCodeThread(thread, &mut sum), 0);
            CloseHandle(thread);
        }
        assert_eq!(block.len(), SIZE);
        sum
    }

    #[test]
    fn a_thread_may_begin_by_growing_a_block_in_its_place() {
        assert_eq!(sum_after::<1000>(990), 7000);
    }

    #[test]
    fn a_thread_may_begin_by_growing_a_block_that_has_to_move() {
        assert_eq!(sum_after::<1000>(10), 7000);
    }
}
