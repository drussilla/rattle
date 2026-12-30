#requires -Version 7.4
# Check a crate's contracts and proofs. They are about the program for x86-64 Linux, as upstream's are, and say
# nothing of an executable for Windows. Prover is what BuildProver.ps1 made, with its antt.dll beside it.
[CmdletBinding()]
param(
    # A folder with src, and with specs and proofs if it has any.
    [Parameter(Mandatory,Position=0)][string]$Crate,
    [Parameter(Mandatory)][string]$Prover,
    # Crates of this repository that it needs, if it has no BUILD.bazel to say so.
    [string[]]$Needs = @('library/std'),
    # Prove every crate below it too, instead of relying on their contracts. A program then gets a verdict.
    # The standard library needs up to 10 GB of memory for this with one thread, and more with more.
    [switch]$Whole,
    # Only say what is unproved, of all the functions or of those whose names start so.
    [switch]$Trial,
    [string]$Only,
    [ValidateRange(1,64)][int]$Threads = 4
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$win = $PSScriptRoot
$rattle = (Resolve-Path "$win/..").Path
. "$win/Tools.ps1"
. "$win/native/Library.ps1"
. "$win/native/prove/Logic.ps1"
. "$win/native/prove/Crates.ps1"
if ($Only -and !$Trial) { throw 'A theorem is about the whole crate, so -Only needs -Trial.' }
if ($Trial -and $Whole) { throw 'Give either -Trial or -Whole.' }
$Prover = (Resolve-Path -LiteralPath $Prover).Path
$image = (Resolve-Path -LiteralPath "$(Split-Path $Prover)/antt.dll").Path
$program = Get-TextHash ("$((Get-FileHash -LiteralPath $Prover).Hash) $((Get-FileHash -LiteralPath $image).Hash)")
$crates = Get-ProvedCrates $rattle (Resolve-Path -LiteralPath $Crate).Path $Needs
$own = @($crates.Values)[-1]
# Axioms on foreign code, which only a verdict takes. Those with a dot are of the logic.
$foreign = @($own.Axioms | Where-Object { $_ -and !$_.Contains('.') })
if ($Whole -and $own.IsProgram -and ($unnamed = @(Get-UnnamedForeign $crates))) {
    throw "$($unnamed -join ', ') has foreign code, so the axioms of $($own.Name) need a path in it."
}
$results = [IO.Directory]::CreateDirectory("$win/build/prove-results").FullName.Replace('\','/')

# antt trusts what a folder has already. So a folder's name has a hash of all that goes into its files, and
# it is only used again if its step passed. Output is the name of the step's file there, and FOLDER in Words is that folder.
# Scripts that run at once wait for each other only if they need the same step. Place is the crate's folder in the results.
function Invoke-ProofStep([string]$Name, [string]$Place, [string]$Step, [string]$Output, [string[]]$Words, [string[]]$Files, [string]$Copy) {
    $contents = foreach ($file in $Files) { "$file $((Get-FileHash -LiteralPath $file).Hash)" }
    $key = (Get-TextHash ((@($program, $Step) + $Words + $contents) -join "`n")).Substring(0, 16).ToLowerInvariant()
    $folder = "$results/$Place/$Step-$key"
    if (Test-Path -LiteralPath "$folder/passed") { return "$folder/$Output" }
    Invoke-Alone "$results/$Place/$Step" { Invoke-MissingStep }
}

# It has the variables of the function above. Another script may have done the step by now.
function Invoke-MissingStep {
    if (Test-Path -LiteralPath "$folder/passed") { return "$folder/$Output" }
    # Those are results of other sources, or of a step that failed.
    if (Test-Path -LiteralPath "$results/$Place") {
        Get-ChildItem -LiteralPath "$results/$Place" -Directory -Filter "$Step-*" | Remove-Item -Recurse -Force
    }
    [void][IO.Directory]::CreateDirectory($folder)
    if ($Copy) { Copy-Item -LiteralPath $Copy -Destination "$folder/$Output" -Recurse }
    $given = $Words | ForEach-Object { $_.Replace('FOLDER/', "$folder/") }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    # A library's folders of the logic have paths from here.
    Push-Location $rattle
    [IO.File]::WriteAllLines("$folder/words", [string[]](@($Step, '--crate-name', $Name, '--output', "$folder/$Output", '--threads', $Threads) + $given))
    try { & $Prover "@$folder/words" 2>&1 | ForEach-Object { Write-Host "$_" } }
    finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { throw "The $Step step of $Name failed." }
    Write-Host ('{0} {1}: {2:n1} s' -f $Name, $Step, $clock.Elapsed.TotalSeconds)
    if (!$Trial -or $Name -cne $own.Name -or $Step -cne 'theorem') { [IO.File]::WriteAllText("$folder/passed", '') }
    "$folder/$Output"
}

function Get-LogicWords($Logic) {
    @('--logic-hashes', $Logic.Hashes) + @(foreach ($name in $Logic.Folders.Keys) { '--logic'; "$name=$($Logic.Folders[$name].Replace('\','/'))" })
}

function Add-Option([string]$Option, [string[]]$Values) { foreach ($it in $Values) { $Option; $it } }

# The crates of the standard library below a crate, in order.
function Get-LibraryBelow($Of) {
    $found = [Collections.Generic.HashSet[string]]::new()
    function Add-Below([string]$Name) { if ($found.Add($Name)) { $crates[$Name].Needs | ForEach-Object { Add-Below $_ } } }
    $Of.Needs | ForEach-Object { Add-Below $_ }
    @($crates.Keys | Where-Object { $found.Contains($_) })
}

$logic = Invoke-Alone $results { Get-Logic "$results/logic-files" }
$words = Get-LogicWords $logic
$checked = Invoke-ProofStep 'logic' 'logic' 'logic' 'checked' $words @($logic.Hashes)
$common = @('--checked-logic', $checked) + $words

$made = @{}
foreach ($it in $crates.Values) {
    $isOwn = $it.Name -ceq $own.Name
    $itself = @('--library-crates', $it.Name | Where-Object { $it.IsLibrary })
    $all = @(Get-LibraryBelow $it)
    $library = @($all | Where-Object { $crates[$_].IsLibrary })
    $interfaces = @(foreach ($name in $it.Needs) { '--interface'; $made[$name].Interface; '--codegen-interface'; $made[$name].Layouts })
    $output = Invoke-ProofStep $it.Name $it.Place 'interface' "$($it.Name).rti" ($itself + @('--codegen-output', "FOLDER/$($it.Name).rtc") + $interfaces + $it.Root) $it.Sources
    $result = @{ Interface = $output; Layouts = "$(Split-Path $output)/$($it.Name).rtc".Replace('\','/'); Contracts = $null; Theorem = $null }
    $made[$it.Name] = $result

    $depth = @(if ($it.Depth) { '--max-type-depth', $it.Depth })
    # Those without a dot are of foreign code, which only a verdict assumes.
    $axioms = @(Add-Option '--axiom' @($it.Axioms | Where-Object { $_ -and $_.Contains('.') }))
    $processor = @(Add-Option '--processor' @($it.Processor | Where-Object { $_ }))
    # No crate passes on the library's contracts.
    $direct = @($library + $it.Needs | Select-Object -Unique)
    $contracts = @(Add-Option '--contracts' @($direct | ForEach-Object { $made[$_].Contracts }))
    $specs = @($it.Specs | ForEach-Object { ($_ -split '=', 2)[1] })
    $proofs = @($it.Proofs | ForEach-Object { ($_ -split '=', 2)[1] })
    $known = @($library) + @($it.Name | Where-Object { $it.IsLibrary })
    $options = $common + $depth + $axioms + $interfaces
    if (!$it.IsProgram) {
        $result.Contracts = Invoke-ProofStep $it.Name $it.Place 'contracts' "$($it.Name).contracts" (@(if ($known) { '--library-crates', ($known -join ',') }) +
            $options + $contracts + @(Add-Option '--antt' $it.Specs) + '--untracked' + $it.Root) ($it.Sources + $specs)
    }
    if (!$isOwn -and !$Whole) { continue }

    # A program has no contracts step, so its theorem checks its specs too.
    $mine = if ($it.IsProgram) { @(Add-Option '--spec' $it.Specs) } else { '--contracts', $result.Contracts }
    $asked = @(if ($Trial) { '--trial'; if ($Only) { '--only', $Only } })
    # core has pointers to C functions, which a verdict with foreign axioms refuses. So that takes only what it needs of
    # core, and type checks it itself.
    $isSliced = $it.Name -ceq 'core' -and $foreign
    $result.Theorem = Invoke-ProofStep $it.Name ($isSliced ? 'core.sliced' : $it.Place) 'theorem' "$($it.Name).theorem" ($itself + $options + $contracts + $mine + $asked + $processor +
        @(if ($isSliced) { '--sliced' }) + @(Add-Option '--unproved-module' $it.Unproved) + @(Add-Option '--antt' $it.Proofs) + '--untracked' + $it.Root) ($it.Sources + $specs + $proofs)
    if ($Trial -or $it.IsProgram -or $isSliced) { continue }
    $result.Theorem = Invoke-ProofStep $it.Name $it.Place 'typing' "$($it.Name).typing" ($itself + $common + $axioms +
        @(Add-Option '--contracts' @($all | ForEach-Object { $made[$_].Contracts })) + $result.Theorem) @()
}

if ($Whole -and $own.IsProgram) {
    $linux = Invoke-Alone $results { Get-Logic "$results/logic-files" -ForVerdict }
    $words = Get-LogicWords $linux
    $host_ = Invoke-ProofStep 'linux' 'linux' 'logic' 'checked' $words @($linux.Hashes) $checked
    $null = Invoke-ProofStep $own.Name $own.Place 'verdict' "$($own.Name).verdict" (@('--checked-logic', $host_) + $words + @(Add-Option '--axiom' $own.Axioms) +
        @(Add-Option '--processor' @($own.Processor | Where-Object { $_ })) +
        @($crates.Keys | ForEach-Object { $made[$_].Theorem })) @()
}

$below = @($crates.Keys | Select-Object -SkipLast 1)
if ($Trial) { Write-Host "$($own.Name): nothing is open, but this was only a trial." }
elseif (!$below) { Write-Host "$($own.Name) is proved for x86-64 Linux. It needs no other crate." }
elseif (!$Whole) { Write-Host "$($own.Name) is proved for x86-64 Linux, if the contracts of $($below -join ', ') hold. They weren't proved here." }
elseif ($own.IsProgram) {
    $where = $own.Processor ? "x86-64 Linux, on $($own.Processor)," : 'x86-64 Linux'
    $if = $own.Axioms ? ", if these axioms hold: $($own.Axioms -join ', ')" : ''
    $but = $foreign ? ' No foreign code was checked.' : ''
    Write-Host "$($own.Name) has a verdict: the program for $where keeps its contract$if.$but"
}
else { Write-Host "$($own.Name) and all below it are proved for x86-64 Linux." }
$left = @($crates.Values | Where-Object { $_.Unproved -and ($Whole -or $_.Name -ceq $own.Name) })
if (!$Trial) { foreach ($it in $left) { Write-Host "Upstream leaves these modules of $($it.Name) unproved, but for what others use: $($it.Unproved -join ', ')." } }
