#requires -Version 7.4
# Let the Rattle compiler build itself. Compiler is the rattle-build.exe that
# `stage0/TestCompilerCrate.ps1 driver` makes. It builds generation 2, which builds
# generation 3. Both have to write the same MIR for every crate, byte for byte. The back end,
# rattle-arm64, is built in each generation too. Both tools of a generation come from both of the
# one before, so a back end always reads what a compiler of its own generation wrote. If the ones
# to start with are from older sources, the generations can differ. Then start again with the last.
# At the end, they build the command, rattle.exe, which then builds itself twice.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    # The rattle-arm64 to start with. Without it, BuildNative.ps1 finds or makes one.
    [string]$BackEnd,
    [string]$Directory = "$PSScriptRoot/build/self"
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = "$PSScriptRoot/stage0/bootstrap/rattle-build.rt"
# The driver, and what rattle-build.rt uses beside it.
$crates = 'compiler/driver','compiler/driver/files','compiler/engine','compiler/encoding','compiler/limits',
    'compiler/backend/bodies:mir_library','compiler/pool','compiler/resolve',
    'compiler/interpreter','compiler/backend/codegen','compiler/base'
$built = @()
$backEnds = @()
foreach ($generation in 2,3) {
    Write-Host "Generation $generation"
    $backEnds += & "$PSScriptRoot/BuildNative.ps1" "$PSScriptRoot/native/rattle-arm64.rt" -Compiler $Compiler -BackEnd $BackEnd `
        -Crate 'windows/program','compiler/backend/codegen','compiler/encoding' -Directory "$Directory/back end $generation"
    $built += & "$PSScriptRoot/BuildNative.ps1" $source -Compiler $Compiler -BackEnd $BackEnd -Crate $crates -Directory "$Directory/generation $generation"
    $Compiler, $BackEnd = $built[-1].Executable, $backEnds[-1].Executable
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
if ((Get-FileHash -LiteralPath $backEnds[0].Executable).Hash -cne (Get-FileHash -LiteralPath $backEnds[1].Executable).Hash) { throw 'The back ends differ.' }
# The whole command: by those two tools, and then by itself.
$commands = @(& "$PSScriptRoot/BuildCommand.ps1" -Compiler $Compiler -BackEnd $BackEnd -Directory "$Directory/command 1")
foreach ($number in 2,3) {
    $commands += & "$PSScriptRoot/BuildCommand.ps1" -Command $commands[-1].Executable -Directory "$Directory/command $number"
}
if (@($commands | ForEach-Object { (Get-FileHash -LiteralPath $_.Executable).Hash } | Select-Object -Unique).Count -ne 1) { throw 'The commands differ.' }
Write-Host "rattle.exe built itself twice, with the same result: $($commands[-1].Executable)"
Write-Host "Both generations wrote the same MIR for $($first.Count) crates, and have the same compiler and back end."
$built[1]
