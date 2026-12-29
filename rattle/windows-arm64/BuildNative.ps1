#requires -Version 7.4
# Build one program, and every crate below it, from the sources in this repository.
# rattle-build checks the crates and writes their MIR, and rattle-arm64 makes the
# executable from that. Nothing else is needed.
[CmdletBinding()]
param(
    [Parameter(Mandatory,Position=0)][string]$Source,
    # Not needed with Command.
    [string]$Compiler,
    # A rattle.exe, which then does all of it. Without it, there are two tools.
    [string]$Command,
    # Labels as in BUILD.bazel. library/std is always there.
    [string[]]$Crate = @(),
    [Parameter(Mandatory)][string]$Directory,
    # A rattle-arm64. Without it, there is one that this script makes when it is needed.
    [string]$BackEnd,
    # Leave out the executable.
    [switch]$MirOnly,
    # Use upstream's library, for a program that the compiler's interpreter runs.
    [switch]$ForLinux
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$win = $PSScriptRoot
$rattle = (Resolve-Path "$win/..").Path
. "$win/Tools.ps1"
. "$win/stage0/BootstrapGraph.ps1"
. "$win/stage0/BootstrapSources.ps1"
. "$win/native/Library.ps1"
. "$win/native/Compiler.ps1"
. "$win/native/Backend.ps1"
. "$win/native/First.ps1"
. "$win/native/command/Command.ps1"
. "$win/native/prove/Prover.ps1"
if ($ForLinux -and !$MirOnly) { throw '-ForLinux needs -MirOnly.' }
if ($Command -and $MirOnly) { throw 'A command writes no MIR here.' }
if (!$Command -and !$Compiler) { throw 'Give -Compiler or -Command.' }
$Source = (Resolve-Path -LiteralPath $Source).Path
if ($Command) { $Command = (Resolve-Path -LiteralPath $Command).Path } else { $Compiler = (Resolve-Path -LiteralPath $Compiler).Path }
$folder = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($Directory, $PWD.Path)).FullName
$main = [IO.Path]::GetFileNameWithoutExtension($Source).Replace('-','_')
$executable = "$folder/$main.exe"
# Only files of an earlier run of this script are here. If this one fails, none of them stays.
[void][IO.Directory]::CreateDirectory("$folder/mir")
Get-ChildItem -LiteralPath "$folder/mir" -File -Filter '*.mir' | Remove-Item
foreach ($old in $executable, "$executable.new") { if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old } }

