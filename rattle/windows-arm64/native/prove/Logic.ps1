# The logic that a proof is stated and checked in. It is upstream's list, in its order.

# These functions hash a library as bazel/hash_library.sh does, and are part of a script that does more.
$parsed = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/../../stage0/New-BootstrapSources.ps1", [ref]$null, [ref]$null)
foreach ($name in 'Get-ContentDigest','Get-CallTable','Get-LogicLine') {
    $found = @($parsed.FindAll({ param($it) $it -is [Management.Automation.Language.FunctionDefinitionAst] -and $it.Name -ceq $name }, $false))
    if ($found.Count -ne 1) { throw "New-BootstrapSources.ps1 has no $name." }
    . ([scriptblock]::Create($found[0].Extent.Text))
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
            if (Test-Path -LiteralPath "$Destination/call-table") { Remove-Item -LiteralPath "$Destination/call-table" -Recurse }
            foreach ($path in $table.Keys) {
                [void][IO.Directory]::CreateDirectory((Split-Path "$($folders[$name])/$path"))
                [IO.File]::WriteAllBytes("$($folders[$name])/$path", $table[$path])
            }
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
    [IO.File]::WriteAllText($hashes, ($lines -join "`n") + "`n")
    [pscustomobject]@{ Folders = $folders; Hashes = $hashes }
}
