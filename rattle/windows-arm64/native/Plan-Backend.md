# ARM64 Back End Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `rattle-arm64`, a Rattle program that turns MIR into a Windows ARM64 `.exe`, replaces `mir-native` and clang in `BuildNative.ps1` and builds the compiler that builds it.

**Architecture:** A copy of upstream's quick generator keeps everything that reads and improves flat operations, and gets a new allocator, emitter and encoder. A copy of the specializer gets one more module, which says what a closed vtable or function pointer needs, so tables are constants in the file. A driver follows what `main` and the runtime's entry reach, and an image writer lays out the `.exe`.

**Tech Stack:** Rattle (no contracts, `rattle-build` checks none), PowerShell 7.4 for the scripts. Clang only in the encoder's test, `mir-native` only as the other side of tests 3 and 6 until Task 11.

**Spec:** [Design.md](Design.md), part 2.

## Global Constraints

- Work on branch `windows-arm64-support`, PR 1659. Nothing outside `windows-arm64` changes; upstream's sources are copied and edited with checked edits (`Write-Copy`, `Edit-Text`).
- Arguments `x0`–`x7`, `v0`–`v7`; results in the first registers of each kind. `x16`, `x17` belong to the emitter. `x18` is read and never written. `x29` and `v8`–`v15` are never touched.
- Atomics are `ldar`, `stlr`, `swpal`, `casal`, `ldaddal`; no `ldaxr` loops. `Barrier` has no code but `PAUSES`, which is `yield`.
- A frame over 4 KiB touches each page as it is made.
- The file has no time stamp. Equal input gives equal bytes.
- A program that reaches something that the back end lacks doesn't build, and the message names the function and the reason.
- Imports name only Windows's own DLLs.
- `mir-native` stays until Task 11. If Stage 0 can't build the back end, it stays as the seed only.
- One heavy job at a time on this machine (15.6 GB). Generated files go to `windows-arm64/build`.

## Review Focus

1. A value that lives across a call while all kept registers are taken: it has to come back unchanged. (Task 3, `pressure`)
2. A function with more than eight arguments, floats and structs mixed, called directly and through a pointer. (Task 5, `calls`)
3. A branch further than 1 MiB, or a frame larger than an immediate reaches (32 KiB, 16 MiB). (Task 3, `large`)
4. NaN, infinities and out-of-range floats as integers, and shifts by the width or more. (Task 6, `floats`; Task 3, `integers`)
5. A program that doesn't build, such as one that upcasts a `dyn`: a message and exit code 1, and no `.exe` left from before. (Task 5, `refused`)

## File Structure

| Path in `windows-arm64/native` | What it has |
|---|---|
| `Backend.ps1` | Makes the copies, with the register numbers of `flat_ir`: `New-WindowsBackend` returns crate roots and dependencies by label |
| `backend/flat/encode.rt`, `encode/*.rt` | Instructions, labels, the layout of jumps |
| `backend/flat/allocate.rt`, `allocate/*.rt` | 64 holders instead of 32 |
| `backend/flat/emit.rt`, `emit/*.rt` | Code for each flat operation |
| `backend/flat/thunks.rt` | The code behind a descriptor, made with quick's own `Lowerer` |
| `backend/specializer/closed.rt` | Members of a closed witness, requests for instances, signatures |
| `backend/tables/lib.rt`, `backend/x64_backend/lib.rt` | Small stand-ins for the two x86 crates: the slots' numbers, `Passing`, `Signatures`, `Compiled` |
| `backend/image/lib.rt` | Crate `image`: the `.exe` |
| `backend/program.rt`, `backend/data.rt` | What is reached; statics, tables, thread locals |
| `rattle-arm64.rt` | The command: `rattle-arm64 CRATE OUTPUT FILE..` |
| `tests/backend/*.rt`, `*.txt` | A program for each area, with the agreed output |
| `../TestBackend.ps1` | Tests 2 to 5 of the design |

## Decisions that the tasks share

