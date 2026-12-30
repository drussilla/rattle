# The `rattle-prove` command: upstream's steps that check proofs, in a copy. Needs command/Command.ps1.

# Returns the root of each crate in the copy, by its label, and that of the command.
# Codegen is the folder that New-WindowsCodegen made.
function New-WindowsProver([string]$Destination, [string]$Codegen) {
    $files = Read-CommandSources $Codegen
    $rattle = Read-Sources ([IO.Path]::GetFullPath("$PSScriptRoot/../../../compiler/cli/rattle/src"))
    foreach ($name in 'assembly','axioms','ids','inputs','proofs','proofs/beside','sources','testing') {
        if (!$rattle.Contains("$name.rt")) { throw "Upstream's command has no $name.rt." }
        $files["rattle/$name.rt"] = $rattle["$name.rt"]
    }
    # The parts of these that need no code generator.
    $files['rattle/bodies.rt'] = "use cli::disk;`nuse cli::header::Kind;`nuse limits::CompilationConfig;`nuse mir_library::Bodies;`n`n" +
        (Get-CompilerDefinitions 'cli/rattle/src/bodies.rt' '^#\[never_panics\]\n#\[unconfined\]\npub fn read_all\(.*?^\}') + "`n"
    $files['rattle/proved.rt'] = "use crate::bodies;`nuse crate::ids::Ids;`nuse cli::arguments::Arguments;`nuse cli::{disk, mir_file};`nuse prover::Verdict;`n`n" +
        (Get-CompilerDefinitions 'cli/rattle/src/proved.rt' '^/// For another backend\.[^\n]*\n#\[never_panics\]\n#\[unconfined\]\npub fn write_mir\(.*?^\}') + "`n"

    # The ids that a link would make for the foreign functions, which no other name may have.
    $files['rattle/hosted.rt'] = "use cli::messages;`nuse layout::{ItemMap, Types};`nuse object::Definition;`nuse prover::ConditionalVerdict;`n`npub " +
        (Get-CompilerDefinitions 'cli/rattle/src/hosted.rt' '(?<=^#\[never_panics\]\n)fn adapters_of\(.*?^\}') + "`n"

    # What this folder stands in for.
    $usage = Get-Usage $files
    $replaced = [ordered]@{ 'main.rt' = $rattle['main.rt']; 'hosted.rt' = $rattle['hosted.rt']; 'the usage' = $usage }
    Assert-Upstream $replaced "$PSScriptRoot/upstream.txt" 'native/prove'
    Add-Sources $files "$PSScriptRoot/../command/cli" 'cli' 'usage.rt'
    Add-Sources $files "$PSScriptRoot/../command/codegen" 'codegen'
    $files['cli/usage.rt'] = [IO.File]::ReadAllText("$PSScriptRoot/usage.rt").ReplaceLineEndings("`n")
    $files['rattle/rattle-prove.rt'] = [IO.File]::ReadAllText("$PSScriptRoot/rattle-prove.rt").ReplaceLineEndings("`n")
    $files['rattle/outcome.rt'] = [IO.File]::ReadAllText("$PSScriptRoot/outcome.rt").ReplaceLineEndings("`n")
    $files['hash/lib.rt'] = Get-HashSource 'rattle-prove'
    # Its edits are in both scripts.
    $files['scripts.txt'] = Get-TextHash ([IO.File]::ReadAllText("$PSScriptRoot/../command/Command.ps1"))

    Write-Copy $Destination $files $PSCommandPath {
        Edit-Cli "$Destination/cli" $usage
        Edit-Axioms "$Destination/cli/arguments.rt" "$Destination/rattle/axioms.rt"
        Edit-Codegen "$Destination/codegen"
        Edit-Proofs "$Destination/rattle/proofs.rt"
    }
    @{ Roots = Get-CommandRoots $Destination; Main = "$Destination/rattle/rattle-prove.rt" }
}

