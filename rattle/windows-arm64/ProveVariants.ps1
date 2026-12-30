#requires -Version 7.4
# Check that the prover refuses upstream's wrong versions of its programs, each for the reason that upstream gives, and
# that it still proves the harmless ones beside them. This runs tests/programs/variants.sh in Git's bash.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Prover,
    # The programs, by variants.sh's names. Without any, it is those that upstream checks.
    [string[]]$Name,
    # A file with more functions like those of variants.sh.
    [string]$Cases,
    # How many programs to check at once. A verdict commits about 5 GB of memory. guard proves std again, and assuming
    # core, which takes 10 GB each.
    [ValidateRange(1,16)][int]$Jobs = 1
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
# pwsh -File gives a list as one word, and the scripts below have a variable of that name.
$asked = @($Name | Where-Object { $_ } | ForEach-Object { $_.Split(',') })
$rattle = (Resolve-Path "$PSScriptRoot/..").Path.Replace('\','/')
. "$PSScriptRoot/Tools.ps1"
. "$PSScriptRoot/native/Library.ps1"
. "$PSScriptRoot/native/prove/Logic.ps1"
$Prover = (Resolve-Path -LiteralPath $Prover).Path.Replace('\','/')
$results = "$rattle/windows-arm64/build/prove-results"
$root = "$rattle/windows-arm64/build/variants"
$standard = 'core','access','heap','global','alloc','os','std'

# Windows has a bash.exe of its own, which is for Linux.
$git = Split-Path (Get-Command git -CommandType Application | Select-Object -First 1).Source
$bash = @("$git/../bin/bash.exe","$git/../../bin/bash.exe" | Where-Object { Test-Path -LiteralPath $_ })
if (!$bash) { throw 'This needs the bash that comes with Git for Windows.' }
$bash = (Resolve-Path -LiteralPath $bash[0]).Path

# Each edit has to find its text as often as it says, so that a change of upstream's script is seen.
function Edit-Script([string]$Old, [string]$New, [int]$Times = 1) {
    $Old, $New = $Old.ReplaceLineEndings("`n"), $New.ReplaceLineEndings("`n")
    if ($script:text.Split($Old).Count - 1 -ne $Times) { throw "variants.sh should have this $Times times: $Old" }
    $script:text = $script:text.Replace($Old, $New)
}
# It takes files that links lead to. Its exit codes from 8 on are errors.
function Copy-Tree([string]$From, [string]$To) {
    $null = & robocopy $From.Replace('/','\') $To.Replace('/','\') /E /MT:4 /R:2 /W:1
    if ($LASTEXITCODE -ge 8) { throw "Copying $From failed." }
}
function Get-Quoted([string]$Word) { "'$($Word.Replace("'", "'\''"))'" }

Invoke-Alone $root {
    & pwsh -NoProfile -File "$PSScriptRoot/Prove.ps1" "$rattle/library/std" -Prover $Prover -Whole -Threads 1
    if ($LASTEXITCODE -ne 0) { throw 'The standard library has to be proved first.' }
    # Only this script writes there. Its links to the library's results go, and those results stay.
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    foreach ($it in 'tree/tests/library','kept','work') { [void][IO.Directory]::CreateDirectory("$root/$it") }

    # The library's results, under the names that variants.sh gives them. Those that an output replaces are links, as
    # they are large. A step writes the small ones in place, so they are copies. antt's caches only help to repeat a step.
    function Get-Result([string]$Of, [string]$Step) {
        $found = @(Get-ChildItem -LiteralPath "$results/$Of" -Directory -Filter "$Step-*" | Where-Object { Test-Path -LiteralPath "$($_.FullName)/passed" })
        if ($found.Count -ne 1) { throw "$results/$Of should have one result of $Step." }
        $found[0].FullName
    }
    $caches = [Collections.Generic.List[string]]::new()
    $large = foreach ($it in $standard) {
        $made = Get-Result $it 'interface'
        Copy-Item -LiteralPath "$made/$it.rti" -Destination "$root/kept/$it.interface"
        Copy-Item -LiteralPath "$made/$it.rtc" -Destination "$root/kept/$it.codegen-interface"
        foreach ($step in 'contracts','theorem','typing') {
            $made = Get-Result $it $step
            foreach ($file in Get-ChildItem -LiteralPath $made | Where-Object { $_.Name.StartsWith("$it.$step") }) {
                if ($file.Name -ceq "$it.$step") {
                    $null = New-Item -ItemType HardLink -Path "$root/kept/$($file.Name)" -Target $file.FullName
                    $file
                } elseif ($file.PSIsContainer) { $caches.Add($file.FullName.Replace('\','/')) } else { Copy-Item -LiteralPath $file.FullName -Destination "$root/kept" }
            }
        }
    }
    $logic = Invoke-Alone $results { Get-Logic "$results/logic-files" -ForVerdict }
    # The results stay as they are, whatever a case does.
    $before = @($large | ForEach-Object { "$($_.FullName) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" })

    $words = @("$root/tree/tests/programs/variants.sh", "$root/work") + @(foreach ($it in $logic.Folders.Keys) { $it; $logic.Folders[$it].Replace('\','/') })
    # Windows has no long command lines, so the prover reads its words from a file.
    [IO.File]::WriteAllText("$root/step.sh", @'
#!/bin/bash
words=$(mktemp -p "$ROOT/work")
printf '%s\n' "$@" > "$words"
"$PROVER" "@$words"
status=$?
rm "$words"
exit $status

'@.ReplaceLineEndings("`n"))
    [IO.File]::WriteAllText("$root/run.sh", (@(
        'export PATH=/usr/bin:/mingw64/bin:$PATH LC_ALL=C.UTF-8 MSYS2_ARG_CONV_EXCL="*"'
        "export ROOT=$(Get-Quoted $root) PROVER=$(Get-Quoted $Prover) RATTLE=$(Get-Quoted "$root/step.sh") LOGIC_HASHES=$(Get-Quoted $logic.Hashes.Replace('\','/'))"
        "exec bash $(($words | ForEach-Object { Get-Quoted $_ }) -join ' ')"
    ) -join "`n") + "`n")
    Copy-Tree "$rattle/library" "$root/tree/library"
    Copy-Tree "$rattle/tests/library/promised" "$root/tree/tests/library/promised"
    Copy-Tree "$rattle/tests/programs" "$root/tree/tests/programs"
    # Git may have written these with Windows's line endings.
    foreach ($it in Get-ChildItem -LiteralPath "$root/tree" -File -Recurse | Where-Object { $_.Extension -cin '.sh','.bazel','.rs' }) {
        [IO.File]::WriteAllText($it.FullName, [IO.File]::ReadAllText($it.FullName).ReplaceLineEndings("`n"))
    }

    $script = "$root/tree/tests/programs/variants.sh"
    $script:text = [IO.File]::ReadAllText($script)
    $listed = [regex]::Match($script:text, '(?m)^programs=\$\{VARIANTS:-"([a-z_ ]+)"\}$')
    if (!$listed.Success) { throw 'variants.sh has no list of its programs.' }
    $programs = @($asked ? $asked : $listed.Groups[1].Value.Split(' '))
    Edit-Script '--threads 8' '--threads 1'
    Edit-Script '(jobs -r | wc -l) >= 4' "(jobs -r | wc -l) >= $Jobs"
    # Git's cp takes minutes for so many files.
    Edit-Script 'here=$work/programs
out=$work/out
mkdir -p "$out"' @'
here=$work/programs
out=$work/out
mkdir -p "$out"

# copy_trees FROM... TO
copy_trees() {
    local from to said
    for from in "${@:1:$#-1}"; do
        to=${@: -1}
        [[ ! -d $to ]] || to=$to/${from##*/}
        said=$(robocopy "$(cygpath -w "$from")" "$(cygpath -w "$to")" /E /MT:4 /R:2 /W:1) || (($? < 8)) || { echo "$said"; return 1; }
    done
}
'@
    Edit-Script "`ncp -rL " "`ncopy_trees " 3
    Edit-Script "`ncp -r `$here `"`$work/original`"`n" "`ncopy_trees `$here `"`$work/original`"`n"
    # No case writes to these.
    Edit-Script 'cp "$work/original/$file"' 'cp "$ROOT/work/original/$file"'
    Edit-Script '--checked-logic "$out/core.logic"' "--checked-logic $(Get-Quoted "$(Get-Result 'linux' 'logic')/checked".Replace('\','/'))"
    # The library's results are there already.
    Edit-Script "`nstep logic core `"`${logic[@]}`"`n" @"

# take_results TO PROGRAM links what no step writes in place, unless the program's cases prove the library again.
take_results() {
    local links='*.@(contracts|theorem|typing)' file
    mkdir -p "`$1"
    if declare -f "check_`$2" | grep -qE '\b(proves|fails|refuses|build|build_crate|proving_step [a-z]+) ($($standard -join '|'))\b'; then
        links=
        while read -r file; do copy_trees "`$file" "`$1"; done <<< $(Get-Quoted ($caches -join "`n"))
    fi
    shopt -s extglob
    for file in "`$ROOT/kept"/*; do
        if [[ `$file == `$links ]]; then ln "`$file" "`$1"; else cp "`$file" "`$1"; fi
    done
}
take_results "`$out" ''
$($Cases ? [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Cases).Path) : '')
"@
    Edit-Script "`nfor crate in `$(below std) std; do build_crate `$crate; done`n" "`n"
    Edit-Script 'cp -r "$work"/{original,out,programs} "$work/$1"' "copy_trees `"`$work/programs`" `"`$work/`$1`"`n    take_results `"`$work/`$1/out`" `"`$1`""
    # These run the program, which is for Linux.
    Edit-Script "`ncopies() (`n" "`ncopies() { echo `"not run on Windows: `$3`"; }`nruns_copies() (`n"
    [IO.File]::WriteAllText($script, $script:text.ReplaceLineEndings("`n"))
    # The verdict here links nothing, so it takes no image.
    $calls = "$root/tree/tests/programs/assuming/variants.sh"
    $script:text = [IO.File]::ReadAllText($calls)
    Edit-Script 'image=(--image "$here/assuming/assuming_image")' 'image=()'
    [IO.File]::WriteAllText($calls, $script:text)
    $all = @(Get-ChildItem -LiteralPath (Split-Path $script) -File -Recurse -Filter '*variants*.sh' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    foreach ($it in $programs) { if ($all -cnotmatch "(?m)^check_$([regex]::Escape($it))\(\)") { throw "variants.sh has no program named $it." } }

    $env:VARIANTS = $programs -join ' '
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $process = Start-Process $bash -ArgumentList "`"$root/run.sh`"" -PassThru -NoNewWindow -RedirectStandardOutput "$root/said" -RedirectStandardError "$root/errors"
    $null = $process.Handle
    $shown = @{}; $isDone = $false
    try {
        while (!$isDone) {
            # What was written before its end is still to be read then.
            $isDone = $process.WaitForExit(500)
            foreach ($it in $programs) {
                if (!(Test-Path -LiteralPath "$root/work/$it.log")) { continue }
                $lines = @(Get-Content -LiteralPath "$root/work/$it.log")
                $from = $shown.ContainsKey($it) ? $shown[$it] : 0
                foreach ($line in $lines | Select-Object -Skip $from) { Write-Host ('{0,5:n0} s  {1}: {2}' -f $clock.Elapsed.TotalSeconds, $it, $line) }
                $shown[$it] = $lines.Count
            }
        }
    } finally {
        Remove-Item Env:VARIANTS
        if (!$process.HasExited) { $process.Kill($true) }
    }

    $after = @($large | ForEach-Object { $_.Refresh(); "$($_.FullName) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" })
    if (Compare-Object $before $after) { throw "A case changed the library's own results, so delete $results/$($standard -join ", $results/")." }
    $failed = @($programs | Where-Object { !(Test-Path -LiteralPath "$root/work/$_/passed") })
    if ($failed) { throw "These aren't as upstream says: $($failed -join ', '). $root/work has a log of each.`n$(Get-Content -LiteralPath "$root/errors" -Raw)" }
    if ($process.ExitCode -ne 0) { throw "variants.sh failed:`n$(Get-Content -LiteralPath "$root/errors" -Raw)" }
    $count = @(foreach ($it in $programs) { @(Get-Content -LiteralPath "$root/work/$it.log") -cmatch '^\S+ (?:proves:|fails: ) ' }).Count
    Write-Host "$count cases of $($programs.Count) programs are as upstream says."
}
