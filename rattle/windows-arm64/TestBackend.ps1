#requires -Version 7.4
# Test the back end in native/backend. Compiler is a rattle-build for Windows.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    # Names from native/tests/backend, without .rt.
    [string[]]$Only,
    # A rattle-arm64 to test. Without it, one is built.
    [string]$BackEnd
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
. "$PSScriptRoot/Tools.ps1"
$Compiler = (Resolve-Path -LiteralPath $Compiler).Path
$tests = "$PSScriptRoot/native/tests/backend"
$root = "$PSScriptRoot/build/native/backend-tests"
$codegen = 'compiler/backend/codegen'

function Build-Test([string]$Name, [string[]]$Crate = @()) {
    $built = & "$PSScriptRoot/BuildNative.ps1" "$tests/$Name.rt" -Compiler $Compiler -Crate $Crate -Directory "$root/$Name" 6>"$root/$Name.log"
    $built.Executable
}

# The words of the .text section of an object file.
function Read-Text([string]$Object) {
    $bytes = [IO.File]::ReadAllBytes($Object)
    $sections = [BitConverter]::ToUInt16($bytes, 2)
    for ($at = 20; $sections--; $at += 40) {
        if ([Text.Encoding]::ASCII.GetString($bytes, $at, 8).TrimEnd([char]0) -cne '.text') { continue }
        $size, $start = [BitConverter]::ToUInt32($bytes, $at + 16), [BitConverter]::ToUInt32($bytes, $at + 20)
        for ($it = 0; $it -lt $size; $it += 4) { '{0:x8}' -f [BitConverter]::ToUInt32($bytes, $start + $it) }
        return
    }
    throw "$Object has no .text."
}

