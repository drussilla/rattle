# The ARM64 back end: upstream's quick one in a copy, with an allocator, an emitter and
# an encoder of its own. Needs Library.ps1 and stage0/BootstrapSources.ps1.

# Returns the root of each crate, and the crates that it uses, by its label.
function New-WindowsBackend([string]$Destination) {
    $upstream = [IO.Path]::GetFullPath("$PSScriptRoot/../../compiler/backend")
    $files = [ordered]@{}
    # What only encodes or allocates for x86-64 is left out.
    $dropped = '^(allocate|emit|encode)\.rt$|^(allocate|emit)/|^encode/(control|finish|floats|vectors|words)\.rt$'
    foreach ($it in (Read-Sources "$upstream/codegen/quick/src").GetEnumerator()) {
        if ($it.Key -cnotmatch $dropped) { $files["flat/$($it.Key)"] = $it.Value }
    }
    foreach ($it in (Read-Sources "$upstream/codegen/quick/ir/src").GetEnumerator()) { $files["ir/$($it.Key)"] = $it.Value }
    foreach ($it in (Read-Sources "$PSScriptRoot/backend").GetEnumerator()) {
        if ($files.Contains($it.Key)) { throw "Both have $($it.Key)." }
        $files[$it.Key] = $it.Value
    }
    Write-Copy $Destination $files $PSCommandPath { Edit-Registers "$Destination/ir/lib.rt" }

    $codegen = 'compiler/backend/codegen'
    $passes = 'compiler/backend/passes'
    [pscustomobject]@{
        Roots = @{
            "${codegen}/quick/ir:flat_ir" = "$Destination/ir/lib.rt"
            'windows/encoder' = "$Destination/flat/encoder.rt"
            'windows/image' = "$Destination/image/lib.rt"
        }
        # Only what their code uses, without what is for proofs or for x86-64.
        Dependencies = @{
            'windows/image' = @('library/std')
            "${codegen}/quick/ir:flat_ir" = @('library/std')
            'windows/encoder' = @("${codegen}/quick/ir:flat_ir","${passes}/quick-specialize:specializer",
                'compiler/backend/object','compiler/limits','library/std')
            "${passes}/quick-specialize:specializer" = @($codegen,"${passes}/common/resume","${passes}/statics/pass:static_loads",
                'compiler/backend/abi/layout','compiler/backend/bodies:mir_library','compiler/backend/fallback','compiler/base',
                'compiler/base/slices:base_slices','compiler/base/stack','compiler/base/walk','compiler/lemmas/goals:goal_lemmas',
                'compiler/lemmas/std:std_lemmas','compiler/limits','compiler/mir','library/std')
            "${passes}/common/resume" = @('compiler/base','compiler/base/stack','compiler/lemmas/goals:goal_lemmas','compiler/limits',
                'compiler/mir','library/std')
            "${passes}/statics/pass:static_loads" = @($codegen,'compiler/base','compiler/lemmas/goals:goal_lemmas',
                'compiler/lemmas/std:std_lemmas','compiler/mir','compiler/pool','library/std')
        }
    }
}

# Words are x0 to x30 and sp, and floats are v0 to v31. The names stay, for what each
# register does: results come in RAX, RDX, RCX and RSI, R11 has the address of a large
# one, and R10 has a pointer to call.
function Edit-Registers([string]$File) {
    $numbers = [ordered]@{ RAX=0, 0; RCX=1, 2; RDX=2, 1; RSP=4, 31; RSI=6, 3; R10=10, 9; R11=11, 8
        XMM0=16, 32; XMM14=30, 62; XMM15=31, 63; ON_STACK=32, 64 }
    foreach ($name in $numbers.Keys) {
        $old, $new = $numbers[$name]
        Edit-Text $File "pub const ${name}: u8 = $old;" "pub const ${name}: u8 = $new;"
    }
    Edit-Text $File "pub const RDI: u8 = 7;`n" ''
}
