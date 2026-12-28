#requires -Version 7.4
# Build rattle.exe and the library beside it. Give the rattle-build.exe of a finished
# SelfBuild.ps1 as Compiler, or a rattle.exe that this script made as Command.
[CmdletBinding()]
param(
    [string]$Compiler,
    [string]$BackEnd,
    [string]$Command,
    # It gets rattle.exe and library, and nothing else, so it can be copied anywhere.
    [string]$Directory = "$PSScriptRoot/build/command"
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$folder = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($Directory, $PWD.Path)).FullName
$work = "$PSScriptRoot/build/native/command-build/$([IO.Path]::GetFileName($folder))"
$crates = 'compiler/cli','compiler/driver','compiler/driver/files','compiler/engine','compiler/encoding','compiler/limits',
    'compiler/backend/link/versions:link_versions','compiler/backend/bodies:mir_library','compiler/backend/codegen',
    'compiler/backend/object','compiler/backend/runtime','compiler/pool','compiler/pool/parallel','compiler/resolve',
    'compiler/interpreter','compiler/mir','compiler/base','windows/program'
$built = & "$PSScriptRoot/BuildNative.ps1" "$PSScriptRoot/native/command/rattle/rattle.rt" -Compiler $Compiler -BackEnd $BackEnd -Command $Command -Crate $crates -Directory $work

# A copy of what the library's crates were just built from.
$library = "$folder/library"
if (Test-Path -LiteralPath $library) {
    if (!(Test-Path -LiteralPath "$library/crates.txt")) { throw "$library is there, and isn't one that this script made." }
    Remove-Item -LiteralPath $library -Recurse
}
$lines = foreach ($line in [IO.File]::ReadAllLines($built.Manifest)) {
    $name, $root, $kind, $below = $line.Split('|')
    if ($kind -cne 'library') { continue }
    $from = Split-Path "$PSScriptRoot/../$root"
    foreach ($file in Get-ChildItem -LiteralPath $from -File -Recurse -FollowSymlink | Where-Object Extension -in '.rt','.rs') {
        $to = "$library/$name/$([IO.Path]::GetRelativePath($from, $file.FullName))"
        [void][IO.Directory]::CreateDirectory((Split-Path $to))
        [IO.File]::Copy($file.FullName, $to)
    }
    (@("$name=$name/lib.rt") + $below | Where-Object { $_ }) -join ','
}
[IO.File]::WriteAllText("$library/crates.txt", ($lines -join "`n") + "`n")
Copy-Item -LiteralPath $built.Executable -Destination "$folder/rattle.exe"
[pscustomobject]@{ Executable="$folder/rattle.exe"; Library=$library; Manifest=$built.Manifest }
