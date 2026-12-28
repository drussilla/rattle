# Finds rattle-arm64, or makes it. The first one has no other back end to make it. So the compiler's interpreter
# runs its MIR once, with upstream's library, whose few Linux calls the interpreter answers. That takes long.

# Later ones start with the first, so a mistake in the back end's sources can't leave a tool that is broken. It makes
# one, which makes the next, and that has to make itself again. So the result is what its own sources say, and a first
# one that misunderstands what the compiler writes now doesn't go unnoticed.
function Get-BackEnd([string]$Compiler, [string]$Rattle = "$PSScriptRoot/../..", [string]$Native = "$PSScriptRoot/../build/native") {
    $program = "$Native/rattle-arm64/rattle_arm64.exe"
    $sources = Get-SourceState $Rattle
    $known = "$Native/rattle-arm64/sources.txt"
    Invoke-Alone $program {
        $first = "$Native/first/rattle_arm64.exe"
        if (!(Test-Path $first)) { New-FirstBackEnd $Compiler $first }
        if (!(Test-Path $program) -or !(Test-Path $known) -or [IO.File]::ReadAllText($known) -cne $sources) {
            $folder = "$Native/rattle-arm64"
            try {
                $built = Build-BackEnd $Compiler "$folder/new" @{ BackEnd=$first }
                Invoke-BackEnd $built.Executable $built.Mir "$folder/next.exe"
                Invoke-BackEnd "$folder/next.exe" $built.Mir "$folder/again.exe"
                if ((Get-FileHash "$folder/next.exe").Hash -cne (Get-FileHash "$folder/again.exe").Hash) { throw 'The new rattle-arm64 made another one from its own sources.' }
            } catch {
                throw "$_`nIf the sources are right, the first rattle-arm64 is too old for this compiler. Give -BackEnd, or delete $Native/first, and it is made again. That takes half an hour, or two hours if Stage 0 made the compiler."
            }
            Remove-Item "$folder/again.exe"
            Move-Item "$folder/next.exe" $program -Force
            [IO.File]::WriteAllText($known, $sources)
        }
    }
    (Resolve-Path -LiteralPath $program).Path
}

# This changes with every source that the back end is from: upstream's compiler and library, and what is here.
function Get-SourceState([string]$Rattle) {
    $lines = foreach ($folder in 'compiler','library','windows-arm64/native') {
        $root = [IO.DirectoryInfo]::new([IO.Path]::GetFullPath("$Rattle/$folder", $PWD.Path))
        foreach ($file in $root.EnumerateFiles('*', 'AllDirectories')) {
            $path = $file.FullName.Substring($root.FullName.Length)
            if ($file.Extension -notin '.rt','.ps1','.txt' -or $path -match '[\\/]tests[\\/]') { continue }
            "$folder$path|$($file.Length)|$($file.LastWriteTimeUtc.Ticks)"
        }
    }
    Get-TextHash (($lines | Sort-Object) -join "`n")
}

function Build-BackEnd([string]$Compiler, [string]$Directory, [hashtable]$How) {
    & "$PSScriptRoot/../BuildNative.ps1" "$PSScriptRoot/rattle-arm64.rt" -Compiler $Compiler -Directory $Directory `
        -Crate 'windows/program','compiler/backend/codegen','compiler/encoding' @How
}

function Invoke-BackEnd([string]$Tool, [string]$Mir, [string]$Program) {
    $PSNativeCommandUseErrorActionPreference = $false
    & $Tool rattle_arm64 $Program @((Get-ChildItem "$Mir/*.mir").FullName) 2>&1 | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed ($LASTEXITCODE)." }
}

function New-FirstBackEnd([string]$Compiler, [string]$Program) {
    $folder = Split-Path $Program
    # What runs, and what it reads: the same program for Linux and for Windows.
    $runs = Build-BackEnd $Compiler "$folder/linux" @{ MirOnly=$true; ForLinux=$true }
    $reads = Build-BackEnd $Compiler "$folder/windows" @{ MirOnly=$true }
    $entry = [IO.File]::Create("$folder/input.bin")
    try {
        $entry.Write([Text.Encoding]::ASCII.GetBytes("rattle_arm64`n"))
        foreach ($file in Get-ChildItem "$($reads.Mir)/*.mir" | Sort-Object Name) { $entry.Write([IO.File]::ReadAllBytes($file.FullName)) }
    } finally { $entry.Dispose() }
    Write-Host 'The interpreter makes the first rattle-arm64. That happens once. It takes half an hour, or two hours if Stage 0 made the compiler.'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $made = "$folder/made.exe"
    & $Compiler --interpret rattle_arm64 "$folder/input.bin" $made @((Get-ChildItem "$($runs.Mir)/*.mir").FullName) 2>&1 | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "The interpreter failed ($LASTEXITCODE)." }
    Move-Item -LiteralPath $made -Destination $Program
    Write-Host ('It took {0:n0} minutes.' -f $clock.Elapsed.TotalMinutes)
}