- **Register numbers.** `flat_ir`'s copy counts words 0–31 as `x0`–`sp` and floats 32–63 as `v0`–`v31`; `ON_STACK` is 64. `XMM0` = 32, `RAX` = 0, `RDX` = 1, `RSP` = 31. The names stay, so upstream's files need no edit. The address of a result is in `x8` (`R11`), a descriptor or a code pointer in `x9` (`R10`).
- **Sets are `u64`.** Overwritten by calls: `x0`–`x15`, `v0`–`v7`, `v16`–`v28`. Kept: `x19`–`x28`. Scratch: `x16`, `x17`, `v29`–`v31`.
- **Frame**, from `sp` up: stack arguments, slots, objects, then the saved registers in pairs with `x30` first if a call returns here. An incoming stack argument is at `frame.size + saved`.
- **Routines.** `Runtime::Copy`, `Fill` and `Compare` are functions `copy`, `fill`, `compare` of `os::windows::runtime`, which call `ntdll!memmove`, `memset` and `memcmp` for long ranges. `Remainder` is `remainder`, and `DivideLong` becomes a call of `divide_long`, both in Rattle. `MapPages`, `UnmapPages`, `RemapPages`, `Spawn`, `Wait`, `Wake` are the functions of the same names. An abort loads its kind and jumps to `abort`.
- **Relocations.** `Field::Near` is a `b` or `bl`. `Field::Address(r)` is `adrp` and `add`; for a thread local it is the six instructions that find it from `x18`, and the driver fills in all of them.
- **Tables.** `Shortcut(id)` is the list of a function's slots, `Descriptors(id)` one word with the thunk's address. A vtable has its methods below its address, its parts above, as `recipes/src/format.rt` says. A part's table has only `SIZE` and `ALIGN_LOG`. `fill_slots` has no code.

---

### Task 1: The encoder

**Files:** Create `backend/flat/encode.rt`, `encode/{words,memory,floats,vectors,control,layout}.rt`, `tests/backend/encoder.rt`, `../TestBackend.ps1`, `Backend.ps1` (with `flat_ir` and an `encoder`-only crate for the test).

**Interfaces — Produces:**
- `Encoder::{new, clear, is_empty, jump(condition: u8, label), jump_if_zero(is_zero: bool, width: u8, register: u8, label), jump_from_rare(label), bind(label), is_used(label), finish() -> Option<Code>}`; `conditions` are flat_ir's numbers mapped by the caller to ARM's in `encode::control`.
- `words::{constant(out, to, u64), mov, alu(out, operator, width, to, left, right), alu_shifted, alu_immediate -> bool, logical_immediate(u64, width) -> Option<u32>, multiply, multiply_add, high, divide, shift, shift_by, extract, insert_bits, extend, count, compare…}`, `memory::{load, store, load_pair, store_pair}` with `Address { base, index, scale, offset }`, `floats::*`, `vectors::*`.

- [ ] **Step 1: Write the failing test.** `encoder.rt` calls each function with its extreme operands and prints `HEX  assembler text` for each instruction. `TestBackend.ps1 -Only encoder` puts the text in a `.s` file, assembles it with `clang -c --target=aarch64-pc-windows-msvc -march=armv8.1-a`, reads `.text` from the COFF file and compares word by word, and names the first line that differs. It includes every `logical_immediate` (5,334 patterns for 64 bits) against a check by decoding, and constants `0`, `u64::MAX`, `0xFFFF_0000_0000_1234`, `0x5555…`.
- [ ] **Step 2: Run** `./TestBackend.ps1 -Compiler build/native/start.exe -Only encoder`. Expected: the build fails, there is no `encode`.
- [ ] **Step 3: Implement.** Every instruction has four bytes, so a jump's distance is in words. `layout.rt` keeps upstream's `outline` and `routes`, and uses `b.cond`, `cbz` or `b`; a conditional jump further than 1 MiB becomes the opposite one over a `b`. More than 128 MiB is `None`.
- [ ] **Step 4: Run it again.** Expected: `encoder: N instructions agree with clang`.
- [ ] **Step 5: Commit** `Encode ARM64 instructions in Rattle`.

### Task 2: The `.exe`

**Files:** Create `backend/image/lib.rt`, `tests/backend/image.rt`.

