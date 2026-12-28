# The `rattle` command: upstream's cli and those parts of cli/rattle that need neither the
# prover nor the optimizer, in a copy. Needs Library.ps1 and stage0/BootstrapSources.ps1.

# Returns the root of each crate in the copy, by its label, and that of the command.
# Codegen is the folder that New-WindowsCodegen made.
function New-WindowsCommand([string]$Destination, [string]$Codegen) {
    $compiler = [IO.Path]::GetFullPath("$PSScriptRoot/../../../compiler")
    $here = "$PSScriptRoot"
    $files = [ordered]@{}
    foreach ($it in (Read-Sources "$compiler/cli/src").GetEnumerator()) { $files["cli/$($it.Key)"] = $it.Value }
    foreach ($it in (Read-Sources $Codegen).GetEnumerator()) { $files["codegen/$($it.Key)"] = $it.Value }
    $files['codegen/error.rt'] = [IO.File]::ReadAllText("$compiler/backend/codegen/src/error.rt").ReplaceLineEndings("`n")
    $files['codegen/files.rt'] = "use limits::CompilationConfig;`n`n" +
        (Get-CompilerDefinitions 'backend/codegen/src/files.rt' '^/// Splits a file of MIR[^\n]*\n#\[never_panics\]\npub fn split_limits\(.*?^\}') + "`n"
    $rattle = Read-Sources "$compiler/cli/rattle/src"
    foreach ($name in 'bodies','build/crates','build/jobs','build/schedule','expand','foreign','interpret','testing') {
        if (!$rattle.Contains("$name.rt")) { throw "Upstream's command has no $name.rt." }
        $files["rattle/$name.rt"] = $rattle["$name.rt"]
    }

    # What this folder stands in for.
    $replaced = [ordered]@{}
    foreach ($name in 'main','build','build/whole') { $replaced["$name.rt"] = $rattle["$name.rt"] }
    $usage = [regex]::Match($files['cli/arguments.rt'], '(?s)pub const USAGE: &str = ".*?[^\\]";\n').Value
    $replaced['the usage'] = $usage
    Assert-Upstream $replaced "$here/upstream.txt" 'native/command'
    foreach ($folder in 'cli','codegen','rattle') {
        foreach ($it in (Read-Sources "$here/$folder").GetEnumerator()) {
            if ($files.Contains("$folder/$($it.Key)")) { throw "Both have $folder/$($it.Key)." }
            $files["$folder/$($it.Key)"] = $it.Value
        }
    }

    # Files that another compiler wrote are refused by this hash. Paths in it are the same everywhere.
    $lines = foreach ($folder in "$compiler",[IO.Path]::GetFullPath("$here/..")) {
        foreach ($file in [IO.DirectoryInfo]::new($folder).EnumerateFiles('*', 'AllDirectories')) {
            $path = $file.FullName.Substring($folder.Length).Replace('\','/')
            if ($file.Extension -notin '.rt','.ps1' -or $path -match '/tests/') { continue }
            "$path $(Get-TextHash ([IO.File]::ReadAllText($file.FullName).ReplaceLineEndings("`n")))"
        }
    }
    [Array]::Sort([string[]]$lines, [StringComparer]::Ordinal)
    $hash = (Get-TextHash ($lines -join "`n")).Substring(0, 16).ToLowerInvariant()
    $files['hash/lib.rt'] = "//! Which compiler wrote a file.`n`npub const HASH: &[u8] = b`"$hash`";`n"

    Write-Copy $Destination $files $PSCommandPath {
        Edit-Cli "$Destination/cli" $usage
        Edit-Text "$Destination/codegen/lib.rt" "mod unit;`n" "mod unit;`nmod additions;`nmod error;`nmod files;`n"
        Edit-Text "$Destination/codegen/lib.rt" "pub use refusal::Refusal;`n" "pub use additions::runtime_config;`npub use error::BuildError;`npub use files::split_limits;`npub use refusal::Refusal;`n"
        Edit-Text "$Destination/codegen/error.rt" 'use x64_backend::Refusal;' 'use crate::Refusal;'
        Edit-Steps "$Destination/rattle"
    }
    @{
        Roots = @{
            'compiler/cli' = "$Destination/cli/lib.rt"
            'compiler/cli/source-hash:compiler_source' = "$Destination/hash/lib.rt"
            'compiler/backend/codegen' = "$Destination/codegen/lib.rt"
        }
        Main = "$Destination/rattle/rattle.rt"
    }
}

# Removes functions with their attributes and comments. Each has to be there once.
function Remove-Functions([string]$File, [string[]]$Names) {
    $text = [IO.File]::ReadAllText($File)
    foreach ($name in $Names) {
        $found = [regex]::Matches($text, "(?ms)^(?:(?:///|#\[)[^\n]*\n)*(?:pub(?:\([a-z]+\))? )?fn $name\b.*?^\}\n")
        if ($found.Count -ne 1) { throw "$File has $($found.Count) functions named $name." }
        $text = $text.Remove($found[0].Index, $found[0].Length)
    }
    [IO.File]::WriteAllText($File, $text)
}

function Edit-Cli([string]$Cli, [string]$Usage) {
    Edit-Text "$Cli/lib.rt" "pub mod stored;`n" "pub mod stored;`nmod usage;`n"
    Remove-Functions "$Cli/lib.rt" 'compile'
    Edit-Text "$Cli/arguments.rt" $Usage "pub use crate::usage::USAGE;`n"
    # They are about Linux's stacks and x86-64's processors.
    Edit-Text "$Cli/arguments.rt" @'
            "--stack-size" => self.stack_size = parse_stack_size(value)?,
            "--table-space" => self.table_space = parse_size(value)?,
            "--processor" => self.uses_avx512 = parse_processor(value)?,
            "--foreign-stack" => self.foreign_stack = parse_size(value)?,
'@ @'
            "--stack-size" | "--table-space" | "--processor" | "--foreign-stack" => {
                return Err(format!("error: `{option}` isn't there on Windows"));
            }
'@
    # Only a program for x86-64 is made from objects.
    Remove-Functions "$Cli/steps.rt" 'object','with_own_versions','imports','link','link_inputs','check_needs_no_image',
        'link_hosted','boundary_of','pruned','read_objects','open_objects'
    Edit-Text "$Cli/steps.rt" "use hosted::{Boundary, Image};`n" ''
    # Windows has no permission to execute.
    Edit-Text "$Cli/disk.rt" 'use std::os::unix::fs::{FileExt, OpenOptionsExt};' 'use std::os::windows::fs::FileExt;'
    Edit-Text "$Cli/disk.rt" "        .mode(0o777)`n" ''
}

function Edit-Steps([string]$Rattle) {
    # Only the steps that write bodies, not those that compile them.
    Remove-Functions "$Rattle/bodies.rt" 'object','compile','accepted','noted','with_reached','read_reached','read_wanted',
        'explained','with_whole','as_one','read_all'
    Edit-Text "$Rattle/bodies.rt" "use crate::proved::worded;`nuse crate::{config, notes};`n" ''

    # A crate that is built already comes as MIR, as with -O3.
    $jobs = "$Rattle/build/jobs.rt"
    Edit-Text $jobs @'
    match level {
        Level::Baseline => {
            let (versions, object) = stored::Input::open(&format!("{stem}.rto"), limits, pool)?;
            Ok(Compiled::Built(versions, object, None))
        }
        Level::Dev => {
            let (mut versions, object) = stored::Input::open(&format!("{stem}.rts"), limits, pool)?;
            let (exported, export) = Export::open(&format!("{stem}.rtg"), limits)?;
            versions.add_dependency(&exported);
            Ok(Compiled::Built(versions, object, Some(export)))
        }
        Level::O3 => {
            let (versions, bodies) = read_own(&format!("{stem}.rtb"), limits)?;
            Ok(Compiled::BuiltBodies(versions, bodies))
        }
    }
'@ @'
    let (versions, bodies) = read_own(&format!("{stem}.rtb"), limits)?;
    Ok(Compiled::BuiltBodies(versions, bodies))
'@
    Edit-Text $jobs @'
        && let Compiled::Built(versions, ..) | Compiled::BuiltBodies(versions, _) = &mut compiled
'@ @'
        && let Compiled::BuiltBodies(versions, _) = &mut compiled
'@
    Edit-Text $jobs @'
    if let Level::Baseline = level {
        let outcome = session.object(pool);
        return Ok(Compiled::Code(worded(session, outcome)?));
    }

'@ ''
    Edit-Text $jobs "    Code(Object),`n" ''
    Edit-Text $jobs "    /// Read from files. In a dev build, it has what the crate exports.`n    Built(Versions, stored::Input, Option<Export>),`n" ''
    Edit-Text $jobs "    /// Read from a file, for O3 to compile again.`n" "    /// Read from a file.`n"
    Edit-Text "$Rattle/interpret.rt" "`nfn can_be_main(" "`npub fn can_be_main("
    # The library's files have short names.
    Edit-Text $jobs 'session.load(&Disk, listed.path, pool)' 'session.load(&Place, listed.path, pool)'
    Edit-Text $jobs 'session.load_asked(&Disk, listed.path, pool)' 'session.load_asked(&Place, listed.path, pool)'
    Edit-Text $jobs "use crate::bodies::read_own;`n" "use crate::bodies::read_own;`nuse crate::library::Place;`n"
}
