#requires -Version 7.4
# Test what BuildProver.ps1 made: it proves a crate, and refuses wrong versions of it. Whole also proves the standard
# library and a program, which needs up to 8 GB of memory.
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
function Assert-Refused([string]$What, [string[]]$Edit, [string]$Step, [string]$Reason) {
    $copy = "$root/$([IO.Path]::GetRandomFileName())/sift"
    [void][IO.Directory]::CreateDirectory((Split-Path $copy))
    Copy-Item -LiteralPath $sift -Destination $copy -Recurse
    $text = [IO.File]::ReadAllText("$copy/$($Edit[0])")
    if ($text.Split($Edit[1]).Count -ne 2) { throw "$($Edit[0]) should have this once: $($Edit[1])" }
    [IO.File]::WriteAllText("$copy/$($Edit[0])", $text.Replace($Edit[1], $Edit[2]))
    $it = Invoke-Prove $copy
    if ($it.Passed) { throw "$What was accepted:`n$($it.Said)" }
    if (!$it.Said.Contains("The $Step step of sift failed.") -or !$it.Said.Contains($Reason)) { throw "$What was refused for another reason:`n$($it.Said)" }
    Write-Verbose $it.Said
    Write-Host "$What is refused."
}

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

if ($Whole) {
    Assert-Proved 'The standard library' @("$PSScriptRoot/../library/std", '-Whole') 'std and all below it are proved for x86-64 Linux.'
    Assert-Proved 'A program' @("$PSScriptRoot/../tests/programs/cat", '-Whole') 'cat has a verdict'
}
Write-Host 'Proof tests passed.'
# The last wrong version left its code, which is no failure of this script.
exit 0
