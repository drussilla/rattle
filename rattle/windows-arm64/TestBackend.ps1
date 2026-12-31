#requires -Version 7.4
# Test the back end in native/backend. Compiler is a rattle-build for Windows.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    # Names from native/tests/backend, without .rt.
    [string[]]$Only,
    # A rattle-arm64 to test. Without it, there is one that BuildNative.ps1 makes from the sources.
    [string]$BackEnd
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
. "$PSScriptRoot/Tools.ps1"
. "$PSScriptRoot/native/Library.ps1"
. "$PSScriptRoot/native/First.ps1"
$Compiler = (Resolve-Path -LiteralPath $Compiler).Path
$tests = "$PSScriptRoot/native/tests/backend"
$root = "$PSScriptRoot/build/native/backend-tests"
$codegen = 'compiler/backend/codegen'

function Build-Test([string]$Name, [string[]]$Crate = @()) {
    $built = & "$PSScriptRoot/BuildNative.ps1" "$tests/$Name.rt" -Compiler $Compiler -BackEnd $BackEnd -Crate $Crate -Directory "$root/$Name" 6>"$root/$Name.log"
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
    $built = & "$PSScriptRoot/BuildNative.ps1" "$folder/$Name.rt" -Compiler $Compiler -BackEnd $BackEnd -Directory "$root/$Name" 6>"$root/$Name.log"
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
    & "$PSScriptRoot/BuildNative.ps1" "$tests/$Name.rt" -Compiler $Compiler -BackEnd $BackEnd -Directory "$root/$Name" 6>"$root/$Name.log"
}

# A program that needs what the back end lacks doesn't build, and the message names each function.
function Test-Refused {
    $said = Get-Refusal 'refused'
    $large = "a variable's type is over 16 MiB"
    $reasons = @{ value=$large; hidden=$large; room='it misses a limit on liveness or on its frame' }
    foreach ($name in $reasons.Keys) {
        if ($said -cnotmatch "error: refused::$name[^ ]*: $($reasons[$name])") { throw "It says nothing of ${name}:`n$said" }
    }
    'each unsupported function is named'
}

# What the back end says of a program that it doesn't build. An executable from before doesn't stay.
function Get-Refusal([string]$Name) {
    [void][IO.Directory]::CreateDirectory("$root/$Name")
    [IO.File]::WriteAllText("$root/$Name/$Name.exe", 'old')
    try { $built = Build-Program $Name } catch { $built = $null }
    if ($built) { throw "$Name was built." }
    if (Test-Path "$root/$Name/*.exe*") { throw "$Name left an executable." }
    [IO.File]::ReadAllText("$root/$Name.log")
}

# What no executable has code for, or not one of a sensible size, is refused in a moment.
function Test-Endless {
    $reasons = [ordered]@{ endless='endless::impl-Step-for-More-T::step: a method behind its `dyn` is too deep'
        deeper='code that opens a `dyn` puts ever more types behind one'
        crowded='crowded::crowd: it opens a `dyn` too often' }
    foreach ($name in $reasons.Keys) {
        $said = Get-Refusal $name
        if (!$said.Contains($reasons[$name])) { throw "It says of ${name}:`n$said" }
    }
    'types that nest without end, and too many of them, are refused'
}

