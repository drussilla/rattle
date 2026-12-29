# The logic that a proof is stated and checked in. It is upstream's list, in its order.

# These functions hash a library as bazel/hash_library.sh does, and are part of a script that does more.
$parsed = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/../../stage0/New-BootstrapSources.ps1", [ref]$null, [ref]$null)
foreach ($name in 'Get-ContentDigest','Get-CallTable','Get-LogicLine') {
    $found = @($parsed.FindAll({ param($it) $it -is [Management.Automation.Language.FunctionDefinitionAst] -and $it.Name -ceq $name }, $false))
    if ($found.Count -ne 1) { throw "New-BootstrapSources.ps1 has no $name." }
    . ([scriptblock]::Create($found[0].Extent.Text))
}

# Another script may be reading the file, so one that is right already stays as it is.
function Write-IfOther([string]$Path, [byte[]]$Bytes) {
    if ((Test-Path -LiteralPath $Path) -and [Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($Path), $Bytes)) { return }
    [void][IO.Directory]::CreateDirectory((Split-Path $Path))
    [IO.File]::WriteAllBytes($Path, $Bytes)
}

# Returns each library's name and folder, and the file that lists their hashes. A verdict needs the host's library too.
function Get-Logic([string]$Destination, [switch]$ForVerdict) {
    # The functions above read these two.
    $rattle = [IO.Path]::GetFullPath("$PSScriptRoot/../../..")
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $lists = @('compiler_logic','stated_logic','logic') + @(if ($ForVerdict) { 'linux_logic' })
    $text = [IO.File]::ReadAllText("$rattle/bazel/BUILD.bazel").ReplaceLineEndings("`n")
    $libraries = [ordered]@{}
    foreach ($list in $lists) {
        $body = [regex]::Match($text, "(?ms)^logic\(\n    name = `"$list`",\n.*?^\)").Value
        $found = [regex]::Matches($body, '"//([^"]+)": "([^"]+)"')
        if (!$found.Count) { throw "Upstream has no $list." }
        foreach ($it in $found) { $libraries[$it.Groups[2].Value] = $it.Groups[1].Value }
    }

    [void][IO.Directory]::CreateDirectory($Destination)
    $folders = [ordered]@{}
    $lines = foreach ($name in $libraries.Keys) {
        $label = $libraries[$name]
        if ($label -ceq 'logic/linux/table') {
            $table = Get-CallTable
            $folders[$name] = "$Destination/call-table/src"
            # antt refuses a folder that has any other file.
            if (Test-Path -LiteralPath $folders[$name]) {
                Get-ChildItem -LiteralPath $folders[$name] -File -Recurse |
                    Where-Object { [IO.Path]::GetRelativePath($folders[$name], $_.FullName).Replace('\','/') -cnotin $table.Keys } | Remove-Item
            }
            foreach ($path in $table.Keys) { Write-IfOther "$($folders[$name])/$path" $table[$path] }
        } else {
            $folder = switch -CaseSensitive -Regex ($label) {
                '^antt:std$' { 'antt/lib'; break }
                '^antt:(native|reals)$' { "antt/lib/$($Matches[1])"; break }
                '^antt:text$' { 'antt/lib/native-text'; break }
                '^antt:' { $label -creplace '^antt:', 'antt/port/'; break }
                default { $label }
            }
            $folders[$name] = "$rattle/$folder/src"
        }
        # That function has a folder of its own for each label but this one.
        Get-LogicLine ($label -ceq 'antt:text' ? 'antt/lib/native-text' : $label) $name
    }
    $hashes = "$Destination/$($ForVerdict ? 'linux' : 'logic').hashes"
    Write-IfOther $hashes ([Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n"))
    [pscustomobject]@{ Folders = $folders; Hashes = $hashes }
}
