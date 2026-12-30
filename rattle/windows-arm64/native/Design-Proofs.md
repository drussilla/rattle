# Checking proofs on Windows ARM64

Status: built, on 2026-12-29. [What was checked](#what-was-checked) is below. Linux stays as it is.

## Intent

[`rattle.exe`](Design-Command.md) compiles on Windows, but refuses every step that
checks proofs. Someone who writes Rattle on Windows should be able to check a crate's
contracts and proofs there too, with the same answer as on Linux.

## What a proof says here

Upstream's logic states a contract for `x86_64-linux`: its verdict fixes that target,
its system calls are Linux's, and its theorem about machine code is about x86-64. So a
proof that is checked on Windows is **the same proof about the same Linux program**. It says
nothing of an `.exe` that `rattle.exe` makes:

- The Windows files of `os` and `std` have no contracts.
- No theorem covers the ARM64 back end.

For a crate that only computes, both builds come from the same source. The proof is then
good evidence for the `.exe` too, but not a guarantee, and the tools don't call it one.

## Goals

- **`rattle-prove.exe`**, with upstream's `logic`, `contracts`, `theorem`, `typing` and
  `verdict`, and the steps that those read from. AnTT runs inside it, as on Linux.
- **`Prove.ps1`** checks a crate with its `specs` and `proofs`, and first what is below it.
- It accepts what upstream's accepts, and refuses a wrong proof, a hole and a false contract.

## Not goals

- A verdict on an `.exe`, or a program for Linux. `verdict` writes a sentence that says what was checked, or
  MIR with `--mir`.
- A model of Windows, or contracts for the Windows files of the library.
- Foreign code in an `.exe` in general: only `extern "Rust"` imports work there. A proof of a program that calls C is fine.
- AnTT without Rust. AnTT is a Rust program on Linux too.

## What would make it a failure

- **A wrong proof that is accepted,** or a message that claims more than was checked.
- A change to what Linux builds. Outside `windows-arm64`, only AnTT's code for Windows may change.
- `SelfBuild.ps1` or `rattle.exe` needing Rust.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| **A** | **Check upstream's proofs, about Linux** | **No new trust in the logic. Says nothing certain of an `.exe`** |
| B | A, and a verdict for an `.exe` whose MIR makes no system call | Covers few programs, since printing is a system call. The back end is trusted |
| C | A model of Windows, contracts for its library, and a theorem for ARM64 | The only one that verifies an `.exe`. Upstream's counterparts are most of its repository |

A comes first in each of them, so it is what this builds.

**One program or two**

| | Approach | Trade-off |
|---|---|---|
| 1 | Proof steps in `rattle.exe`, with a choice of target | One program. It then needs AnTT, and so Rust, and the files of two targets can be mixed up |
| **2** | **`rattle-prove.exe` beside it** | **Two programs. `rattle.exe` stays free of Rust, and each refuses the other's files** |

## How it is made

```
antt, compiler/antt-facade ── cargo ── antt.dll
compiler/proving, cli, driver ── rattle.exe ── rattle-prove.exe, which imports antt.dll
```

- **The boundary** is upstream's: `rattle shims` writes a Rust function for each import of
  `compiler/antt`. On Linux, those are linked into an image. Here they are the exports of a
  DLL with the crate's name.
- **The back end** learns such an import. The crate's MIR has a constant for each one
  (`foreign::Crossing`), with its symbol and its signature. A call goes through the import table,
  as one of Windows's own does, since the two conventions agree for words. What differs is that
  C leaves the rest of a register undefined after a short result, so that is cleared. Any other
  signature is refused by name.
- **The driver** is upstream's, unedited, so it takes `x86_64-linux` as its target, with
  upstream's library and its proofs.
- **The logic's hashes,** which the prover has built in, are computed as in `bootstrap/steps.sh`.
- **AnTT's limits.** Its port to Windows counts on 1 GiB of address space, which leaves a session too
  little room for the logic, and one thread. `antt.exe` keeps that, since Stage 0 runs many of them at once. The
  DLL's copy of the facade asks for the size that AnTT has on Linux, and says itself how many threads have room, by the
  memory that Windows has left.
- **Folders that stay.** AnTT refuses a check if a folder that it reads was replaced meanwhile. On Linux it
  compares inodes, and its port had no answer, so it always refused. Now it holds the folder open in a way that keeps
  Windows from renaming or deleting it. This is in `antt/crates/antt-elab/src/session/below.rs`, and Linux compiles what it did.
- **Threads that Rust didn't start.** mimalloc 3, which antt allocates with, gives a thread its heap at its first allocation on
  Windows, and its `mi_realloc` reads that heap without a check. A thread of Rattle's that first grew a block made by another
  one crashed there. [allocator.rs](prove/allocator.rs) decides that case itself, and has a test that crashed before.
- **Long command lines.** Windows allows 32 KiB, and `core` has more files than fit. So `@FILE` stands for the words in a file.
- **A verdict's file.** Upstream's verdict writes an executable for Linux, whose code generator isn't in this program. MIR
  can't hold the machine code of an `asm fn`, so a verdict here writes [a sentence](prove/outcome.rt) unless it is
  asked for MIR. It first refuses all that upstream's would: two paths with one id, and an `asm fn` without machine code.
- **Foreign code.** For a program that calls C or Rust, upstream's verdict takes the contracts of those functions as axioms,
  and lists them. It wants an image, which is the foreign code as linked for Linux. But what it proves never reads that:
  the image is for the executable, which isn't made here. So here `--axiom PATH` alone asks for such a verdict, and `--image` is
  refused. The verdict still makes upstream's adapters, since no function may have the id of one. What only an image shows
  isn't checked: that each function is there, under its name. As under Bazel, the axioms have to name each crate that has
  foreign code. Such a verdict refuses `core`'s pointers to C functions, so `Prove.ps1` proves `core` again with `--sliced`,
  and the verdict takes only what the program needs of it.
- **Stale files.** Upstream warns that AnTT trusts its caches. So `Prove.ps1` keys each folder of
  results by a hash of all that went into it, and never reuses part of one.

## What was checked

On a machine with 16 GB that other programs shared, on 2026-12-29:

- The logic is accepted, and all seven crates of the library are proved. Upstream leaves some of their modules unproved, and
  `Prove.ps1` lists those.
- `core` took 486 s with one thread and committed up to 9.9 GB. `std` took 421 s, and up to 9.8 GB. With two
  threads, `core` was stopped by hand when memory got short, so whether it fits is open. Windows has to be free to grow its page file.
- All that upstream proves of `tests/programs` is proved: 166 crates, of which 119 are programs with a verdict and 47 are
  libraries. With two at once that took 40 minutes, and each verdict up to 4.5 GB. Upstream has no proof of
  three more: `destructors/chain`, `destructors/late` and `orders/scalars`.
- One of those programs is `assuming`, which calls C and Rust, so its verdict has six axioms. `forged` and `rust/handles`
  in `tests/ffi` have such a verdict too.
- [TestProve.ps1](../TestProve.ps1) changes [sift](tests/prove/sift), a small crate, in seven ways, and each is refused in the
  step and for the reason that it should be: wrong code, a false contract, a panic, a wrong invariant, a hole, an axiom
  and a type error. With `-Whole`, so are a `cat` that returns the wrong status, a verdict that lacks one
  crate's theorem, machine code that gives another register, and machine code for a body with effects. A wrong program
  among others is found, and the others still get their verdicts. A foreign function that no axiom allows is refused.
- [ProveVariants.ps1](../ProveVariants.ps1) runs upstream's `tests/programs/variants.sh`, which edits its programs in ways that have to
  fail, each for a reason that it gives, and in harmless ways that still have to prove. All 406 cases of 45 programs came
  out as it says: 290 were refused and 116 proved. That took 66 minutes with two at once, and by themselves 9 more for `guard`,
  which proves `std` again, and 15 for `assuming`, which proves `core`. The script edits a copy of upstream's: it takes the
  library's results from `Prove.ps1`, copies less, uses fewer threads and gives `assuming` no image. `TestProve.ps1 -Whole`
  checks that it reports a case that isn't so.

**Not checked here:** the compiler's own proofs. Of `variants.sh`, three runs of a changed `cp`, which is a program for Linux.
`library_variants.sh` and `cells` have more, which upstream's own test
doesn't run either. Three programs with AVX-512 have a second build without it (`avx512.v3`, `avx512_copies.v3` and `floats.v3`),
whose verdicts were not made. No program was run on Linux.

## Order of work

1. `antt.dll`, and a back end that calls it. A small program with its own DLL tests each kind
   of argument and result.
2. `rattle-prove.exe`, and its `logic` step.
3. The library's contracts and theorems, as far as this machine's memory allows.
4. `Prove.ps1`, with a crate of its own, and wrong versions of it that have to fail.
5. All other checks, the documents, and a diff that shows no change to what Linux builds.
