#requires -Version 7.4
# Test what BuildProver.ps1 made: it proves a crate, and refuses wrong versions of it. Whole also proves the standard
# library and a program, and refuses wrong versions of that. That needs up to 10 GB of memory with one thread, and more with more.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Prover, [switch]$Whole, [ValidateRange(1,64)][int]$Threads = 4)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$Prover = (Resolve-Path -LiteralPath $Prover).Path
$sift = "$PSScriptRoot/native/tests/prove/sift"
$root = [IO.Directory]::CreateDirectory("$PSScriptRoot/build/native/prove-tests").FullName
# Only this script writes here.
Get-ChildItem -LiteralPath $root | Remove-Item -Recurse -Force

# Runs Prove.ps1, and returns whether it passed and all that it said.
function Invoke-Prove([string[]]$Words) {
    $said = (& pwsh -NoProfile -File "$PSScriptRoot/Prove.ps1" @Words -Prover $Prover -Threads $Threads 2>&1 | ForEach-Object { "$_" }) -join "`n"
    [pscustomobject]@{ Passed = $LASTEXITCODE -eq 0; Said = $said }
}
function Assert-Proved([string]$What, [string[]]$Words, [string]$Says) {
    $it = Invoke-Prove $Words
    if (!$it.Passed -or !$it.Said.Contains($Says)) { throw "$What should pass and say `"$Says`", but:`n$($it.Said)" }
    Write-Host "$What passes."
}
# It has to fail in the step whose job that is, and for the reason given. Edit is a file, a text there and what replaces it.
function Assert-Refused([string]$What, [string[]]$Edit, [string]$Step, [string]$Reason, [string]$Crate = $sift, [switch]$Whole) {
    $name = Split-Path $Crate -Leaf
    $copy = "$root/$([IO.Path]::GetRandomFileName())/$name"
    [void][IO.Directory]::CreateDirectory((Split-Path $copy))
    Copy-Item -LiteralPath $Crate -Destination $copy -Recurse
    $text = [IO.File]::ReadAllText("$copy/$($Edit[0])")
    $text = $text.ReplaceLineEndings("`n")
    if ($text.Split($Edit[1]).Count -ne 2) { throw "$($Edit[0]) should have this once: $($Edit[1])" }
    [IO.File]::WriteAllText("$copy/$($Edit[0])", $text.Replace($Edit[1], $Edit[2]))
    $it = Invoke-Prove (@($copy) + @(if ($Whole) { '-Whole' }))
    if ($it.Passed) { throw "$What was accepted:`n$($it.Said)" }
    if (!$it.Said.Contains("The $Step step of $name failed.") -or !$it.Said.Contains($Reason)) { throw "$What was refused for another reason:`n$($it.Said)" }
    Write-Verbose $it.Said
    Write-Host "$What is refused."
}

& "$PSScriptRoot/native/tests/prove/TestCrates.ps1"
Assert-Proved 'A right crate' $sift 'sift is proved for x86-64 Linux, if the contracts of'
# The code no longer does what its contract says.
Assert-Refused 'Wrong code' @('src/lib.rt', 'if x < limit {', 'if x <= limit {') 'theorem' 'goal loop-x-preserved'
Assert-Refused 'A false contract' @('src/lib.rt', 'ensures miss { result ≡ None → (i : ℕ) → item_at items.now i ≢ Some key }',
    'ensures miss { result ≡ None → (i : ℕ) → item_at items.now i ≡ Some key }') 'theorem' 'find-returns-clause-miss known _ i found = grind'
Assert-Refused 'A panic' @('src/lib.rt', 'while i < items.len() {', 'while i <= items.len() {') 'theorem' 'goal in_bounds-items'
Assert-Refused 'A wrong invariant' @('proofs/Invariants.antt', 'loop-i-measure = λ now. length now.items - now.i;', 'loop-i-measure = λ now. now.i;') 'theorem' 'goal loop-i-smaller'
Assert-Refused 'A hole' @('proofs/Lib.antt', 'grind (elements, known.loop-i.invariant i)', '?left') 'theorem' 'this hole needs'
Assert-Refused 'An axiom' @('proofs/Lib.antt', "pub find-returns-clause-miss {𝓁} : find-returns-clause-miss-goal {𝓁}`nfind-returns-clause-miss known _ i found = grind (elements, known.loop-i.invariant i)",
    "axiom anything {𝓁} : {A : Type 𝓁} → A`npub find-returns-clause-miss {𝓁} : find-returns-clause-miss-goal {𝓁}`nfind-returns-clause-miss known _ i found = anything") 'theorem' 'this rests on the axiom'
Assert-Refused 'A spec with a type error' @('specs/Lib.antt', 'below _ [] = []', 'below _ [] = 0') 'contracts' 'below _ [] = 0'

# What a verdict takes for a program that calls foreign code. These are refused before any file is read.
function Assert-Words([string]$What, [string[]]$Words, [string]$Reason) {
    $said = (& $Prover @Words 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -eq 0 -or !$said.Contains($Reason)) { throw "$What should be refused with `"$Reason`", but:`n$said" }
    Write-Host "$What is refused."
}
$verdict = 'verdict','--crate-name','app','--output',"$root/app.verdict"
Assert-Words 'An image' ($verdict + '--image' + "$root/image" + '--axiom' + 'app::abs' + 'app.theorem') 'takes no `--image`'
Assert-Words 'A theorem with a foreign axiom' @('theorem','--crate-name','app','--output',"$root/app.theorem",'--axiom','app::abs','main.rt') 'only a verdict takes an `--axiom` for foreign code'
Assert-Words 'MIR with a foreign axiom' ($verdict + '--mir' + '--axiom' + 'app::abs' + 'app.theorem') 'with no `--axiom` for foreign code'
Assert-Words 'Another processor with a foreign axiom' ($verdict + '--processor' + 'x86-64-v4+vbmi2+vnni+vpopcntdq' + '--axiom' + 'app::abs' + 'app.theorem') 'with no `--axiom` for foreign code'

if ($Whole) {
    Assert-Proved 'The standard library' @("$PSScriptRoot/../library/std", '-Whole') 'std and all below it are proved for x86-64 Linux.'
    $cat = "$PSScriptRoot/../tests/programs/cat"
    # After a failed write, its contract wants 1.
    Assert-Refused 'A wrong program' @('src/main.rt', 'Err(_) => 1,', 'Err(_) => 2,') 'theorem' 'known.match-copy.value 2` (found)' $cat
    Assert-Proved 'A program' @($cat, '-Whole') 'cat has a verdict'
    $same = "$PSScriptRoot/../tests/programs/asm_identity"
    Assert-Proved 'A program with machine code' @($same, '-Whole') 'asm_identity has a verdict'
    # The value is in another register, so this code gives what its contract doesn't.
    Assert-Refused 'Wrong machine code' @('specs/Lib.antt', 'mov rax (reg rdi)', 'mov rax (reg rax)') 'theorem' '`entry.general rax % 256` (left) and `entry.general rdi % 256` (right)' $same
    # Machine code may stand for a body that only computes. The verdict sees that this one doesn't.
    $count = 'core::sync::atomic::AtomicU64'
    Assert-Refused 'Machine code for a body with effects' @('src/main.rt', "{`n    x`n}",
        "{ let _old = COUNT.swap(1, core::sync::atomic::Ordering::AcqRel); x } static COUNT: $count = ${count}::new(0);") 'verdict' 'may only compute' $same -Whole
    $calls = "$PSScriptRoot/../tests/programs/assuming"
    Assert-Proved 'A program that calls C' @($calls, '-Whole') 'keeps its contract, if these axioms hold: assuming::swap_bytes, assuming::text::*, numbers. No foreign code was checked.'
    $given = @(Get-ChildItem -Path "$PSScriptRoot/build/prove-results/tests.programs.assuming/verdict-*/assuming.verdict.axioms")
    if ($given.Count -ne 1) { throw 'The verdict on assuming should have one list of its axioms.' }
    $listed = [IO.File]::ReadAllText($given[0].FullName)
    foreach ($it in 'assuming::swap_bytes, of the symbol `htons`','numbers::exchange, of','numbers::last, of','numbers::quotient, of') {
        if (!$listed.Contains("axiom $it")) { throw "The axioms of assuming should have $it, but are:`n$listed" }
    }
    Assert-Refused 'Foreign code that no axiom allows' @('BUILD.bazel', '            "numbers",', '            "numbers::exchange",') 'verdict' 'the contract of `numbers::last` as an axiom, and no `--axiom` allows that' $calls -Whole
    # The same words, but for one theorem and the file to write.
    $given = @(Get-ChildItem -Path "$PSScriptRoot/build/prove-results/tests.programs.cat/verdict-*/words")
    if ($given.Count -ne 1) { throw 'The words of the verdict should be there once.' }
    $words = @([IO.File]::ReadAllLines($given[0].FullName) | Where-Object { $_ -cnotmatch '/os\.typing$' } | ForEach-Object { $_ -creplace '^.*/cat\.verdict$', "$root/cat.verdict" })
    [IO.File]::WriteAllLines("$root/words", [string[]]$words)
    Push-Location "$PSScriptRoot/.."
    try { $said = (& $Prover "@$root/words" 2>&1 | ForEach-Object { "$_" }) -join "`n" } finally { Pop-Location }
    if ($LASTEXITCODE -eq 0 -or !$said.Contains('the records that were given do not show one build') -or (Test-Path -LiteralPath "$root/cat.verdict")) {
        throw "A verdict without a crate's theorem should be refused, but:`n$said"
    }
    Write-Host "A verdict without a crate's theorem is refused."

    # One of these two returns 8 where it claims 7. That has to be said, and the other still gets its verdict.
    foreach ($it in 'importing','operations') {
        [void][IO.Directory]::CreateDirectory("$root/both")
        Copy-Item -LiteralPath "$PSScriptRoot/../tests/programs/$it" -Destination "$root/both/$it" -Recurse
    }
    $file = "$root/both/operations/src/main.rt"
    $text = [IO.File]::ReadAllText($file)
    if ($text.Split('address), 7)').Count -ne 2) { throw 'operations should store 7 once.' }
    [IO.File]::WriteAllText($file, $text.Replace('address), 7)', 'address), 8)'))
    $said = (& pwsh -NoProfile -File "$PSScriptRoot/ProvePrograms.ps1" -Prover $Prover -Folder 'windows-arm64/build/native/prove-tests/both' 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -eq 0 -or $said -cnotmatch 'verdict windows-arm64\S+/importing ' -or $said -cnotmatch 'FAILED  windows-arm64\S+/operations ' -or
        !$said.Contains('1 programs have a verdict, and 0 libraries are proved')) { throw "One of two programs should fail, but:`n$said" }
    Write-Host 'A wrong program among others is found.'

    # Upstream's wrong versions of a program are refused for the reasons that it gives, and its harmless ones pass.
    $said = (& pwsh -NoProfile -File "$PSScriptRoot/ProveVariants.ps1" -Prover $Prover -Name macros 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0 -or !$said.Contains('4 cases of 1 programs are as upstream says.')) { throw "Upstream's versions of macros should be as it says, but:`n$said" }
    Write-Host "Upstream's wrong versions of a program are refused."
    # A case that isn't so has to be found, whichever way it is wrong.
    $wrong = [ordered]@{ right_program = "macros proves, and shouldn't"; other_reason = 'expected: a reason that no error gives'; wrong_program = 'the goal does not follow' }
    $said = (& pwsh -NoProfile -File "$PSScriptRoot/ProveVariants.ps1" -Prover $Prover -Name ($wrong.Keys -join ',') -Cases "$PSScriptRoot/native/tests/prove/wrong-cases.sh" 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -eq 0 -or !$said.Contains("These aren't as upstream says: $($wrong.Keys -join ', ').")) { throw "Three cases should be found, but:`n$said" }
    foreach ($it in $wrong.Keys) { if ($said -cnotmatch "$it`: .*$([regex]::Escape($wrong[$it]))") { throw "$it should say `"$($wrong[$it])`", but:`n$said" } }
    Write-Host "Cases that aren't so are found."
}
Write-Host 'Proof tests passed.'
# The last wrong version left its code, which is no failure of this script.
exit 0
