# What a crate's proofs are made from, as in bazel/rules.bzl and bazel/proofs.bzl.

# Attributes that say how to build a crate or schedule its proofs, and nothing about what is proved.
$ignored = 'const_eval','large','sliced','threads','tags','visibility','size','proof_megabytes','o3','profile','whole_program','proves_on_build',
    'test_deps','unproved_tests','fallback',
    # Those of program_test, which say how to run the program.
    'arguments','input','interpret','loopback','optimize_too','output','signal','status','ulimits','variables'

# Reads a crate's rule. A label has no leading slashes. Without a BUILD.bazel, the crate has its folder's name and Needs.
function Read-CrateRule([string]$Folder, [string]$Name, [string[]]$Needs) {
    $rule = @{ Name = $Name; Needs = @($Needs); Unproved = @(); Axioms = @(); Depth = ''; Processor = ''; Proved = $true; UsesCore = $true; IsForeign = $false }
    if (!(Test-Path -LiteralPath "$Folder/BUILD.bazel")) { return $rule }
    $text = [regex]::Replace([IO.File]::ReadAllText("$Folder/BUILD.bazel").ReplaceLineEndings("`n"), '(?m)^\s*#.*\n', '')
    $bodies = @([regex]::Matches($text, '(?ms)^(?:rattle_(?:library|binary)|program_test)\((.*?)(?:^\)|\)$)') | ForEach-Object { $_.Groups[1].Value })
    # A list of names, each of which gets the same rule.
    $bodies += @([regex]::Matches($text, '(?ms)^\[\n    (?:rattle_(?:library|binary)|program_test)\((.*?)^    \)\n    for name\b(.*?)^\]') |
        Where-Object { $_.Groups[2].Value.Contains("`"$Name`"") } |
        ForEach-Object { ($_.Groups[1].Value -creplace '(?m)^    ', '') -creplace '\bname = name,', "name = `"$Name`"," })
    $found = @($bodies | Where-Object { $_ -cmatch "\bname = `"$([regex]::Escape($Name))`"" })
    if ($found.Count -ne 1) { throw "$Folder/BUILD.bazel has no crate named $Name." }
    $rule.Needs = @()
    $attribute = '(?s)\b(\w+) = (\[[^\]]*\](?!\s*\+)|\{[^}]*\}|"[^"]*"|\w+(?!\())'
    foreach ($it in [regex]::Matches($found[0], $attribute)) {
        $value = $it.Groups[2].Value
        $strings = @([regex]::Matches($value, '"([^"]*)"') | ForEach-Object { $_.Groups[1].Value })
        switch -CaseSensitive ($it.Groups[1].Value) {
            'name' { }
            'deps' { $rule.Needs = @($strings | ForEach-Object {
                if ($_ -cnotmatch '^(?:@rattle)?//(.+)$') { throw "$Folder needs $_, and this script only finds crates of this repository." }
                $Matches[1]
            }) }
            'unproved' { $rule.Unproved = $strings }
            'axioms' { $rule.Axioms = $strings }
            'needs_type_depth' { $rule.Depth = $value }
            'processor' { $rule.Processor = $strings[0] }
            'proved' { $rule.Proved = $value -cne 'False' }
            'uses_core' { $rule.UsesCore = $value -ceq 'True' }
            # An empty list still brings libc and Rust's std.
            { $_ -cin 'cc_deps','rust_deps' } { $rule.IsForeign = $true }
            { $_ -cin $ignored } { }
            default { throw "$Folder/BUILD.bazel gives $_, which this script doesn't know." }
        }
    }
    # Anything that the pattern missed could change what is proved.
    $given = [regex]::Matches($found[0], '(?m)(?:^    |^|, )(\w+) = ').Count
    $read = [regex]::Matches($found[0], $attribute).Count
    if ($given -ne $read) { throw "$Folder/BUILD.bazel has an attribute that this script can't read." }
    $rule
}

function Get-AnttFiles([string]$Folder, [string]$Below) {
    if (!(Test-Path -LiteralPath "$Folder/$Below")) { return @() }
    [string[]]$paths = @(Get-ChildItem -LiteralPath "$Folder/$Below" -File -Recurse -FollowSymlink -Filter '*.antt' |
        ForEach-Object { [IO.Path]::GetRelativePath($Folder, $_.FullName).Replace('\','/') })
    [Array]::Sort($paths, [StringComparer]::Ordinal)
    $paths
}

# Lists a crate and all those below it, each after what it needs.
function Get-ProvedCrates([string]$Rattle, [string]$Folder, [string[]]$Needs) {
    $all = [ordered]@{}
    $visiting = [Collections.Generic.HashSet[string]]::new()
    function Add-ProvedCrate([string]$Folder, [string]$Name, [string[]]$Needs) {
        $Folder = (Resolve-Path -LiteralPath $Folder).Path.Replace('\','/').TrimEnd('/')
        if ($all.Contains($Name)) {
            if ($all[$Name].Folder -cne $Folder) { throw "$Folder and $($all[$Name].Folder) have the same name." }
            return
        }
        if (!$visiting.Add($Name)) { throw "$Name needs itself." }
        $rule = Read-CrateRule $Folder $Name $Needs
        $Rattle = $Rattle.Replace('\','/')
        $path = $Folder.StartsWith("$Rattle/", 'OrdinalIgnoreCase') ? $Folder.Substring($Rattle.Length + 1) : $Folder
        if (!$rule.Proved) { throw "Upstream has no proof of $path." }
        $isLibrary = $path -ceq "library/$Name"
        # Many of upstream's crates have one name, so each keeps its results apart.
        $isUpstreams = $path -cne $Folder -and !$path.StartsWith('windows-arm64/')
        $labels = @($rule.Needs) + @(if ($rule.UsesCore) { 'library/core' }) | Select-Object -Unique
        foreach ($label in $labels) { Add-ProvedCrate "$Rattle/$($label.Split(':')[0])" ($label -split '[:/]')[-1] @() }

        # One that ends in .rs is in Rattle's dialect of Rust.
        $roots = @('lib.rt','main.rt','lib.rs','main.rs' | Where-Object { Test-Path -LiteralPath "$Folder/src/$_" })
        if ($roots.Count -ne 1) { throw "$Folder/src needs either a lib.rt or a main.rt." }
        $proofs = @(Get-AnttFiles $Folder 'proofs')
        # With the specs go the proofs that give its impls' members.
        $specs = @(foreach ($it in Get-AnttFiles $Folder 'specs') { "$($it.Substring(6))=$Folder/$it" }) +
            @(foreach ($it in Get-AnttFiles $Folder 'lemmas') { "Lemmas/$($it.Substring(7))=$Folder/$it" })
        $all[$Name] = [pscustomobject]@{
            Name = $Name; Folder = $Folder; Place = $isUpstreams -and !$isLibrary ? $path.Replace('/','.') : $Name
            Root = "$Folder/src/$($roots[0])"; IsProgram = $roots[0].StartsWith('main.'); IsLibrary = $isLibrary; IsForeign = $rule.IsForeign
            Needs = @($labels | ForEach-Object { ($_ -split '[:/]')[-1] }); Unproved = $rule.Unproved; Axioms = $rule.Axioms; Depth = $rule.Depth; Processor = $rule.Processor
            Specs = $specs + @(foreach ($it in $proofs) { if ($it -cmatch '^proofs/Impls(\.antt$|/)') { "../$it=$Folder/$it" } })
            Proofs = @(foreach ($it in $proofs) { "$($it.Substring(7))=$Folder/$it" })
            Sources = @(Get-ChildItem -LiteralPath "$Folder/src" -File -Recurse -FollowSymlink | Sort-Object FullName | ForEach-Object { $_.FullName.Replace('\','/') })
        }
    }
    Add-ProvedCrate $Folder ([IO.Path]::GetFileName($Folder.TrimEnd('/','\')).Replace('-','_')) $Needs
    $all
}

# The crates that add foreign code to a program and that none of its axioms names. Such code can run with no import, as a
# constructor does, so upstream refuses a program that doesn't say so. Its own needs no path.
function Get-UnnamedForeign([Collections.Specialized.OrderedDictionary]$Crates) {
    $own = @($Crates.Values)[-1]
    $named = @($own.Name) + @($own.Axioms | Where-Object { $_ -and !$_.Contains('.') } | ForEach-Object { ($_ -split '::')[0] })
    @($Crates.Values | Where-Object { $_.IsForeign -and $_.Name -cnotin $named } | ForEach-Object { $_.Name })
}

# Lists the crates of upstream at or below a folder: those that it proves, and those that it says it doesn't.
function Get-CrateFolders([string]$Rattle, [string]$Below) {
    $proved = @(); $unproved = @()
    [string[]]$folders = @(Get-ChildItem -LiteralPath "$Rattle/$Below" -File -Recurse -Filter 'BUILD.bazel' |
        Where-Object { [IO.File]::ReadAllText($_.FullName) -cmatch '(?m)^ *(?:rattle_library|rattle_binary|program_test)\(' } |
        ForEach-Object { [IO.Path]::GetRelativePath($Rattle, $_.DirectoryName).Replace('\','/') })
    [Array]::Sort($folders, [StringComparer]::Ordinal)
    foreach ($it in $folders) {
        if ((Read-CrateRule "$Rattle/$it" ($it -split '/')[-1] @()).Proved) { $proved += $it } else { $unproved += $it }
    }
    [pscustomobject]@{ Proved = $proved; Unproved = $unproved }
}