# The compiler gets paths from the rattle folder, so that its output does not
# depend on where the repository is.
function Get-ShortPath([string]$Path) { [IO.Path]::GetRelativePath($rattle, $Path).Replace('\','/') }

# A compiler from Stage 0 builds for Linux, and any other counts a crate for Linux as
# one for Windows. Sources that Stage 0 builds too name both.
function Copy-ForNative([string]$From, [string]$To) {
    $text = [IO.File]::ReadAllText($From).Replace('#![targets("aarch64-windows", "x86_64-linux")]', '#![targets("x86_64-linux")]')
    [IO.File]::WriteAllText($To, $text)
}
if ((Split-Path $Source) -ceq (Resolve-Path "$win/stage0/bootstrap").Path) {
    # The path is the same for each generation, since it is in their MIR.
    [void][IO.Directory]::CreateDirectory("$win/build/native/app")
    $copy = "$win/build/native/app/$(Split-Path $Source -Leaf)"
    Copy-ForNative $Source $copy
    $Source = $copy
}

$replaced = @{}
$roots = @{}
if (!$ForLinux) {
    $windows = New-WindowsLibrary "$win/build/native/library"
    foreach ($label in $windows.Keys) { $roots[$label] = Get-ShortPath $windows[$label] }
}
$codegen = 'compiler/backend/codegen'
if ($Crate -match '^(compiler|windows)/') {
    $replaced = Get-ReplacedDependencies
    $stand = New-WindowsCodegen "$win/build/native/codegen"
    Copy-ForNative "$stand/lib.rt" "$stand/lib.rt"
    $roots[$codegen] = Get-ShortPath "$stand/lib.rt"
    # What checks proofs is about Linux, so its driver is upstream's.
    $proves = $Crate -contains 'compiler/proving/prover'
    if (!$proves) {
        $changed = New-WindowsCompiler "$win/build/native/compiler"
        foreach ($label in $changed.Keys) { $roots[$label] = Get-ShortPath $changed[$label] }
    }
    if ($Crate -like 'windows/*') {
        $copy = New-WindowsBackend "$win/build/native/backend"
        foreach ($label in $copy.Roots.Keys) { $roots[$label] = Get-ShortPath $copy.Roots[$label] }
        foreach ($label in $copy.Dependencies.Keys) { $replaced[$label] = $copy.Dependencies[$label] }
    }
    if ($Crate -contains 'compiler/cli') {
        $copy = if ($proves) { New-WindowsProver "$win/build/native/prover" $stand } else { New-WindowsCommand "$win/build/native/command" $stand }
        foreach ($label in $copy.Roots.Keys) { $roots[$label] = Get-ShortPath $copy.Roots[$label] }
        $replaced[$codegen] = @($replaced[$codegen]) + 'compiler/backend/link' + 'compiler/backend/runtime'
        $Source = $copy.Main
    }
}
$ordered = [ordered]@{}
foreach ($label in @('library/std') + $Crate) {
    foreach ($it in Get-BootstrapGraph $label $replaced) { $ordered[$it.Label] = $it }
}
function Get-CrateName([string]$Label) { ($Label -split '[:/]')[-1] }
$names = [Collections.Generic.List[string]]::new()
$lines = foreach ($it in $ordered.Values) {
    if ($names.Contains($it.Name)) { throw "Repeated crate name $($it.Name)." }
    $names.Add($it.Name)
    $file = if ($roots.ContainsKey($it.Label)) { $roots[$it.Label] } else { $it.Root }
    if (!$file) { throw "No source for $($it.Label)." }
    $kind = if ($it.Label -like 'library/*') { 'library' } else { 'crate' }
    '{0}|{1}|{2}|{3}' -f $it.Name, $file, $kind, (@($it.Dependencies | ForEach-Object { Get-CrateName $_ } | Select-Object -Unique) -join ',')
}
$needs = @('core','std') + @($Crate | ForEach-Object { Get-CrateName $_ }) | Select-Object -Unique
$lines = @($lines) + "$main|$(Get-ShortPath $Source)|crate|$($needs -join ',')"
$names.Add($main)
[IO.File]::WriteAllText("$folder/manifest.txt", ($lines -join "`n") + "`n")

function Invoke-Step([string]$Step, [scriptblock]$Command) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    & $Command | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "$Step failed ($LASTEXITCODE)." }
    Write-Host ('{0} took {1:n1} s' -f $Step, $clock.Elapsed.TotalSeconds)
}
if ($Command) {
    $library = @($ordered.Values | Where-Object Label -like 'library/*' | ForEach-Object Name) -join ','
    $words = foreach ($line in $lines) { $name, $file, $null, $below = $line.Split('|'); (@("$name=$file") + $below | Where-Object { $_ }) -join ',' }
    Push-Location $rattle
    # Invoke-Step has a Command of its own.
    $tool = $Command
    try { Invoke-Step 'rattle build' { & $tool build --unproved --crate-name $main --output (Get-ShortPath $executable) --library-crates $library @words 2>&1 } }
    finally { Pop-Location }
    return [pscustomobject]@{ Executable=$executable; Manifest="$folder/manifest.txt" }
}
Push-Location $rattle
try { Invoke-Step 'Rattle' { & $Compiler (Get-ShortPath "$folder/manifest.txt") (Get-ShortPath "$folder/mir") 2>&1 } }
finally { Pop-Location }

if ($MirOnly) { return [pscustomobject]@{ Mir="$folder/mir"; Manifest="$folder/manifest.txt" } }

if (!$BackEnd) { $BackEnd = Get-BackEnd $Compiler }
$files = $names | ForEach-Object { "$folder/mir/$_.mir" }
# It has its name when all of it is there.
Invoke-Step 'rattle-arm64' { & $BackEnd $main "$executable.new" @files 2>&1 }
Move-Item -LiteralPath "$executable.new" -Destination $executable
[pscustomobject]@{ Executable=$executable; Mir="$folder/mir"; Manifest="$folder/manifest.txt" }