# Upstream's verdict needs an image of the foreign code to link its executable, and for nothing that it proves. So here
# an axiom on foreign code is what asks for a conditional verdict.
function Edit-Axioms([string]$Arguments, [string]$Axioms) {
    Edit-Text $Arguments 'matches!(self.step, Step::Theorem | Step::Verdict) && self.image.is_none();' 'matches!(self.step, Step::Theorem | Step::Verdict) && self.axioms.is_empty();'
    Edit-Text $Arguments '"error: only `theorem`, and `verdict` with no `--image`, take this `--processor`"' '"error: only `theorem`, and `verdict` with no `--axiom` for foreign code, take this `--processor`"'
    Edit-Text $Arguments 'self.writes_mir && (self.image.is_some() ||' 'self.writes_mir && (!self.axioms.is_empty() ||'
    Edit-Text $Arguments '"error: only a verdict with no `--image` takes `--mir`"' '"error: only a verdict with no `--axiom` for foreign code takes `--mir`"'
    Edit-Text $Arguments @'
        if self.image.is_some() && !matches!(self.step, Step::Link | Step::Verdict) {
            return Err(String::from("error: only `link` and `verdict` take an `--image`"));
        }
        if !self.axioms.is_empty()
            && (self.image.is_none() || !matches!(self.step, Step::Verdict))
        {
            return Err(String::from(
                "error: only a verdict with an `--image` takes an `--axiom` for foreign code",
            ));
        }
'@ @'
        if self.image.is_some() {
            return Err(String::from(
                "error: a verdict here makes no executable, so it takes no `--image`",
            ));
        }
        if !self.axioms.is_empty() && !matches!(self.step, Step::Verdict) {
            return Err(String::from(
                "error: only a verdict takes an `--axiom` for foreign code",
            ));
        }
'@
    Edit-Text $Axioms 'No theorem covers the executable. It also trusts the backend, the link, libc and all other code in the image.\n' 'No foreign code was checked, or looked for. An executable would also trust the backend, the link, libc and all other foreign code.\n'
}

# A verdict writes no executable.
function Edit-Proofs([string]$File) {
    Remove-Functions $File 'note_space'
    Edit-Text $File @'
    note_space(arguments.runtime())?;
    crate::hosted::write_executable(arguments, &verdict, ids, &described, pool)
'@ @'
    crate::outcome::write_conditional(arguments, &verdict, ids, &described)
'@
    Edit-Text $File @'
    let config = arguments.runtime();
    if !arguments.writes_mir {
        note_space(config)?;
    }

'@ ''
    Edit-Text $File @'
    let written = if arguments.writes_mir {
        crate::proved::write_mir(arguments, verdict, ids)
    } else {
        crate::proved::write_executable(arguments, &verdict, ids, config, pool)
    };
'@ @'
    let written = if arguments.writes_mir {
        crate::proved::write_mir(arguments, verdict, ids)
    } else {
        crate::outcome::write(arguments, &verdict, ids)
    };
'@
    Edit-Text $File 'use limits::{CompilationConfig, DEFAULT_STACK_BYTES, DEFAULT_TABLE_SPACE_BYTES};' 'use limits::CompilationConfig;'
    Edit-Text $File "use runtime::RuntimeConfig;`n" ''
}