**Interfaces — Produces:**
```rust
pub struct Image { .. }
impl Image {
    pub fn new() -> Image;
    /// Each gives a place. Sections are CODE, CONSTANTS, DATA, ZEROS and LOCALS.
    pub fn add(&mut self, section: u8, bytes: &[u8], align: u32) -> Place;
    pub fn reserve(&mut self, section: u8, size: u64, align: u32) -> Place;
    pub fn import(&mut self, library: &str, name: &str) -> Place;      // its slot in the table
    pub fn point(&mut self, at: Place, to: Place, offset: u64);        // 8 bytes, with a base relocation
    pub fn link(&mut self, at: Place, how: Link, to: Place);           // Branch, Address, Local, Slot
    pub fn write(self, entry: Place) -> Vec<u8>;
}
```

- [ ] **Step 1: Failing test.** `image.rt` builds an `.exe` by hand from encoder calls: it calls `kernel32!GetStdHandle` and `WriteFile` through the import table, reads the text's address from a pointer in DATA, stores 7 in a thread local with the template value 5, and ends with `ExitProcess(5 + 7)`. `TestBackend.ps1` runs it and wants `hello` and 12, twice the same bytes, and a time stamp of 0.
- [ ] **Step 2: Run.** Expected: no crate `image`.
- [ ] **Step 3: Implement.** PE32+, machine `0xAA64`, image base `0x1_4000_0000`, sections `.text`, `.rdata`, `.data`, `.tls`, `.reloc`, alignment 4096 and 512, `DYNAMIC_BASE | HIGH_ENTROPY_VA | NX_COMPAT | TERMINAL_SERVER_AWARE`, console subsystem 6.2, stack reserve 1 MiB. Imports are sorted by library and name.
- [ ] **Step 4: Run.** Expected: `image: ok`.
- [ ] **Step 5: Commit** `Write Windows executables in Rattle`.

### Task 3: Integers, memory, calls and branches; `hello` runs

**Files:** Create `backend/flat/allocate*`, `backend/flat/emit*`, `backend/tables/lib.rt`, `backend/x64_backend/lib.rt`, `backend/program.rt`, `backend/data.rt` (statics, thread locals, plain descriptors), `rattle-arm64.rt`, `backend/flat/thunks.rt`; modify `Backend.ps1`, `BuildNative.ps1` (`-BackEnd PATH` uses that program in place of `mir-native` and clang), `library/os/windows/runtime.rt` (`copy`, `fill`, `compare`, `divide_long`), `body.rs` (its own calls stay as they are). Tests `tests/backend/{hello,integers,memory,pressure,large,statics}.rt`.

**Interfaces — Consumes:** Tasks 1 and 2. **Produces:**
- `flat::Backend::{compile_code(&mut Written) -> Option<Code>, compile(..) -> Option<Compiled>, thunk(&Layouts, parameters: &[Option<ShapeId>], result: Option<ShapeId>, target: ItemId) -> Option<Code>, cause()}`.
- `program::run(units: &[Unit], main: ItemId) -> Result<Vec<u8>, String>`.

- [ ] **Step 1: Failing tests.** The programs print results and are built by both back ends; `TestBackend.ps1` compares the outputs and then with `NAME.txt`. `integers`: every operator and comparison at each width from `black_box`ed edges (0, 1, -1, least, greatest), shifts by 0, 1, width−1, width, and division by all sign pairs. `memory`: loads and stores of 1, 2, 4, 8 and 16 bytes with each form of address, copies of 0 to 256 bytes, overlapping copies. `pressure`: 40 values alive across a call in a loop. `large`: a match with 3,000 arms, frames of 5 KiB, 40 KiB and 1.5 MiB. `statics`: statics that point into each other, a thread local on two threads.
- [ ] **Step 2: Run** `./TestBackend.ps1 -Compiler build/native/start.exe -Only hello,integers,memory,pressure,large,statics`. Expected: no `rattle-arm64`.
- [ ] **Step 3: Implement `hello`'s path**, then each program in the order above. x86's conditions become ARM's: 2→`lo`, 3→`hs`, 4→`eq`, 5→`ne`, 6→`ls`, 7→`hi`, 12→`lt`, 13→`ge`, 14→`le`, 15→`gt`, 0→`vs`. A comparison of 1 byte compares the extended values. A `Load` or `Store` whose offset fits no immediate gets its address in `x16`.
- [ ] **Step 4: Run.** Expected: `ok` for all six.
- [ ] **Step 5: Commit** per program that passes; the last is `Compile integers, memory and calls to ARM64`.

### Task 4: Closed tables