# Programs of upstream that need what its quick generator declines. Those without a file print nothing.
function Test-Upstream {
    $programs = 'arrays/filled/src/main','dialect/dyn_bindings/src/main','dialect/raw_writes/src/main','language/plain_drops/bounds',
        'language/plain_drops/projected','language/hidden/copied/src/main','language/hidden/copy_brings_drop/src/main',
        'language/hidden/families/src/main','language/hidden/held/src/main','language/hidden/stores/src/main','library/formatting/arguments/forwarding','library/simd/faithful','library/simd/integers',
        'library/slots/large_elements','library/traits/constants','library/trees/long_lawful_array'
    $upstream = "$PSScriptRoot/../tests"
    [void][IO.Directory]::CreateDirectory("$root/upstream")
    $wrong = $programs | ForEach-Object -ThrottleLimit 4 -Parallel {
        $PSNativeCommandUseErrorActionPreference = $false
        $program = $_
        $folder = "$using:root/upstream/$($_ -replace '/', '-')"
        try {
            $source = Get-Item "$using:upstream/$_.r[st]"
            $built = & "$using:PSScriptRoot/BuildNative.ps1" $source.FullName -Compiler $using:Compiler -BackEnd $using:BackEnd -Directory $folder 6>"$folder.log"
        } catch { return "$program isn't built: $([IO.File]::ReadAllText("$folder.log"))" }
        $said = (@(& $built.Executable 2>"$folder.err") | ForEach-Object { "$_`n" }) -join ''
        if ($LASTEXITCODE -ne 0) { return "$_ returned ${LASTEXITCODE}: $([IO.File]::ReadAllText("$folder.err"))" }
        $files = "$_.stdout", "$(Split-Path (Split-Path $_))/stdout", "$(Split-Path (Split-Path $_))/expected.txt" | ForEach-Object { "$using:upstream/$_" }
        $file = $files | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
        $wanted = if ($file) { [IO.File]::ReadAllText($file).Replace("`r", '') } else { '' }
        if ($said -cne $wanted) { "$_ printed`n$said" }
    }
    if ($wrong) { throw ($wrong -join "`n") }
    "$($programs.Count) are right"
}

function Test-Huge {
    $said = Get-Refusal 'huge'
    if (!$said.Contains('the executable is too large')) { throw "It says:`n$said" }
    '5 GiB of zeros are refused'
}