# The encoder has to give the same words as clang's assembler.
function Test-Instructions {
    $program = Build-Test 'instructions' 'windows/encoder',"${codegen}/quick/ir:flat_ir",'compiler/backend/object'
    $said = @(& $program 2>"$root/instructions.err")
    if ($LASTEXITCODE -ne 0) { throw "instructions returned ${LASTEXITCODE}: $([IO.File]::ReadAllText("$root/instructions.err"))" }
    $pairs = foreach ($line in $said) {
        $words, $texts = $line -split ' \| ', 2
        $words, $texts = @(-split $words), @($texts -split '; ')
        if ($words.Count -ne $texts.Count) { throw "$line has $($words.Count) words." }
        for ($at = 0; $at -lt $words.Count; $at++) { [pscustomobject]@{ Word=$words[$at]; Text=$texts[$at] } }
    }
    [IO.File]::WriteAllLines("$root/instructions.s", @($pairs.Text))
    clang -c --target=aarch64-pc-windows-msvc '-march=armv8.1-a' "$root/instructions.s" -o "$root/instructions.obj"
    if ($LASTEXITCODE -ne 0) { throw 'clang refused the text.' }
    $wanted = @(Read-Text "$root/instructions.obj")
    if ($wanted.Count -ne $pairs.Count) { throw "clang made $($wanted.Count) words from $($pairs.Count) lines." }
    $wrong = @(for ($at = 0; $at -lt $wanted.Count; $at++) {
        if ($wanted[$at] -cne $pairs[$at].Word) { "$($pairs[$at].Text): $($pairs[$at].Word), but clang says $($wanted[$at])" }
    })
    if ($wrong) { throw "$($wrong.Count) instructions differ:`n$($wrong | Select-Object -First 20 | Join-String -Separator "`n")" }
    "$($pairs.Count) instructions agree with clang"
}

# An executable that a program makes by hand runs, and is the same each time.
function Test-Executable {
    $program = Build-Test 'executable' 'windows/encoder','windows/image',"${codegen}/quick/ir:flat_ir",'compiler/backend/object'
    $made = foreach ($name in 'first','second') {
        $path = "$root/executable-$name.exe"
        if (Test-Path $path) { Remove-Item $path }
        & $program $path
        if ($LASTEXITCODE -ne 0) { throw "executable returned $LASTEXITCODE." }
        $path
    }
    $said = (& $made[0]) -join "`n"
    if ($LASTEXITCODE -ne 12 -or $said -cne 'hello') { throw "It returned $LASTEXITCODE and printed: $said" }
    if ((Get-FileHash $made[0]).Hash -cne (Get-FileHash $made[1]).Hash) { throw 'It is different each time.' }
    $bytes = [IO.File]::ReadAllBytes($made[0])
    if ([BitConverter]::ToUInt32($bytes, [BitConverter]::ToInt32($bytes, 60) + 8) -ne 0) { throw 'It has a time stamp.' }
    "an executable of $($bytes.Length) bytes runs"
}

# Each operation on floats and vectors gives what a model says. The program makes an executable that
# runs them, and then looks at what that printed.
function Test-Operations {
    $program = Build-Test 'operations' 'windows/flat','windows/image',"${codegen}/quick/ir:flat_ir",'compiler/backend/object'
    $made, $results = "$root/operations-made.exe", "$root/operations.bin"
    & $program make $made 2>"$root/operations.err"
    if ($LASTEXITCODE -ne 0) { throw "operations returned ${LASTEXITCODE}: $([IO.File]::ReadAllText("$root/operations.err"))" }
    & $made > $results
    if ($LASTEXITCODE -ne 0) { throw "What it made returned $LASTEXITCODE." }
    $said = @(& $program check $results 2>"$root/operations.err")
    if ($LASTEXITCODE -ne 0) { throw "$($said -join "`n")`n$([IO.File]::ReadAllText("$root/operations.err"))" }
    $said -join "`n"
}

# A program from rattle-arm64 prints what the same one from rustc does.
function Test-Program([string]$Name) {
    $folder = [IO.Directory]::CreateDirectory("$root/source").FullName
    $source = [IO.File]::ReadAllText("$tests/$Name.rt")
    if ($Name -ceq 'large') {
        $arms = 0..2999 | ForEach-Object { "$_ => a.wrapping_mul($(7 * $_ + 1)) ^ b," } | Join-String -Separator "`n"
        $source = $source.Replace('4000 => a, // ARMS', $arms)
    }
    [IO.File]::WriteAllText("$folder/$Name.rt", $source)
    $built = & "$PSScriptRoot/BuildNative.ps1" "$folder/$Name.rt" -Compiler $Compiler -BackEnd (Get-BackEnd) -Directory "$root/$Name" 6>"$root/$Name.log"
    $said = ((& $built.Executable 2>"$root/$Name.err") -join "`n") + "`n"
    if ($LASTEXITCODE -ne 0) { throw "It returned ${LASTEXITCODE}: $([IO.File]::ReadAllText("$root/$Name.err"))" }
    $wanted = [IO.File]::ReadAllText("$tests/$Name.txt").Replace("`r", '')
    if ($said -cne $wanted) {
        $lines, $right = ($said -split "`n"), ($wanted -split "`n")
        $wrong = for ($at = 0; $at -lt $right.Count; $at++) { if ($lines[$at] -cne $right[$at]) { "$($lines[$at]), but should be $($right[$at])" } }
        throw "$(@($wrong).Count) lines differ:`n$($wrong | Select-Object -First 20 | Join-String -Separator "`n")"
    }
    "$((Get-Item $built.Executable).Length) bytes print the right $(($wanted -split "`n").Count - 1) lines"
}

# Builds a program with rattle-arm64, and returns what BuildNative.ps1 does.
function Build-Program([string]$Name) {
    & "$PSScriptRoot/BuildNative.ps1" "$tests/$Name.rt" -Compiler $Compiler -BackEnd (Get-BackEnd) -Directory "$root/$Name" 6>"$root/$Name.log"
}

# A program that needs what the back end lacks doesn't build, and the message names each function.
function Test-Refused {
    try { $built = Build-Program 'refused' } catch { $built = $null }
    if ($built) { throw 'It was built.' }
    $said = [IO.File]::ReadAllText("$root/refused.log")
    $upcast = 'it upcasts a `dyn`, or moves out of one'
    $reasons = @{ up=$upcast; eat=$upcast; wide='it has no code for one of its operations on vectors'
        rise='it uses [^ ]*, which is only known for any type, since it opens or upcasts a `dyn`' }
    foreach ($name in $reasons.Keys) {
        if ($said -cnotmatch "error: refused::$name[^ ]*: $($reasons[$name])") { throw "It says nothing of ${name}:`n$said" }
    }
    if (Test-Path "$root/refused/refused.exe") { throw 'It left an executable.' }
    'each unsupported function is named'
}

# Each way to stop has its message and its exit code.
function Test-Aborts {
    $program = (Build-Program 'aborts').Executable
    $ways = [ordered]@{ panic=132,'no 3'; bounds=132,'aborts.rt'; overflow=132,'aborts.rt'; stack=139,'stack overflow'; heap=132,'out of memory'; exit=7,''; other=0,'' }
    foreach ($way in $ways.Keys) {
        $code, $text = $ways[$way]
        $said = (& $program $way 2>"$root/aborts.err") -join "`n"
        $ended, $message = $LASTEXITCODE, [IO.File]::ReadAllText("$root/aborts.err")
        if ($ended -ne $code -or !$said.StartsWith('start') -or !$message.Contains($text)) { throw "$way returned $ended, and said: $said $message" }
    }
    "$($ways.Count) ways to end are right"
}

# Programs from upstream's generator do what the interpreter says. With these seeds, few have what the back end refuses.
function Test-Generated {
    $built = & "$PSScriptRoot/BuildNative.ps1" "$tests/generated.rt" -Compiler $Compiler -BackEnd (Get-BackEnd) `
        -Crate 'windows/program','windows/generator','compiler/backend/codegen','compiler/encoding','compiler/base' -Directory "$root/generated" 6>"$root/generated.log"
    $folder = "$root/generated/programs"
    if (Test-Path $folder) { Remove-Item $folder -Recurse }
    [void][IO.Directory]::CreateDirectory($folder)
    $made = 0..3 | ForEach-Object -ThrottleLimit 4 -Parallel {
        $PSNativeCommandUseErrorActionPreference = $false
        $program, $folder = $using:built.Executable, $using:folder
        $mir = "$using:root/generated/mir"
        $said = @(& $program $folder (1000000000 + 80 * $_) 80 "$mir/core.mir" "$mir/os.mir" 2>&1 | ForEach-Object { "$_" })
        if ($LASTEXITCODE -ne 0) { "FAILED: it returned $LASTEXITCODE after: $($said | Select-Object -Last 1)" }
        foreach ($line in $said) {
            $seed, $what = $line -split ' ', 2
            if ($what -cne 'built') { $line; continue }
            $start = [Diagnostics.ProcessStartInfo]@{ FileName="$folder/$seed.exe"; RedirectStandardOutput=$true; RedirectStandardError=$true }
            $run = [Diagnostics.Process]::Start($start)
            $message, $bytes = $run.StandardError.ReadToEndAsync(), [IO.MemoryStream]::new()
            $copied = $run.StandardOutput.BaseStream.CopyToAsync($bytes)
            if (!$run.WaitForExit(20000)) { $run.Kill(); "FAILED: $seed doesn't end"; continue }
            [void]$copied.Wait()
            # The file has the output and then the status, or 255 and 0 if the program is aborted.
            $wanted = [IO.File]::ReadAllBytes("$folder/$seed.out")
            if ($wanted.Length % 16 -eq 2) { $ends = $run.ExitCode -in 132,139 } else { $ends = $run.ExitCode -eq $wanted[-1] }
            $printed = [Convert]::ToHexString($bytes.ToArray())
            $right = [Convert]::ToHexString($wanted, 0, $wanted.Length - $wanted.Length % 16)
            if ($ends -and $printed -ceq $right) { 'same' } else { "FAILED: $seed returned $($run.ExitCode) and printed $($bytes.Length) bytes: $($message.Result)" }
        }
    }
    $wrong, $same = @($made -cmatch '^FAILED|interpreter$'), @($made -ceq 'same').Count
    if ($wrong) { throw "$($wrong.Count) differ:`n$($wrong | Select-Object -First 20 | Join-String -Separator "`n")" }
    if ($same -lt 290) { throw "Only $same of 320 were built:`n$($made -cne 'same' | Select-Object -First 20 | Join-String -Separator "`n")" }
    "$same of 320 programs do what the interpreter says, and the others are refused"
}

# rattle-arm64 itself, built by -BackEnd or by mir-native if that wasn't given.
function Get-BackEnd {
    if ($BackEnd) { return (Resolve-Path -LiteralPath $BackEnd).Path }
    $program = "$PSScriptRoot/build/native/rattle-arm64/rattle_arm64.exe"
    $sources = Get-ChildItem "$PSScriptRoot/native" -Recurse -File -Include '*.rt','*.ps1' | Where-Object FullName -notmatch 'tests'
    $newest = ($sources | Measure-Object LastWriteTimeUtc -Maximum).Maximum
    if (!(Test-Path $program) -or (Get-Item $program).LastWriteTimeUtc -lt $newest) {
        [void](& "$PSScriptRoot/BuildNative.ps1" "$PSScriptRoot/native/rattle-arm64.rt" -Compiler $Compiler -Crate $backendCrates `
            -Directory (Split-Path $program) 6>"$root/rattle-arm64.log")
    }
    $program
}
$backendCrates = 'windows/program','compiler/backend/codegen','compiler/encoding'

$all = [ordered]@{ instructions = { Test-Instructions }; executable = { Test-Executable }; operations = { Test-Operations }
    refused = { Test-Refused }; aborts = { Test-Aborts }; generated = { Test-Generated } }
foreach ($name in 'hello','integers','memory','pressure','large','statics','tables','calls','floats','long','atomics','threads','vectors') { $all[$name] = { Test-Program $name } }
if (!$Only) { $Only = @($all.Keys) }
[void][IO.Directory]::CreateDirectory($root)
$failed = 0
foreach ($name in $Only) {
    if (!$all.Contains($name)) { throw "No test $name." }
    try { Write-Host "${name}: $(& $all[$name])" } catch { $failed++; Write-Host "$name FAILED: $_" }
}
if ($failed) { throw "$failed back end tests failed." }
Write-Host 'Back end tests passed.'
