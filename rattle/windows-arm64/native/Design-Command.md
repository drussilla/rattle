# The `rattle` command on Windows ARM64

Status: built. The design was approved on 2026-12-28. The choice between the approaches was left to the
builder, on two conditions: it works on Windows ARM64, and Linux stays as it is.

## Intent

[BuildNative.ps1](../BuildNative.ps1) builds programs with two tools and a
manifest. Someone who wants to write Rattle on Windows should have what Linux
has: one `rattle.exe` with upstream's command line.

## Goals

- **`rattle build --unproved`** checks the crates and writes an ARM64 `.exe`, in one
  process. It takes the command lines that upstream's takes.
- **A short form.** Without `--library-crates`, `build` uses the library in the
  folder `library` beside `rattle.exe`. Then `hello=main.rt,core,std` is enough.
- **The steps that need neither the prover nor the optimizer:** `interface`,
  `codegen-interface`, `shims`, `mir`, `bodies`, `export`, `expand`, `test-list` and
  `interpret`.
- **It builds itself,** twice, with the same executable.

## Not goals

- Proofs: `logic`, `contracts`, `theorem`, `typing` and `verdict`.
- `-O3`, `--baseline`, `object`, `imports` and `link`. The back end only makes whole
  programs, and has no optimizer.
- `--incremental` and `--watch`. Upstream's keep Linux's file numbers and patch
  ELF files. A build of a small program takes about two seconds.

## What would make it a failure

- **A change to a file outside `windows-arm64`,** or one that changes what Linux builds.
- An option that is accepted and then ignored. What this command can't do is an
  error that says so.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| A | Upstream's command line only | Each build names the seven crates of the library |
| **B** | **A, and a library beside the program** | **Short commands. The folder has to stay with the program, and the short form doesn't work on Linux** |
| C | B, and `--watch` | Much of upstream's incremental build would need a Windows version |

B was picked. Every command line of A works in it too.

## How it is made

`compiler/cli` has the arguments, the file formats and most steps. It is copied and
edited, as the driver is. `compiler/cli/rattle` has the rest. Its files for reading,
scheduling and checking crates are used with small edits, and what leads to the
prover or the optimizer is left out.

| In `native/command` | What it has |
|---|---|
| `Command.ps1` | Copies upstream's files, edits them and adds these |
| `cli/usage.rt` | The usage, with only what works here |
| `codegen/additions.rt` | What `cli` needs of the code generator |
| `rattle/rattle.rt` | `main`, and what is refused |
| `rattle/build.rt` | Checks the crates and hands all their MIR to the back end |
| `rattle/library.rt` | The library beside the program |
| `upstream.txt` | Hashes of the upstream files that these stand in for |

### Decisions

- **Built crates.** A `NAME=FILE.rti` in `build` needs the `.rtc` and `.rtb` beside it,
  as with `-O3` on Linux, since the back end reads all MIR.
- **Paths of the library** in panics start with `<library>`, wherever `rattle.exe` is.
  So a program doesn't say where its builder keeps it, and is the same everywhere.
  No Windows file can have that name.
- **`library/crates.txt`** has a line for each crate, as `build` takes it.
- **`interpret`** runs programs made with upstream's library. A call of Windows is an
  error there.
- **`rattle-build.exe` and `rattle-arm64.exe` stay.** Stage 0 can only build those, and
  the first `rattle.exe` comes from them.

## Order of work

1. `TestCommand.ps1`, which fails without a `rattle.exe`.
2. The back end takes the limits and the fuel.
3. `Command.ps1` and `BuildCommand.ps1`. The first `rattle.exe` builds a program.
4. The library beside it, and all refusals.
5. The other steps, and built crates.
6. `rattle.exe` builds itself twice, and `SelfBuild.ps1` checks that.
7. Every other check of the port, the documents, and a diff that shows no change
   outside `windows-arm64`.