# AnTT and upstream's facade over it, as a DLL. Its exports are the functions in Shims, which
# `rattle-prove shims` or `rattle shims` wrote for compiler/antt.
function New-AnttWorkspace([string]$Destination, [string]$Shims) {
    $antt = [IO.Path]::GetFullPath("$PSScriptRoot/../../../../antt")
    $facade = [IO.Path]::GetFullPath("$PSScriptRoot/../../../compiler/antt-facade/src")
    [void][IO.Directory]::CreateDirectory("$Destination/src")
    if (Test-Path -LiteralPath "$Destination/facade") { Remove-Item -LiteralPath "$Destination/facade" -Recurse }
    foreach ($file in Get-ChildItem -LiteralPath $facade -File -Recurse -Filter '*.rs') {
        $to = "$Destination/facade/src/$([IO.Path]::GetRelativePath($facade, $file.FullName))"
        [void][IO.Directory]::CreateDirectory((Split-Path $to))
        [IO.File]::WriteAllText($to, [IO.File]::ReadAllText($file.FullName).ReplaceLineEndings("`n"))
    }
    Edit-Text "$Destination/facade/src/interface.rs" "use std::os::unix::fs::FileExt;`n" ''
    Edit-Text "$Destination/facade/src/interface.rs" "use crate::shares::SHARE;`n" @'
use crate::shares::SHARE;

/// Windows moves the file's own position too, which nothing here uses.
trait FileExt {
    fn read_exact_at(&self, to: &mut [u8], at: u64) -> io::Result<()>;
}

impl FileExt for File {
    fn read_exact_at(&self, mut to: &mut [u8], mut at: u64) -> io::Result<()> {
        while !to.is_empty() {
            match std::os::windows::fs::FileExt::seek_read(self, to, at) {
                Ok(0) => return Err(io::ErrorKind::UnexpectedEof.into()),
                Ok(count) => {
                    to = &mut to[count..];
                    at += count as u64;
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) => return Err(error),
            }
        }
        Ok(())
    }
}

'@
    # On Windows, antt sizes a session as if its address space were 1 GiB, which is too little for the
    # logic. This is the size that it has on Linux. Only what is used of it takes memory.
    Edit-Text "$Destination/facade/src/check.rs" "        ..CheckOptions::on(stack)`n    }`n}`n" @'
        limits: antt_terms::store::Limits::on(stack).with_arena(antt_terms::syntax::ArenaCapacity::LARGE),
        ..CheckOptions::on(stack)
    }
}

'@
    [IO.File]::Copy("$PSScriptRoot/jobs.rs", "$Destination/facade/src/jobs.rs", $true)
    Edit-Text "$Destination/facade/src/lib.rs" "mod interface;`n" "mod interface;`nmod jobs;`n"
    Edit-Text "$Destination/facade/src/check.rs" "use antt_elab::session::Threads;`n" ''
    Edit-Text "$Destination/facade/src/check.rs" @'
        places: Some(Arc::new(Threads::new(threads, || {
            antt_meter::left(u64::MAX)
        }))),
'@ @'
        places: Some(Arc::new(crate::jobs::Jobs::new(threads))),
'@
    $crates = 'antt-elab','antt-meter','antt-native','antt-process-sys','antt-terms','antt-text' |
        ForEach-Object { "$_ = { path = `"$($antt.Replace('\','/'))/crates/$_`" }" }
    [IO.File]::WriteAllText("$Destination/facade/Cargo.toml",
        "[package]`nname = `"antt-facade`"`nversion = `"0.0.0`"`nedition = `"2024`"`n[lib]`npath = `"src/lib.rs`"`n[dependencies]`n$($crates -join "`n")`n")
    # antt requires the last two settings of any workspace that links it.
    [IO.File]::WriteAllText("$Destination/Cargo.toml", @'
[package]
name = "antt"
version = "0.0.0"
edition = "2024"
[lib]
crate-type = ["cdylib"]
[dependencies]
antt-facade = { path = "facade" }
mimalloc = { version = "0.1.52", features = ["no_thp"] }
[workspace]
members = ["facade"]
[profile.release]
overflow-checks = true
package.antt-appendvec.debug-assertions = true
'@.ReplaceLineEndings("`n") + "`n")
    [IO.File]::WriteAllText("$Destination/src/lib.rs",
        "mod allocator;`nmod shims;`n#[global_allocator]`nstatic ALLOCATOR: allocator::Allocator = allocator::Allocator;`n")
    [IO.File]::Copy("$PSScriptRoot/allocator.rs", "$Destination/src/allocator.rs", $true)
    [IO.File]::Copy("$antt/Cargo.lock", "$Destination/Cargo.lock", $true)
    [IO.File]::Copy($Shims, "$Destination/src/shims.rs", $true)
}
