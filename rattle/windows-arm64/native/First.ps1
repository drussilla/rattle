# Finds rattle-arm64, or makes it. The first one has no other back end to make it. So the compiler's interpreter
# runs its MIR once, with upstream's library, whose few Linux calls the interpreter answers. That takes long.

# Later ones are made by the first, so a mistake in the back end's sources can't leave a tool that is broken.
function Get-BackEnd([string]$Compiler) {
    $native = "$PSScriptRoot/../build/native"
    $program = "$native/rattle-arm64/rattle_arm64.exe"
    $sources = Get-ChildItem $PSScriptRoot -Recurse -File -Include '*.rt','*.ps1' | Where-Object FullName -notmatch '[\\/]tests[\\/]'
    $newest = ($sources | Measure-Object LastWriteTimeUtc -Maximum).Maximum
    Invoke-Alone $program {
        $first = "$native/first/rattle_arm64.exe"
        if (!(Test-Path $first)) { New-FirstBackEnd $Compiler $first }
        if (!(Test-Path $program) -or (Get-Item $program).LastWriteTimeUtc -lt $newest) {
            [void](Build-BackEnd $Compiler "$native/rattle-arm64" @{ BackEnd=$first })
        }
    }
    (Resolve-Path -LiteralPath $program).Path
}

function Build-BackEnd([string]$Compiler, [string]$Directory, [hashtable]$How) {
    & "$PSScriptRoot/../BuildNative.ps1" "$PSScriptRoot/rattle-arm64.rt" -Compiler $Compiler -Directory $Directory `
        -Crate 'windows/program','compiler/backend/codegen','compiler/encoding' @How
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
    Write-Host 'The interpreter makes the first rattle-arm64. That happens once, and takes about half an hour.'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $made = "$folder/made.exe"
    & $Compiler --interpret rattle_arm64 "$folder/input.bin" $made @((Get-ChildItem "$($runs.Mir)/*.mir").FullName) 2>&1 | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "The interpreter failed ($LASTEXITCODE)." }
    Move-Item -LiteralPath $made -Destination $Program
    Write-Host ('It took {0:n0} minutes.' -f $clock.Elapsed.TotalMinutes)
}
