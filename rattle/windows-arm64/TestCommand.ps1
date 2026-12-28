#requires -Version 7.4
# Test a rattle.exe that BuildCommand.ps1 made: its builds with and without the library
# beside it, its other steps, and what it refuses.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Command)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$Command = (Resolve-Path -LiteralPath $Command).Path
$sources = (Resolve-Path "$PSScriptRoot/native/tests/command").Path.Replace('\','/')
$beside = "$(Split-Path $Command)/library".Replace('\','/')
$root = [IO.Directory]::CreateDirectory("$PSScriptRoot/build/native/command-tests").FullName
# Only this script writes here.
Get-ChildItem -LiteralPath $root | Remove-Item -Recurse -Force
$script:tool = $Command

# Runs a program and returns its output, both streams together, and its code.
function Invoke-Any([string]$Program, [string[]]$Words) {
    $said = (& $Program @Words 2>&1 | ForEach-Object { "$_" }) -join "`n"
    [pscustomobject]@{ Said = $said; Code = $LASTEXITCODE }
}
function Invoke-Rattle([string[]]$Words) {
    $it = Invoke-Any $script:tool $Words
    if ($it.Code -ne 0) { throw "rattle $Words returned $($it.Code):`n$($it.Said)" }
    $it.Said
}
function Assert-Equal([string]$What, $Wanted, $Got) {
    if ("$Wanted" -cne "$Got") { throw "$What should be:`n$Wanted`nbut is:`n$Got" }
}
function Assert-Refused([string[]]$Words, [string]$Reason) {
    $it = Invoke-Any $script:tool $Words
    if ($it.Code -ne 1 -or !$it.Said.StartsWith('error: ') -or !$it.Said.Contains($Reason)) {
        throw "rattle $Words should say $Reason, but returned $($it.Code):`n$($it.Said)"
    }
}
function Assert-Same([string]$What, [string]$First, [string]$Second) {
    if ((Get-FileHash -LiteralPath $First).Hash -cne (Get-FileHash -LiteralPath $Second).Hash) { throw "$What differ: $First and $Second." }
}
function Get-Build([string]$Name, [string]$Output) { 'build','--unproved','--crate-name',$Name,'--output',$Output }

Push-Location $root
try {
    # ---- The short form
    $said = Invoke-Rattle ((Get-Build hello hello.exe) + "hello=$sources/hello.rt,core,std")
    Assert-Equal 'What a build says' 'note: this build checks no proof, so no theorem covers it' $said
    $it = Invoke-Any ./hello.exe 'one','two words'
    Assert-Equal 'The output of hello' "hello one`nhello two words" $it.Said
    Assert-Equal 'The code of hello' 2 $it.Code
    $more = "shapes=$sources/shapes.rt,core,std","uses=$sources/uses.rt,core,std,shapes"
    [void](Invoke-Rattle ((Get-Build uses uses.exe) + $more))
    Assert-Equal 'The output of uses' '50 25' (Invoke-Any ./uses.exe).Said
    $it = Invoke-Any ./uses.exe 'fail'
    if ($it.Code -ne 132 -or !$it.Said.Contains('panicked: called')) { throw "uses should panic, but returned $($it.Code):`n$($it.Said)" }
    # As Tab completes them. The value of a variable stays as it is.
    $typed = "$sources/parts/main.rt".Replace('/','\')
    [void](Invoke-Rattle ((Get-Build parts '.\parts.exe') + "parts=$typed,core,std"))
    Assert-Equal 'The output of parts' '1 2' (Invoke-Any ./parts.exe).Said
    [void](Invoke-Rattle ((Get-Build variable variable.exe) + '--env' + 'variable/PLACE=C:\a\b.rt' + "variable=$sources/variable.rs,core,std"))
    Assert-Equal 'The variable' 'C:\a\b.rt' (Invoke-Any ./variable.exe).Said
    Write-Host 'The short form builds programs.'

    # ---- The same bytes, whatever the threads and wherever the command is
    [void](Invoke-Rattle ((Get-Build uses one.exe) + '--threads' + '1' + $more))
    Assert-Same 'Builds with other threads' uses.exe one.exe
    $moved = "$root/an ünusual place"
    Copy-Item -LiteralPath (Split-Path $Command) -Destination $moved -Recurse
    $script:tool = "$moved/$(Split-Path $Command -Leaf)"
    [void](Invoke-Rattle ((Get-Build uses moved.exe) + $more))
    Assert-Same 'Builds by a command elsewhere' uses.exe moved.exe
    Remove-Item -LiteralPath "$moved/library" -Recurse
    Assert-Refused ((Get-Build uses none.exe) + $more) '--library-crates'
    $script:tool = $Command
    Write-Host 'The output depends on neither threads nor places.'

    # ---- The long form, as on Linux
    $lines = [IO.File]::ReadAllLines("$beside/crates.txt")
    $names = @($lines | ForEach-Object { $_.Split('=')[0] })
    $library = @($lines | ForEach-Object { $name, $rest = $_.Split('=', 2); "$name=$beside/$rest" })
    $long = '--library-crates',($names -join ',')
    [void](Invoke-Rattle ((Get-Build uses long.exe) + $long + $library + $more))
    Assert-Equal 'The output of uses with a listed library' '50 25' (Invoke-Any ./long.exe).Said
    [void](Invoke-Rattle ((Get-Build hello options.exe) + '--fuel' + '64' + '--max-type-depth' + '200' + "hello=$sources/hello.rt,core,std"))
    Assert-Equal 'The code of hello with options' 1 (Invoke-Any ./options.exe 'x').Code
    Write-Host 'The long form and its options work.'

    # ---- Errors leave no program
    [IO.File]::WriteAllText("$root/wrong.exe", 'old')
    Assert-Refused ((Get-Build wrong wrong.exe) + "wrong=$sources/wrong.rt,core,std") 'wrong.rt:3'
    if (Get-ChildItem wrong.exe*) { throw 'A build that failed left a program.' }
    Assert-Refused ((Get-Build gone gone.exe) + "gone=$sources/gone.rt,core,std") "can't read"
    Assert-Refused ((Get-Build shapes shapes.exe) + "shapes=$sources/shapes.rt,core,std") '`shapes::main` must be defined'
    Write-Host 'Errors are reported.'

    # ---- What it can't do
    $hello = "hello=$sources/hello.rt,core,std"
    foreach ($step in 'logic','contracts','theorem','typing','verdict') {
        Assert-Refused @($step,'--crate-name','hello','--output','out',"$sources/hello.rt") 'prover'
    }
    foreach ($step in 'object','imports') {
        Assert-Refused @($step,'--crate-name','hello','--output','out',"$sources/hello.rt") "``$step``"
    }
    Assert-Refused 'link','--unproved','--crate-name','hello','--output','out','a.rto' '`link`'
    foreach ($option in '-O3','--baseline','--incremental','--watch','--notes') { Assert-Refused ((Get-Build hello out.exe) + $option + $hello) "``$option``" }
    foreach ($option in '--stack-size','--table-space','--foreign-stack') { Assert-Refused ((Get-Build hello out.exe) + $option + '65536' + $hello) "``$option``" }
    Assert-Refused ((Get-Build hello out.exe) + '--processor' + 'x86-64-v3' + $hello) '`--processor`'
    Assert-Refused 'build','--crate-name','hello','--output','out.exe',$hello '--unproved'
    Assert-Refused 'build','--unproved','--crate-name','hello','--output',"$sources/hello.rt",$hello 'overwrite'
    $usage = Invoke-Rattle '--help'
    if (!$usage.StartsWith('usage: rattle STEP') -or $usage -cmatch 'theorem|-O3|--watch') { throw "The usage is wrong:`n$usage" }
    if (Get-ChildItem out*) { throw 'A refused step wrote something.' }
    Write-Host 'What it lacks is refused.'

    # ---- The other steps. Each crate of the library is built once, as Bazel does.
    [void][IO.Directory]::CreateDirectory("$root/built")
    $below = @{}
    foreach ($line in $library + $more[0]) {
        $name, $rest = $line.Split('=', 2)
        $path, $needs = $rest.Split(',')
        $all = @($needs | Where-Object { $_ })
        $given = @($long) + '--crate-name' + $name
        foreach ($need in $all) { $given += '--interface',"built/$need.rti",'--codegen-interface',"built/$need.rtc" }
        [void](Invoke-Rattle (@('interface') + $given + '--output' + "built/$name.rti" + '--codegen-output' + "built/$name.rtc" + $path))
        [void](Invoke-Rattle (@('bodies') + $given + '--output' + "built/$name.rtb" + $path))
        $below[$name] = $given
    }
    $built = @($library + $more[0] | ForEach-Object { $name, $rest = $_.Split('=', 2); $path, $needs = $rest.Split(','); (@("$name=built/$name.rti") + $needs | Where-Object { $_ }) -join ',' })
    [void](Invoke-Rattle ((Get-Build uses frombuilt.exe) + $long + $built + $more[1]))
    Assert-Equal 'The output of uses from built crates' '50 25' (Invoke-Any ./frombuilt.exe).Said
    Remove-Item built/shapes.rtb
    Assert-Refused ((Get-Build uses frombuilt.exe) + $long + $built + $more[1]) 'shapes.rtb'
    Write-Host 'Built crates work.'

    $shapes = $below.shapes
    [void](Invoke-Rattle (@('codegen-interface') + $shapes + '--output' + 'shapes.rtc' + "$sources/shapes.rt"))
    Assert-Same 'Both ways to a codegen interface' shapes.rtc built/shapes.rtc
    [void](Invoke-Rattle (@('expand') + $shapes + '--output' + 'shapes.txt' + "$sources/shapes.rt"))
    if (![IO.File]::ReadAllText("$root/shapes.txt").Contains('fn seven')) { throw 'expand lacks a function.' }
    [void](Invoke-Rattle (@('test-list') + $shapes + '--output' + 'tests.txt' + "$sources/shapes.rt"))
    if ([IO.File]::ReadAllText("$root/tests.txt") -cnotmatch '\A[0-9a-f]{16} \S*adds_areas\n\z') { throw 'test-list lacks the test.' }
    [void](Invoke-Rattle (@('shims') + $shapes + '--output' + 'shims.rs' + "$sources/shapes.rt"))
    [void](Invoke-Rattle (@('export','--crate-name','std','--output','std.rtg','built/std.rtb')))
    if (!(Test-Path std.rtg) -or !(Test-Path shims.rs)) { throw 'A step wrote nothing.' }
    $mirs = foreach ($line in $library) {
        $name, $rest = $line.Split('=', 2)
        [void](Invoke-Rattle (@('mir') + $below[$name] + '--output' + "$name.mir" + $rest.Split(',')[0]))
        "$name.mir"
    }
    $sum = @($long) + '--crate-name' + 'sum' + '--interface' + 'built/core.rti' + '--codegen-interface' + 'built/core.rtc' + '--interface' + 'built/std.rti' + '--codegen-interface' + 'built/std.rtc'
    [void](Invoke-Rattle (@('mir') + $sum + '--output' + 'sum.mir' + "$sources/sum.rt"))
    [void](Invoke-Rattle (@('interpret','--crate-name','sum','--output','sum.txt','sum.mir') + $mirs))
    if ([IO.File]::ReadAllText("$root/sum.txt") -cnotmatch '42') { throw "The interpreter says $([IO.File]::ReadAllText("$root/sum.txt"))" }
    Write-Host 'The other steps work.'
} finally { Pop-Location }
Write-Host 'Command tests passed.'