**Files:** Create `backend/specializer/closed.rt`; modify `Backend.ps1` (the specializer's copy), `backend/{program,data}.rt`. Test `tests/backend/tables.rt`.

**Interfaces — Produces** on `Session`:
```rust
pub fn close(&mut self, generics: &Generics<'_>) -> bool;              // the terms that the next calls index
pub fn closed_term(&self, index: TermIndex) -> TermId;
pub fn members(&mut self, witness: TermId) -> Option<Members>;         // parts: Vec<Part>, methods: Vec<Option<TermId>>
pub fn callee(&mut self, id: ItemId, arguments: &[TermId]) -> Option<TermId>;
pub fn method(&mut self, witness: TermId, index: u32, arguments: &[TermId]) -> Option<TermId>;
pub fn request(&mut self, callee: TermId) -> Option<ItemId>;           // queues the instance
pub fn signature(&mut self, callee: TermId) -> Option<Signature>;      // shapes of the parameters and the result
```

- [ ] **Step 1: Failing test.** `tables.rt`: a `dyn` of a generic type with three methods, one that returns a float, one a struct of 24 bytes and one that takes `self` by value; a supertrait's method through the `dyn`; `size_of_val` and `align_of_val` of a `dyn`; dropping a `Box<dyn>`; pointers to generic functions in a static array; closures as `&dyn Fn`.
- [ ] **Step 2: Run.** Expected: `rattle-arm64: tables::main: needs a table`.
- [ ] **Step 3: Implement.** One session serves the whole program, so equal terms have equal numbers. The policy is `Policy::new(1024)`: `next_exposed` isn't used, since `request` gives every instance that a table names.
- [ ] **Step 4: Run.** Expected: `ok`. **Step 5: Commit** `Make tables that need no runtime`.

### Task 5: The whole convention

**Files:** `backend/flat/emit/*`, `backend/flat/thunks.rt`, `backend/program.rt`. Tests `tests/backend/{calls,refused,aborts}.rt`.

- [ ] **Step 1: Failing tests.** `calls`: 0 to 12 arguments of mixed kinds and sizes (0, 1, 8, 9, 16, 17, 56, 57 and 200 bytes, `f32`, `f64`, `i128`), each called directly, through a function pointer, through a `dyn`, and results of the same sizes. `aborts`: a panic, a full stack (`stack overflow`, 139), a full heap (`out of memory`, 132). `refused`: upcasting; the build has to say so, exit with 1 and leave no `.exe`.
- [ ] **Step 2: Run.** Expected: `calls` differs or doesn't build. **Step 3: Implement.** **Step 4: Run.** Expected: `ok`.
- [ ] **Step 5: Commit** `Pass every kind of argument`.

### Task 6: Floats, 128 bits and atomics

**Files:** `backend/flat/emit/{floats,words,accesses}.rt`, `library/os/windows/runtime.rt` (`remainder`). Tests `tests/backend/{floats,long,atomics,threads}.rt`.

- [ ] **Step 1: Failing tests.** `floats`: each operation and comparison for all pairs of 0, −0, 1, −1.5, least, greatest, infinities and two NaNs, in both formats; conversions at each integer's edges; rounding of ±0.5, ±1.5, ±2.5; `mul_add`; `%`. `long`: all 128-bit operations that quick's README lists as compiled, at their edges. `atomics`: each operation, width and order on one thread. `threads`: 8 threads, 100,000 turns each, for a counter, a mutex and message passing.
- [ ] **Step 2: Run.** Expected: failures that name the operation.
- [ ] **Step 3: Implement.** After `fcmp`: below is `lt` or unordered, so 2→`lt`, 3→`ge`, 4→`eq` or `vs`, 5→`ne` and `vc`, 6→`le`, 7→`gt`, 10→`vs`, 11→`vc`; `lt` and `le` hold for unordered operands, so only 4 and 5 need a second instruction. A float out of range gives `1 << (width − 1)`; NaN results follow x86's choice, by a slow path after an unordered comparison.
- [ ] **Step 4: Run.** Expected: `ok`. **Step 5: Commit** `Compile floats, long integers and atomics to ARM64`.

### Task 7: Vectors

**Files:** `backend/flat/emit/vectors.rt`. Test `tests/backend/vectors.rt`.

- [ ] **Step 1: Failing test.** For each code of `has_lanes` (0–57, 64–95) and each of its widths, a call of the emitter's `lanes` on vectors of edge values; the expected bytes come from a scalar model in the test, written from `ir/specs/Operators.antt`. Then programs with `core::simd` built by both back ends: `Signs`, `GetLane`, `SetLane`, `Broadcast`, `LanesBy`, weaving.
- [ ] **Step 2: Run.** Expected: `lanes 0 of 1 bytes: not implemented`.
- [ ] **Step 3: Implement** with NEON. Sequences where one instruction won't do: `LANE_PICK` (`and` the index with `0x8F`, then `tbl`), `LANE_DISTANCES` (`uabd`, `uaddlp` three times), signs of bytes (`sshr` 7, `and` with bit weights, `addv` for each half), minimum and maximum of floats (`fcmgt`, `bsl`), floats to integers (out of range gives the least).
- [ ] **Step 4: Run.** Expected: `ok`. **Step 5: Commit** `Compile vectors to NEON`.

### Task 8: The library's and the back end's own tests

**Files:** `../TestLibrary.ps1`, `../TestNative.ps1` (`-BackEnd`), and what fails.

- [ ] **Step 1: Run** `./TestLibrary.ps1 -Compiler build/native/start.exe -BackEnd build/native/arm64.exe`. Expected first: failures; read each with systematic-debugging, write a small program in `tests/backend` that shows it, then fix it.
- [ ] **Step 2:** The same for `TestNative.ps1`.
- [ ] **Step 3: Run both.** Expected: 21 library tests passed, native tests passed. **Step 4: Commit.**

### Task 9: Generated programs

**Files:** Create `tests/backend/generated.rt`; modify `../TestBackend.ps1`.

- [ ] **Step 1: Failing test.** `generated.rt SEED COUNT FOLDER` uses the generator in `codegen/baseline/tests/programs` and the compiler's interpreter, and writes for each program its MIR and the interpreter's result. `TestBackend.ps1 -Only generated` compiles and runs them, and compares. 300 programs with seeds 1–300, in at most a minute.
- [ ] **Step 2: Run,** fix each difference with a small program first. **Step 3: Run** seeds 301–2,000 once. Expected: no difference. **Step 4: Commit** `Check generated programs against the interpreter`.

If the generator can't be built without the x86 crates, write a generator of its own over the same statements, and compare with `mir-native` instead; record that as a ruling.

### Task 10: Self-build

**Files:** `../SelfBuild.ps1` (`-BackEnd`), `Design.md` (numbers).

- [ ] **Step 1: Run** `./SelfBuild.ps1 -Compiler build/native/start.exe -BackEnd build/native/arm64.exe`: `rattle-build` made by the new back end writes the MIR of all 42 crates, compared with that of the one that LLVM made. Expected: equal. Then `rattle-arm64` builds itself twice. Expected: generations 2 and 3 are the same file.
- [ ] **Step 2:** Test 8: the imports of both name only Windows's DLLs. Report compile time, run time and size beside LLVM's `-O1`.
- [ ] **Step 3: Commit** `Build the compiler with its own ARM64 back end`.

### Task 11: From sources, and without `mir-native`

**Files:** `../stage0/*` (edits for the new crates), `../BuildNative.ps1`, `../README.md`, `../Bootstrap.md`, `Design.md`; delete `native/*.rs`.

- [ ] **Step 1:** Stage 0 builds `rattle-arm64.rt` as it builds `rattle-build.rt`. This takes hours: run it in the background, one job, and add what it lacks to `stage0/bootstrap/more` or as edits of the copy.
- [ ] **Step 2: Run** the result on `hello` and then on itself. Expected: the same bytes as Task 10's.
- [ ] **Step 3:** `BuildNative.ps1` uses the back end by default and finds or makes it. Delete `mir-native`. `TestBackend.ps1` compares with the kept outputs only.
- [ ] **Step 4: Run** `TestBackend.ps1`, `TestLibrary.ps1`, `TestNative.ps1`, `SelfBuild.ps1` with neither `rustc` nor clang in `PATH` (the encoder's test apart). Expected: all pass.
- [ ] **Step 5:** Documents, PR description. **Step 6: Commit** `Remove mir-native`.

If Step 1 can't be done, `mir-native` stays, used only to make the first back end, and the documents say so.
