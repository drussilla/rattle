#requires -Version 7.4
# Build rattle-prove.exe, which checks contracts and proofs, and the antt.dll that it needs. Command is a rattle.exe.
# AnTT is a Rust program, so this needs cargo too, and up to 8 GB of memory.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Command,
    # It gets both files, and nothing else, so it can be copied anywhere.
    [string]$Directory = "$PSScriptRoot/build/prove",
    [string]$Toolchain = 'stable-aarch64-pc-windows-gnullvm',
    [ValidateRange(1,64)][int]$Jobs = 4
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$win = $PSScriptRoot
$rattle = (Resolve-Path "$win/..").Path
. "$win/stage0/BootstrapSources.ps1"
. "$win/native/Library.ps1"
. "$win/native/prove/Prover.ps1"
$Command = (Resolve-Path -LiteralPath $Command).Path
$folder = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($Directory, $PWD.Path)).FullName
$work = [IO.Directory]::CreateDirectory("$win/build/native/prove-build/$([IO.Path]::GetFileName($folder))").FullName
foreach ($file in 'rattle-prove.exe','antt.dll') { if (Test-Path -LiteralPath "$folder/$file") { Remove-Item -LiteralPath "$folder/$file" } }

$crates = 'compiler/cli','compiler/driver','compiler/engine','compiler/encoding','compiler/elaborate','compiler/limits','compiler/types',
    'compiler/backend/link/versions:link_versions','compiler/backend/bodies:mir_library','compiler/backend/codegen',
    'compiler/backend/abi/ffi/adapters','compiler/backend/abi/layout','compiler/backend/object','compiler/backend/runtime','compiler/pool','compiler/pool/parallel','compiler/resolve',
    'compiler/mir','compiler/base','compiler/antt','compiler/proving/known-logic:known_logic','compiler/proving/statements',
    'compiler/proving/goals','compiler/proving/prover'
$built = & "$win/BuildNative.ps1" "$win/native/prove/rattle-prove.rt" -Command $Command -Crate $crates -Directory $work

# The shims are written from the same sources, given the interfaces of what is below.
$rows = [ordered]@{}
foreach ($line in [IO.File]::ReadAllLines($built.Manifest)) {
    $name, $root, $kind, $below = $line.Split('|')
    $rows[$name] = @{ Root = $root; Kind = $kind; Below = @($below -split ',' | Where-Object { $_ }) }
}
$library = @($rows.Keys | Where-Object { $rows[$_].Kind -ceq 'library' }) -join ','
$needed = [Collections.Generic.HashSet[string]]::new()
function Add-Needed([string]$Name) { if ($needed.Add($Name)) { foreach ($it in $rows[$Name].Below) { Add-Needed $it } } }
Add-Needed 'antt'
$interfaces = [IO.Directory]::CreateDirectory("$work/interfaces").FullName
Push-Location $rattle
try {
    foreach ($name in @($rows.Keys | Where-Object { $needed.Contains($_) })) {
        $words = @('--crate-name',$name,'--library-crates',$library) +
            @(foreach ($it in $rows[$name].Below) { '--interface',"$interfaces/$it.rti",'--codegen-interface',"$interfaces/$it.rtc" })
        if ($name -ceq 'antt') { & $Command shims --output "$work/shims.rs" @words $rows[$name].Root }
        else { & $Command interface --output "$interfaces/$name.rti" --codegen-output "$interfaces/$name.rtc" @words $rows[$name].Root }
        if ($LASTEXITCODE -ne 0) { throw "The interface of $name failed." }
    }
} finally { Pop-Location }

New-AnttWorkspace "$win/build/native/antt" "$work/shims.rs"
$clock = [Diagnostics.Stopwatch]::StartNew()
Push-Location "$win/build/native/antt"
try {
    $options = '--release','--jobs',$Jobs,'--target-dir',"$win/build/native/cargo"
    & cargo "+$Toolchain" build @options
    if ($LASTEXITCODE -ne 0) { throw 'cargo failed.' }
    # Those of allocator.rs, which take no other build of antt.
    & cargo "+$Toolchain" test --lib --package antt @options
    if ($LASTEXITCODE -ne 0) { throw 'The tests of antt.dll failed.' }
} finally { Pop-Location }
Write-Host ('antt.dll took {0:n1} s' -f $clock.Elapsed.TotalSeconds)
Copy-Item -LiteralPath "$win/build/native/cargo/release/antt.dll" -Destination "$folder/antt.dll"
Copy-Item -LiteralPath $built.Executable -Destination "$folder/rattle-prove.exe"
[pscustomobject]@{ Executable="$folder/rattle-prove.exe"; Library="$folder/antt.dll"; Manifest=$built.Manifest }
