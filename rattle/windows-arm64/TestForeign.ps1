#requires -Version 7.4
# Test programs that call Rust. Command is a rattle.exe. Rust's code goes into a DLL, so this needs rustc.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Command,
    [string]$Toolchain = 'stable-aarch64-pc-windows-gnullvm'
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$Command = (Resolve-Path -LiteralPath $Command).Path
$root = [IO.Directory]::CreateDirectory("$PSScriptRoot/build/native/foreign-tests").FullName
# Only this script writes here.
Get-ChildItem -LiteralPath $root | Remove-Item -Recurse -Force

function Invoke-Tool([string]$Program, [string[]]$Words) {
    $said = (& $Program @Words 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "$Program $Words returned $($LASTEXITCODE):`n$said" }
    $said
}

# Builds a program beside the DLL that has its shims, which has the program's name.
function Build-Foreign([string]$Name, [string]$Source, [string]$Helpers) {
    $folder = [IO.Directory]::CreateDirectory("$root/$Name").FullName
    $library = "$(Split-Path $Command)/library"
    [void](Invoke-Tool $Command @('build','--unproved','--crate-name',$Name,'--output',"$folder/$Name.exe","$Name=$Source,core,std"))
    $words = @('--library-crates','core,os,access,global,alloc,heap,std')
    $below = @()
    foreach ($line in [IO.File]::ReadAllLines("$library/crates.txt")) {
        $crate, $needs = ($line -split '=')[0], @(($line -split ',') | Select-Object -Skip 1)
        $given = foreach ($it in $needs) { '--interface',"$folder/$it.rti",'--codegen-interface',"$folder/$it.rtc" }
        [void](Invoke-Tool $Command (@('interface','--crate-name',$crate,'--output',"$folder/$crate.rti",'--codegen-output',"$folder/$crate.rtc") + $words + $given + "$library/$(($line -split '[=,]')[1])"))
        $below += '--interface',"$folder/$crate.rti",'--codegen-interface',"$folder/$crate.rtc"
    }
    [void](Invoke-Tool $Command (@('shims','--crate-name',$Name,'--output',"$folder/shims.rs") + $words + $below + $Source))
    $rust = "+$Toolchain"
    [void](Invoke-Tool 'rustc' @($rust,'--edition','2024','-O','--crate-type','rlib','--crate-name','helpers','-o',"$folder/libhelpers.rlib",$Helpers))
    [void](Invoke-Tool 'rustc' @($rust,'--edition','2024','-O','--crate-type','cdylib','--crate-name',$Name,'--extern',"helpers=$folder/libhelpers.rlib",'-o',"$folder/$Name.dll","$folder/shims.rs"))
    "$folder/$Name.exe"
}

$own = Build-Foreign 'foreign' "$PSScriptRoot/native/tests/foreign/foreign.rt" "$PSScriptRoot/native/tests/foreign/helpers.rs"
if ((Invoke-Tool $own @()) -cne 'right') { throw 'foreign printed something else.' }
Write-Host 'Arguments on the stack and short results are right.'
$upstream = Build-Foreign 'rust' "$PSScriptRoot/../tests/ffi/rust/src/main.rt" "$PSScriptRoot/../tests/ffi/rust/helpers.rs"
[void](Invoke-Tool $upstream @())
Write-Host "Upstream's test of Rust passes."

# Without the DLL, Windows doesn't start it.
Move-Item -LiteralPath "$root/foreign/foreign.dll" -Destination "$root/foreign/away.dll"
$null = & $own 2>&1
if ($LASTEXITCODE -eq 0) { throw 'It ran without its DLL.' }
Write-Host 'Foreign tests passed.'
# That program left its code, which is no failure of this script.
exit 0
