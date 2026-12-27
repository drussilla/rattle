#requires -Version 7.4
# Let the Rattle compiler build itself. Compiler is the rattle-build.exe that
# `stage0/TestCompilerCrate.ps1 driver` makes. It builds generation 2, which builds
# generation 3. Both have to write the same MIR for every crate, byte for byte. With -BackEnd,
# a rattle-arm64, nothing else makes the executables, and it is built in each generation too.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    [string]$BackEnd,
    [string]$Directory = "$PSScriptRoot/build/self$(if ($BackEnd) { '-arm64' })",
    [ValidateRange(0,3)][int]$Optimization = 1,
    [ValidateRange(1,64)][int]$Jobs = 6
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = "$PSScriptRoot/stage0/bootstrap/rattle-build.rt"
# The driver, and what rattle-build.rt uses beside it.
$crates = 'compiler/driver','compiler/driver/files','compiler/engine','compiler/encoding','compiler/limits',
    'compiler/backend/bodies:mir_library','compiler/pool','compiler/resolve'
$built = @()
$backEnds = @()
foreach ($generation in 2,3) {
    Write-Host "Generation $generation"
    $making = @{ Compiler=$Compiler; Optimization=$Optimization; Jobs=$Jobs }
    if ($BackEnd) {
        $making.BackEnd = (Resolve-Path -LiteralPath $BackEnd).Path
        $backEnds += & "$PSScriptRoot/BuildNative.ps1" "$PSScriptRoot/native/rattle-arm64.rt" @making `
            -Crate 'windows/program','compiler/backend/codegen','compiler/encoding' -Directory "$Directory/back end $generation"
        $BackEnd = $backEnds[-1].Executable
    }
    $built += & "$PSScriptRoot/BuildNative.ps1" $source @making -Crate $crates -Directory "$Directory/generation $generation"
    $Compiler = $built[-1].Executable
}
function Get-Hashes([string]$Folder) {
    $all = [ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath $Folder -Filter '*.mir' | Sort-Object Name) {
        $all[$file.Name] = (Get-FileHash -LiteralPath $file.FullName).Hash
    }
    $all
}
$first = Get-Hashes $built[0].Mir
$second = Get-Hashes $built[1].Mir
if ($first.Count -eq 0 -or ($first.Keys -join ' ') -cne ($second.Keys -join ' ')) { throw 'The generations have different crates.' }
$different = @($first.Keys | Where-Object { $first[$_] -cne $second[$_] })
if ($different) { throw "The generations differ in $($different -join ', ')." }
if ((Get-FileHash -LiteralPath $built[0].Executable).Hash -cne (Get-FileHash -LiteralPath $built[1].Executable).Hash) { throw 'The executables differ.' }
if ($backEnds -and (Get-FileHash -LiteralPath $backEnds[0].Executable).Hash -cne (Get-FileHash -LiteralPath $backEnds[1].Executable).Hash) { throw 'The back ends differ.' }
Write-Host "Both generations wrote the same MIR for $($first.Count) crates, and have the same executable."
$built[1]
