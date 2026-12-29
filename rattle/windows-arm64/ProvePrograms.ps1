#requires -Version 7.4
# Prove every crate of a folder of upstream's that upstream proves, with all below it. A program gets its verdict.
# Results are kept as Prove.ps1 keeps them, so another run only does what is missing.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Prover,
    # Folders from rattle/. The standard library has to be proved first, and Prove.ps1 says what that needs.
    [string[]]$Folder = @('tests/programs'),
    # How many to prove at once. A verdict commits about 5 GB of memory, as it links the whole library again.
    [ValidateRange(1,16)][int]$Jobs = 1
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$rattle = (Resolve-Path "$PSScriptRoot/..").Path
. "$PSScriptRoot/native/prove/Crates.ps1"
$Prover = (Resolve-Path -LiteralPath $Prover).Path
$logs = [IO.Directory]::CreateDirectory("$PSScriptRoot/build/prove-logs").FullName

$found = @($Folder | ForEach-Object { Get-CrateFolders $rattle $_ })
$left = [Collections.Generic.Queue[string]]::new([string[]]@($found | ForEach-Object { $_.Proved } | Select-Object -Unique))
$total = $left.Count
if (!$total) { throw "Upstream proves no crate in $($Folder -join ', ')." }
$running = [Collections.Generic.List[object]]::new()
$failed = [Collections.Generic.List[string]]::new()
$foreign = [Collections.Generic.List[string]]::new()
$verdicts = 0; $done = 0
try {
    while ($left.Count -or $running.Count) {
        while ($left.Count -and $running.Count -lt $Jobs) {
            $crate = $left.Dequeue()
            $log = "$logs/$($crate.Replace('/','.'))"
            $words = '-NoProfile','-File',"`"$PSScriptRoot/Prove.ps1`"","`"$rattle/$crate`"",'-Prover',"`"$Prover`"",'-Whole','-Threads','1'
            $process = Start-Process pwsh -ArgumentList $words -PassThru -NoNewWindow -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err"
            # Without this, its exit code is lost.
            $null = $process.Handle
            $running.Add([pscustomobject]@{ Crate = $crate; Log = $log; Process = $process; Clock = [Diagnostics.Stopwatch]::StartNew() })
        }
        Start-Sleep -Milliseconds 200
        foreach ($it in @($running | Where-Object { $_.Process.HasExited })) {
            [void]$running.Remove($it)
            $done++
            # Windows may not have closed its file yet, which this doesn't mind.
            $said = "$(Get-Content -LiteralPath "$($it.Log).out" -Raw)"
            $isProgram = Test-Path -Path "$rattle/$($it.Crate)/src/main.r[st]"
            # What it says has to agree with its exit code.
            $hasVerdict = $said.Contains(' has a verdict: ')
            $isForeign = $said.Contains(' It gets no verdict here')
            $passed = $it.Process.ExitCode -eq 0 -and ($isProgram ? $hasVerdict -or $isForeign : $said.Contains(' are proved for x86-64 Linux.'))
            if (!$passed) { $failed.Add($it.Crate) } elseif ($hasVerdict) { $verdicts++ } elseif ($isForeign) { $foreign.Add($it.Crate) }
            $word = !$passed ? 'FAILED' : $hasVerdict ? 'verdict' : 'proved'
            Write-Host ('{0,3}/{1} {2,-7} {3} ({4:n0} s)' -f $done, $total, $word, $it.Crate, $it.Clock.Elapsed.TotalSeconds)
        }
    }
} finally { foreach ($it in $running) { $it.Process.Kill($true) } }

Write-Host "$verdicts programs have a verdict, and $($total - $verdicts - $failed.Count - $foreign.Count) libraries are proved, for x86-64 Linux."
foreach ($it in $foreign) { Write-Host "$it is proved, but calls foreign code, so it has no verdict." }
foreach ($it in $found | ForEach-Object { $_.Unproved }) { Write-Host "Upstream has no proof of $it." }
if ($failed) { throw "These failed, and $logs has what each said: $($failed -join ', ')." }
