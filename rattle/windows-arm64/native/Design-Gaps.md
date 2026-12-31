# What the ARM64 back end couldn't compile

Status: chosen on 2026-12-31, under the owner's rule to pick what suits Windows ARM64 and leaves Linux alone.

## Intent

A program that builds for Linux should build here, unless it needs something that only Linux has. Of 600
of upstream's programs, 17 didn't because of the back end. Upstream has a second generator for what its
quick one declines. This back end has only the quick one.

## Goals

- `dyn` upcasts, methods with `self: Box<Self>`, and calls of generic functions with a `dyn`'s value.
- Constants of traits of any type.
- Every operation on vectors that the compiler writes. MIR has more, such as loads of some lanes, but only
  upstream's optimizer writes those.
- Larger values and frames.
- What stays refused is still named, with the reason.

## Not goals

- **Types that nest without end** while the program runs. Each needs code of its own here.
- **Programs of gigabytes**, such as `tests/arrays/large` and `tests/arrays/patterns`.
- **Speed** of what was refused before.
- Proofs. The back end is trusted, as before.

## Approaches

**What a `dyn` hides**

| | Approach | Trade-off |
|---|---|---|
| **1** | **A copy of the code for each type that the program puts behind a `dyn` of that trait** | **Little code, and upstream's generator stays as it is. The build runs again when it finds more such types, and the program gets larger** |
| 2 | Upstream's shared code, which gets tables as arguments | Handles types that nest without end, and code stays small. It needs a second generator, with variables of unknown size and tables made at run time |
| 3 | Only upcasts, which read a table | Smallest, but methods with `self: Box<Self>` stay refused |

1 was picked.

**What the generator declines in a function**

| | Approach | Trade-off |
|---|---|---|
| **1** | **Write the operation as plain MIR, and compile the function again** | **Works for any operation that has a scalar form, and only touches functions that failed. Slow code** |
| 2 | An instruction sequence for each | Fast code. Each needs its own code and its own test in the emitter |

1 was picked.

## The parts

| File | What it has |
|---|---|
| `backend/program/openings.rt` | Writes each `with_witness` as tests of the table's address, with copies of what depends on the witness |
| `backend/program/needs.rt` | Which trait a witness has to be for, from the methods that the code calls on it |
| `backend/program/hidden.rt` | The witnesses that the program's tables have, by trait, and whether the build has to run again |
| `backend/program/plain.rt` | Writes a declined operation on vectors as a loop over the lanes |
| `backend/program/slots.rt` | Reads a trait's constant that isn't a word with a function of its own |
| `backend/specializer/graph/fits.rt` | Replaces a call that the witness at hand can't make with one that aborts |
| `Edit-Flat` in `Backend.ps1` | The sizes that this back end takes: values of 16 MiB and frames of 64 MiB |

A `dyn` can only hold a table that the program has, and the back end makes all of those. So the tests cover
every case, and the last branch, which aborts, never runs. The first build knows no witnesses. A build that
met an opening, and made a table that it didn't know, is dropped, and the next one knows that table too. It
ends when nothing is new. A program without openings is built once, as before. After 16 builds, types nest
without end, and the program is refused.

**Tables of several traits.** The table of `Box<dyn A>` has a table of `A` and one for dropping, and those of
all traits with as many parts look alike. So a `dyn A` is also tested for types that only have a `B`. `needs.rt`
leaves those out where it can tell. Elsewhere, a copy may call a method that its type doesn't have. That copy
never runs, so `fits.rt` puts a call that aborts there. It only checks calls of generic code, which is why a
function without parameters becomes a call of one that has one.

**Openings inside of others.** The compiler puts the rest of the body into an opening, so eight in a row are
eight deep. With a copy of the body for each of four types, that would be 65,536 copies. So the body is written
once, and only the statements that name the hidden type, or a variable that has it, get copies. A variable of
such a type is one for each copy, and so is its memory. A number, set when the `dyn` is opened, picks the copy.
A statement that names two hidden types has a copy for each pair. A function gets
65,536 copies at most, of statements, types and variables together.

**Vectors.** What the compiler writes is first compiled as it is. If that fails, only the operations that the
generator never takes from MIR become loops, and if that fails too, all of them do.

## How it was tested

| What | Result |
|---|---|
| Upstream's 542 programs that the compiler takes | 532 are built, which were 518. The other ten call what only Unix has (5), need gigabytes (2) or nest types without end (3) |
| Those of them that were built before | All 515 that were run print and return the same as before. The 14 new ones that were run are right where upstream has an expected output, and return 0 |
| `tests/backend`: `openings`, `nested`, `constants`, `lanes`, `large`, `refused`, `endless`, `upstream` | Each was seen to fail before the change. `endless` has three programs, one for each limit: types that nest without end inside of one build, those that only a next build finds, and too many copies. The second passed at once, as that limit was already there |
| Vectors with every operation as a loop | `lanes` and `vectors` are right. `lanes` also has vectors of 256 bytes, which always need those loops |
| Generated programs | 480 in the test, 3,000 in longer runs. None that was built differs. See `Design.md` |

## What is known to be missing

A copy for a type that lacks a part which `needs.rt` didn't find has `()` for that part. If the code then takes a
method or a part of it, the function is refused, though it is valid. No program is known that does this.