# When Get-BackEnd makes a new rattle-arm64. A small world stands in for the compiler: a tool is a file that says
# what made it.
function Test-Fresh {
    $world = "$root/fresh"
    if (Test-Path $world) { Remove-Item $world -Recurse }
    foreach ($folder in 'compiler/mir/src','library/core/src','windows-arm64/native/backend','windows-arm64/native/tests') {
        [void][IO.Directory]::CreateDirectory("$world/$folder")
        [IO.File]::WriteAllText("$world/$folder/lib.rt", '1')
    }
    $made = [Collections.Generic.List[string]]::new()
    # Whether the first one misunderstands the compiler, so that each one that comes from it is different.
    $state = @{ Broken = $false }
    function New-FirstBackEnd([string]$Compiler, [string]$Program) {
        $made.Add('first')
        [void][IO.Directory]::CreateDirectory((Split-Path $Program))
        [IO.File]::WriteAllText($Program, 'first')
    }
    function Build-BackEnd([string]$Compiler, [string]$Directory, [hashtable]$How) {
        $made.Add('built')
        [void][IO.Directory]::CreateDirectory($Directory)
        [IO.File]::WriteAllText("$Directory/rattle_arm64.exe", "by $([IO.File]::ReadAllText($How.BackEnd))")
        [pscustomobject]@{ Executable="$Directory/rattle_arm64.exe"; Mir=$Directory }
    }
    function Invoke-BackEnd([string]$Tool, [string]$Mir, [string]$Program) {
        $text = if ($state.Broken) { "by $([IO.File]::ReadAllText($Tool))" } else { 'right' }
        [IO.File]::WriteAllText($Program, $text)
    }
    function Assert-Made([string]$When, [string]$Wanted) {
        $made.Clear()
        $program = Get-BackEnd 'compiler' $world "$world/built"
        if ("$made" -cne $Wanted) { throw "$When, it made '$made', not '$Wanted'." }
        if ([IO.File]::ReadAllText($program) -cne 'right') { throw "$When, the result isn't what the new one makes." }
    }
    Assert-Made 'At first' 'first built'
    Assert-Made 'With nothing new' ''
    foreach ($file in 'compiler/mir/src/lib.rt','library/core/src/lib.rt','windows-arm64/native/backend/lib.rt') {
        [IO.File]::WriteAllText("$world/$file", '22')
        Assert-Made "After a change of $file" 'built'
    }
    [IO.File]::WriteAllText("$world/windows-arm64/native/tests/lib.rt", '22')
    Assert-Made 'After a change of a test' ''
    # This one is older than the last build.
    [IO.File]::WriteAllText("$world/library/core/src/lib.rt", '333')
    (Get-Item "$world/library/core/src/lib.rt").LastWriteTimeUtc = [datetime]'2020-01-01'
    Assert-Made 'After an older file came back' 'built'
    Remove-Item "$world/library/core/src/lib.rt"
    Assert-Made 'Without a file' 'built'
    $state.Broken = $true
    [IO.File]::WriteAllText("$world/compiler/mir/src/lib.rt", '4444')
    foreach ($time in 'Once', 'Again') {
        $said = try { [void](Get-BackEnd 'compiler' $world "$world/built"); '' } catch { "$_" }
        if (!$said.Contains('built/first')) { throw "$time with a broken first one, it says '$said'." }
    }
    'it is made when a source changes, and has to make itself again'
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
    $built = & "$PSScriptRoot/BuildNative.ps1" "$tests/generated.rt" -Compiler $Compiler -BackEnd $BackEnd `
        -Crate 'windows/program','windows/generator','compiler/backend/codegen','compiler/encoding','compiler/base' -Directory "$root/generated" 6>"$root/generated.log"
    $folder = "$root/generated/programs"
    if (Test-Path $folder) { Remove-Item $folder -Recurse }
    [void][IO.Directory]::CreateDirectory($folder)
    $made = 0..3 | ForEach-Object -ThrottleLimit 4 -Parallel {
        $PSNativeCommandUseErrorActionPreference = $false
        $program, $folder = $using:built.Executable, $using:folder
        $mir = "$using:root/generated/mir"
        # A quarter of the second ones open `dyn`s, up to three inside of each other. Many of those have what is refused.
        $said = foreach ($range in @((1000000000 + 80 * $_), 80), @((2000000000 + 40 * $_), 40)) {
            & $program $folder $range[0] $range[1] "$mir/core.mir" "$mir/os.mir" 2>&1 | ForEach-Object { "$_" }
            if ($LASTEXITCODE -ne 0) { "FAILED: it returned $LASTEXITCODE for the programs from $($range[0])" }
        }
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
    if ($same -lt 415) { throw "Only $same of 480 were built:`n$($made -cne 'same' | Select-Object -First 20 | Join-String -Separator "`n")" }
    "$same of 480 programs do what the interpreter says, and the others are refused"
}

if (!$BackEnd) { $BackEnd = Get-BackEnd $Compiler }
$BackEnd = (Resolve-Path -LiteralPath $BackEnd).Path

$all = [ordered]@{ instructions = { Test-Instructions }; executable = { Test-Executable }; operations = { Test-Operations }
    refused = { Test-Refused }; endless = { Test-Endless }; upstream = { Test-Upstream }; huge = { Test-Huge }; fresh = { Test-Fresh }; aborts = { Test-Aborts }; generated = { Test-Generated } }
foreach ($name in 'hello','integers','memory','pressure','large','statics','tables','calls','floats','long','atomics','threads','vectors','lanes','openings','nested','constants') { $all[$name] = { Test-Program $name } }
if (!$Only) { $Only = @($all.Keys) }
[void][IO.Directory]::CreateDirectory($root)
$failed = 0
foreach ($name in $Only) {
    if (!$all.Contains($name)) { throw "No test $name." }
    try { Write-Host "${name}: $(& $all[$name])" } catch { $failed++; Write-Host "$name FAILED: $_" }
}
if ($failed) { throw "$failed back end tests failed." }
Write-Host 'Back end tests passed.'
