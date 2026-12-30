#requires -Version 7.4
# Test that native/prove/Crates.ps1 reads upstream's build files as Bazel does. It proves nothing.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$rattle = [IO.Path]::GetFullPath("$PSScriptRoot/../../../..").Replace('\','/')
. "$PSScriptRoot/../../prove/Crates.ps1"

function Get-Own([string]$Folder) { @((Get-ProvedCrates $rattle "$rattle/$Folder" @()).Values)[-1] }
function Assert-Same([string]$What, $Is, $Should) {
    if (($Is -join '|') -cne ($Should -join '|')) { throw "$What is `"$($Is -join '|')`", and should be `"$($Should -join '|')`"." }
}

# Results of two crates with one name have to stay apart, and those of the library keep its names.
Assert-Same 'The place of families/app' (Get-Own 'tests/programs/families/app').Place 'tests.programs.families.app'
Assert-Same 'The place of shapes/app' (Get-Own 'tests/programs/shapes/app').Place 'tests.programs.shapes.app'
Assert-Same 'The place of std' (Get-Own 'library/std').Place 'std'
# A crate that is no part of upstream may be anywhere, and its place doesn't say where.
Assert-Same 'The place of sift' (Get-Own 'windows-arm64/native/tests/prove/sift').Place 'sift'

Assert-Same 'The processor of avx512' (Get-Own 'tests/programs/assembly/avx512').Processor 'x86-64-v4+vbmi2+vnni+vpopcntdq'
Assert-Same 'The processor of cat' (Get-Own 'tests/programs/cat').Processor ''
# Its rule is in a list that Bazel goes through.
$assuming = Get-Own 'tests/programs/assuming'
Assert-Same 'The axioms of assuming' $assuming.Axioms @('assuming::swap_bytes','assuming::text::*','numbers')
Assert-Same 'What assuming needs' $assuming.Needs @('numbers','core')

# A constructor in foreign code runs with no import, so a program's axioms have to name each crate that has any.
Assert-Same 'What foreign code assuming has' (Get-UnnamedForeign (Get-ProvedCrates $rattle "$rattle/tests/programs/assuming" @())) @()
$crates = Get-ProvedCrates $rattle "$rattle/tests/programs/assuming" @()
$crates['assuming'].Axioms = @('assuming::swap_bytes','numbers_too::last')
Assert-Same 'What foreign code no axiom names' (Get-UnnamedForeign $crates) @('numbers')
$crates['assuming'].Axioms = @('numbers::last')
Assert-Same 'A program names its own by its rule' (Get-UnnamedForeign $crates) @()
Assert-Same 'What cat has' (Get-UnnamedForeign (Get-ProvedCrates $rattle "$rattle/tests/programs/cat" @())) @()

$refused = ''
try { $null = Get-Own 'tests/programs/destructors/late' } catch { $refused = "$_" }
Assert-Same 'What is said of late' $refused 'Upstream has no proof of tests/programs/destructors/late.'

$found = Get-CrateFolders $rattle 'tests/programs'
Assert-Same 'What upstream leaves unproved' $found.Unproved @('tests/programs/destructors/chain','tests/programs/destructors/late','tests/programs/orders/scalars')
foreach ($it in 'tests/programs/cat','tests/programs/cat/vectored','tests/programs/assuming','tests/programs/by_hand/scan','tests/programs/printers','tests/programs/mutex') {
    if ($it -cnotin $found.Proved) { throw "$it is missing." }
}
if ('tests/programs/orders/errors' -cin $found.Proved) { throw 'orders/errors is no crate.' }
# Each has to be readable, with all that it needs.
foreach ($it in $found.Proved) { $null = Get-Own $it }
$places = @($found.Proved | ForEach-Object { (Get-Own $_).Place })
if (@($places | Sort-Object -Unique).Count -ne $places.Count) { throw 'Two crates have one place.' }
Write-Host "Upstream's build files are read as they should be: $($found.Proved.Count) crates of tests/programs."
