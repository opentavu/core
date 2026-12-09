<#
.SYNOPSIS
  Export the OpenTavu solutions from the development environment and unpack them into src/,
  so every schema change (tables, columns, forms, views, Custom APIs, plugin steps, flows)
  shows up as a reviewable git diff instead of an opaque zip.

.DESCRIPTION
  For each solution (OpenTavu -> src/Solution, OpenTavuIntegrations -> src/Solution.Integrations):
    1. pac solution export, unmanaged and managed, into _export/ (gitignored)
    2. pac solution unpack --packagetype Both (same format as the existing src/Solution)
    3. Secret guard: strips environment variable default values and current values
       (they are set per environment, never committed) and fails if anything that looks
       like a key or connection secret appears in the unpacked files.
    4. Spanish system label guard: compares each modified Entity.xml and _managed form with
       its committed version (HEAD) and puts back the repository's Spanish (3082) labels and
       descriptions of system columns and of status cells, which the export overwrites with the
       platform's text. It fails, listing them, on 3082 labels the export dropped that it cannot
       restore safely (only confirmed drops, listed in the script, are restored).
  It never commits or pushes. Review the diff, then commit yourself.

.PARAMETER Environment
  Dataverse URL or GUID of the DEVELOPMENT environment. Default: the active pac auth profile.

.PARAMETER AuthProfile
  Name of a pac auth profile to select before exporting (pac auth list shows them).

.PARAMETER SkipIntegrations
  Only sync OpenTavu Core.

.PARAMETER NoExport
  Skip the export and unpack the zips already in _export/.

.PARAMETER Force
  Continue even if src/Solution* has uncommitted changes (they would be overwritten).
  The Spanish system label guard still compares with HEAD, not with those uncommitted changes.

.EXAMPLE
  .\tools\sync-solution.ps1 -Environment https://opentavu-dev.crm.dynamics.com
#>
[CmdletBinding()]
param(
    [string]$Environment,
    [string]$AuthProfile,
    [switch]$SkipIntegrations,
    [switch]$NoExport,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$exportDir = Join-Path $repo '_export'

$targets = @(
    @{ Name = 'OpenTavu';             Folder = 'src\Solution' },
    @{ Name = 'OpenTavuIntegrations'; Folder = 'src\Solution.Integrations' }
)
if ($SkipIntegrations) { $targets = @($targets[0]) }

function Invoke-Pac {
    param([string[]]$PacArgs)
    Write-Host "> pac $($PacArgs -join ' ')" -ForegroundColor DarkGray
    & pac @PacArgs
    if ($LASTEXITCODE -ne 0) { throw "pac $($PacArgs -join ' ') failed with exit code $LASTEXITCODE" }
}

# ---------- Preconditions ----------
foreach ($cmd in @('pac', 'git')) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) { throw "'$cmd' is not on PATH." }
}

$folders = $targets | ForEach-Object { $_.Folder -replace '\\', '/' }
$dirty = & git -C $repo status --porcelain -- $folders
if ($dirty -and -not $Force) {
    Write-Host $($dirty -join "`n")
    throw "src/Solution* has uncommitted changes. Commit or stash them first, or rerun with -Force."
}

if ($AuthProfile) { Invoke-Pac @('auth', 'select', '--name', $AuthProfile) }

Write-Host "`nSource environment:" -ForegroundColor Cyan
if ($Environment) { Write-Host "  $Environment" } else { Invoke-Pac @('org', 'who') }

New-Item -ItemType Directory -Force -Path $exportDir | Out-Null

# ---------- Export + unpack ----------
foreach ($t in $targets) {
    $zip        = Join-Path $exportDir "$($t.Name).zip"
    $zipManaged = Join-Path $exportDir "$($t.Name)_managed.zip"
    $folder     = Join-Path $repo $t.Folder

    Write-Host "`n=== $($t.Name) -> $($t.Folder) ===" -ForegroundColor Cyan

    if (-not $NoExport) {
        $envArgs = @(); if ($Environment) { $envArgs = @('--environment', $Environment) }
        Invoke-Pac (@('solution', 'export', '--name', $t.Name, '--path', $zip, '--overwrite', '--async') + $envArgs)
        Invoke-Pac (@('solution', 'export', '--name', $t.Name, '--path', $zipManaged, '--managed', '--overwrite', '--async') + $envArgs)
    }
    foreach ($z in @($zip, $zipManaged)) {
        if (-not (Test-Path $z)) { throw "Missing $z (run without -NoExport)." }
    }

    # Both: reads <name>.zip and <name>_managed.zip side by side, same layout as the existing src/Solution.
    Invoke-Pac @('solution', 'unpack', '--zipfile', $zip, '--folder', $folder, '--packagetype', 'Both', '--allowDelete', '--allowWrite', '--clobber')
}

# ---------- Line endings ----------
# .gitattributes stores text as LF. Solution Packager writes CRLF, which makes git print one
# "CRLF will be replaced by LF" warning per file. Normalize here (BOM preserved, UTF-16 skipped).
$lfExt = @('.xml', '.json', '.js', '.html', '.htm', '.css', '.resx', '.yml', '.yaml', '.txt', '.svg')
$normalized = 0
foreach ($t in $targets) {
    Get-ChildItem (Join-Path $repo $t.Folder) -Recurse -File | Where-Object { $lfExt -contains $_.Extension.ToLowerInvariant() } | ForEach-Object {
        $bytes = [IO.File]::ReadAllBytes($_.FullName)
        if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return }
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        if ($text.Contains("`r`n")) {
            [IO.File]::WriteAllBytes($_.FullName, [Text.Encoding]::UTF8.GetBytes($text.Replace("`r`n", "`n")))
            $normalized++
        }
    }
}
Write-Host "`nLine endings: $normalized files normalized to LF."

# ---------- Secret guard ----------
Write-Host "`n=== Secret guard ===" -ForegroundColor Cyan
$stripped = @()
foreach ($t in $targets) {
    $evDir = Join-Path (Join-Path $repo $t.Folder) 'environmentvariabledefinitions'
    if (-not (Test-Path $evDir)) { continue }

    Get-ChildItem $evDir -Recurse -Filter 'environmentvariabledefinition.xml' | ForEach-Object {
        $xml = [IO.File]::ReadAllText($_.FullName)
        $clean = [regex]::Replace($xml, '(?s)\s*<defaultvalue>.*?</defaultvalue>', '')
        if ($clean -ne $xml) {
            [IO.File]::WriteAllText($_.FullName, $clean, (New-Object System.Text.UTF8Encoding($false)))
            $stripped += "default value: $($_.Directory.Name)"
        }
    }
    Get-ChildItem $evDir -Recurse -Filter 'environmentvariablevalues.json' | ForEach-Object {
        Remove-Item $_.FullName -Force
        $stripped += "current value: $($_.Directory.Name)"
    }
}
if ($stripped.Count -gt 0) {
    Write-Host "Stripped (environment variables are set per environment, never committed):" -ForegroundColor Yellow
    $stripped | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
} else {
    Write-Host "No environment variable values found."
}

$patterns = @(
    '(?<![A-Za-z0-9])sk-(proj-)?[A-Za-z0-9_\-]{20,}', # OpenAI style keys
    'AccountKey=[A-Za-z0-9+/=]{20,}',                # Azure Storage connection strings
    'SharedAccessSignature=|[?&]sig=[A-Za-z0-9%]{20,}',
    '-----BEGIN [A-Z ]*PRIVATE KEY-----',
    '(?i)(api[-_]?key|client[-_]?secret|password)"?\s*[:=]\s*"[^"\s]{12,}"'
)
$textExt = @('.xml', '.json', '.js', '.html', '.htm', '.css', '.resx', '.yml', '.yaml', '.txt')
$hits = @()
foreach ($t in $targets) {
    $root = Join-Path $repo $t.Folder
    Get-ChildItem $root -Recurse -File | Where-Object { $textExt -contains $_.Extension.ToLowerInvariant() } | ForEach-Object {
        $file = $_
        foreach ($p in $patterns) {
            $m = Select-String -Path $file.FullName -Pattern $p -AllMatches -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($m) { $hits += "$($file.FullName.Substring($repo.Length + 1)):$($m.LineNumber)  [$p]" }
        }
    }
}
if ($hits.Count -gt 0) {
    Write-Host "Possible secrets in the unpacked solution. Do NOT commit until each one is removed:" -ForegroundColor Red
    $hits | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    exit 1
}
Write-Host "No secret patterns found."

# ---------- Spanish system label guard ----------
# The export writes the platform's default Spanish (3082) text for the labels and descriptions of
# system columns and for the status cells of _managed card forms, over the text the repository
# (and every environment) holds, and it drops some 3082 labels. The managed Core zip is packed from
# src/Solution, so that text would reach clients. Compare each modified file with HEAD and put the
# repository's 3082 lines back. Rule: CLAUDE.md, "Known export noise".
Write-Host "`n=== Spanish system label guard ===" -ForegroundColor Cyan

# Drops confirmed under CLAUDE.md, "Known export noise": the 3082 text equals the 1033 text and a
# clean managed install lacks it too, so the guard restores it from HEAD. Format: <table folder>|<attribute PhysicalName>|<group>.
$knownLabelDrops = @(
    'tavu_Meeting|CC|displayname',
    'tavu_OpportunityClose|CC|displayname',
    'tavu_TimeEntry|CC|displayname'
)

# One XML start or end tag (the unpacked files carry no comments, CDATA or tags split over lines).
$tagRegex = New-Object System.Text.RegularExpressions.Regex('<(/?)([A-Za-z_][\w:.\-]*)((?:[^>"''/]|/(?!>)|"[^"]*"|''[^'']*'')*)(/?)>')

function Get-HeadBlobText {
    param([string]$RelPath)
    # Raw bytes from git, decoded here as UTF-8. Windows PowerShell 5.1 would re-decode native
    # command output with the console encoding and garble the Spanish characters.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $psi.Arguments = "-C `"$repo`" cat-file blob `"HEAD:$RelPath`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $errTask = $proc.StandardError.ReadToEndAsync()
    $ms = New-Object System.IO.MemoryStream
    $proc.StandardOutput.BaseStream.CopyTo($ms)
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) { throw "git cat-file blob HEAD:$RelPath failed: $($errTask.Result)" }
    return (ConvertFrom-Utf8Bytes $ms.ToArray())
}

function ConvertFrom-Utf8Bytes {
    param([byte[]]$Bytes)
    $bom = ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)
    $start = 0; if ($bom) { $start = 3 }
    # Strict decoder: invalid UTF-8 throws instead of turning into U+FFFD.
    $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($Bytes, $start, $Bytes.Length - $start)
    return @{ Bom = $bom; Lines = $text.Split([char]"`n") }
}

function Get-XmlAttributeValue {
    param([string]$Attrs, [string]$Name)
    $m = [regex]::Match($Attrs, "(?:^|\s)$Name=""([^""]*)""")
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Add-LabelEntry {
    param($Group, [string]$Attrs, [int]$Index, [string]$Line)
    $lang = Get-XmlAttributeValue $Attrs 'languagecode'
    $text = Get-XmlAttributeValue $Attrs 'description'
    if ($lang -eq '1033' -and $null -eq $Group.L1033) { $Group.L1033 = $Index; $Group.T1033 = $text }
    if ($lang -eq '3082' -and $null -eq $Group.L3082) { $Group.L3082 = $Index; $Group.T3082 = $text; $Group.Line3082 = $Line }
}

function New-LabelGroup { return @{ L1033 = $null; T1033 = $null; L3082 = $null; T3082 = $null; Line3082 = $null } }

# Entity.xml: per attribute (PhysicalName), IsCustomField and the 1033/3082 entries of the four
# guarded groups. Option labels (states, statuses, options) are deliberately not read.
function Get-EntityLabelGroups {
    param([string[]]$Lines)
    $groupPaths = @{
        'displaynames/displayname'           = 'displayname'
        'Descriptions/Description'           = 'Description'
        'optionset/displaynames/displayname' = 'optionset displayname'
        'optionset/Descriptions/Description' = 'optionset Description'
    }
    $result = @{}
    $stack = New-Object 'System.Collections.Generic.List[string]'
    $attr = $null; $attrDepth = -1
    for ($i = 0; $i -lt $Lines.Length; $i++) {
        $line = $Lines[$i]
        foreach ($m in $tagRegex.Matches($line)) {
            $name = $m.Groups[2].Value
            if ($m.Groups[1].Value -eq '/') {
                if ($stack.Count -gt 0) { $stack.RemoveAt($stack.Count - 1) }
                if ($attr -and $stack.Count -eq $attrDepth) { $attr = $null; $attrDepth = -1 }
                continue
            }
            $attrs = $m.Groups[3].Value
            $selfClosing = ($m.Groups[4].Value -eq '/')
            $depth = $stack.Count
            if (-not $attr) {
                if ($name -eq 'attribute' -and -not $selfClosing) {
                    $physical = Get-XmlAttributeValue $attrs 'PhysicalName'
                    if ($physical -and -not $result.ContainsKey($physical)) {
                        $attr = @{ Custom = $null; Groups = @{} }
                        $attrDepth = $depth
                        $result[$physical] = $attr
                    }
                }
            } else {
                $rel = (@($stack.GetRange($attrDepth + 1, $depth - $attrDepth - 1)) + $name) -join '/'
                if ($rel -eq 'IsCustomField') {
                    $cm = [regex]::Match($line, '<IsCustomField>\s*(\d)\s*</IsCustomField>')
                    if ($cm.Success) { $attr.Custom = $cm.Groups[1].Value }
                } elseif ($groupPaths.ContainsKey($rel)) {
                    $g = $groupPaths[$rel]
                    if (-not $attr.Groups.ContainsKey($g)) { $attr.Groups[$g] = New-LabelGroup }
                    Add-LabelEntry $attr.Groups[$g] $attrs $i $line
                }
            }
            if (-not $selfClosing) { $stack.Add($name) }
        }
    }
    return $result
}

# _managed form: per cell id, whether its control is bound to statuscode or statecode, and the
# 1033/3082 entries of the cell's own <labels>. Only status cells are returned.
function Get-FormStatusCells {
    param([string[]]$Lines)
    $result = @{}
    $stack = New-Object 'System.Collections.Generic.List[string]'
    $cells = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $Lines.Length; $i++) {
        $line = $Lines[$i]
        foreach ($m in $tagRegex.Matches($line)) {
            $name = $m.Groups[2].Value
            if ($m.Groups[1].Value -eq '/') {
                if ($stack.Count -gt 0) { $stack.RemoveAt($stack.Count - 1) }
                if ($cells.Count -gt 0 -and $stack.Count -eq $cells[$cells.Count - 1].Depth) {
                    $cell = $cells[$cells.Count - 1]
                    $cells.RemoveAt($cells.Count - 1)
                    if ($cell.Status -and $cell.Id -and -not $result.ContainsKey($cell.Id)) { $result[$cell.Id] = $cell.Group }
                }
                continue
            }
            $attrs = $m.Groups[3].Value
            $selfClosing = ($m.Groups[4].Value -eq '/')
            $depth = $stack.Count
            if ($name -eq 'cell' -and -not $selfClosing) {
                [void]$cells.Add(@{ Id = (Get-XmlAttributeValue $attrs 'id'); Depth = $depth; Status = $false; Group = (New-LabelGroup) })
            } elseif ($cells.Count -gt 0) {
                $cell = $cells[$cells.Count - 1]
                $rel = (@($stack.GetRange($cell.Depth + 1, $depth - $cell.Depth - 1)) + $name) -join '/'
                if ($rel -eq 'control') {
                    $field = Get-XmlAttributeValue $attrs 'datafieldname'
                    if ($field -eq 'statuscode' -or $field -eq 'statecode') { $cell.Status = $true }
                } elseif ($rel -eq 'labels/label') {
                    Add-LabelEntry $cell.Group $attrs $i $line
                }
            }
            if (-not $selfClosing) { $stack.Add($name) }
        }
    }
    return $result
}

# Applies the changed/added/dropped rules to one group. Returns 'restored', 'removed', 'known',
# 'stop' or $null (no difference), and queues the line edit.
function Compare-LabelGroup {
    param($HeadGroup, $WorkGroup, [bool]$MayRestoreDrop, $Edits)
    $h = $null; if ($HeadGroup -and $null -ne $HeadGroup.L3082) { $h = $HeadGroup }
    $w = $null; if ($WorkGroup -and $null -ne $WorkGroup.L3082) { $w = $WorkGroup }
    if ($h -and $w) {
        if ($h.T3082 -ceq $w.T3082) { return $null }
        [void]$Edits.Add(@{ Index = $w.L3082; Op = 'replace'; Text = $h.Line3082 })
        return 'restored'
    }
    if ($w) {
        [void]$Edits.Add(@{ Index = $w.L3082; Op = 'remove'; Text = $null })
        return 'removed'
    }
    if ($h) {
        if ($MayRestoreDrop -and $h.T3082 -ceq $h.T1033 -and $WorkGroup -and $null -ne $WorkGroup.L1033) {
            [void]$Edits.Add(@{ Index = $WorkGroup.L1033; Op = 'insert'; Text = $h.Line3082 })
            return 'known'
        }
        return 'stop'
    }
    return $null
}

$entityPattern = '^src/Solution[^/]*/Entities/([^/]+)/Entity\.xml$'
$formPattern   = '^src/Solution[^/]*/Entities/[^/]+/FormXml/[^/]+/[^/]+_managed\.xml$'
$labelStatus = & git -C $repo -c core.quotepath=off status --porcelain --untracked-files=all -- $folders
$labelReport = @()
$labelStops  = @()
$labelTotals = @{ restored = 0; removed = 0; known = 0 }
foreach ($entry in @($labelStatus)) {
    if (-not $entry -or $entry.Length -lt 4) { continue }
    $code = $entry.Substring(0, 2)
    $rel = $entry.Substring(3).Trim('"')
    $isEntity = $rel -match $entityPattern
    $tableName = $null; if ($isEntity) { $tableName = $Matches[1] }
    $isForm = $rel -match $formPattern
    if (-not ($isEntity -or $isForm)) { continue }

    if ($code -eq '??' -or $code[0] -eq 'A') {
        if ($isEntity) {
            Write-Host "  new table ${tableName}: the 3082 labels of its system columns are the platform's text; check them with the Web API before committing" -ForegroundColor Yellow
        }
        continue
    }
    if ($code -notmatch 'M') { continue }

    $full = Join-Path $repo ($rel -replace '/', '\')
    $work = ConvertFrom-Utf8Bytes ([IO.File]::ReadAllBytes($full))
    $head = Get-HeadBlobText $rel
    $edits = New-Object System.Collections.ArrayList
    $counts = @{ restored = 0; removed = 0; known = 0 }

    if ($isEntity) {
        $headAttrs = Get-EntityLabelGroups $head.Lines
        $workAttrs = Get-EntityLabelGroups $work.Lines
        foreach ($physical in @($workAttrs.Keys | Sort-Object)) {
            if (-not $headAttrs.ContainsKey($physical)) { continue }
            $ha = $headAttrs[$physical]; $wa = $workAttrs[$physical]
            if ($ha.Custom -ne '0' -or $wa.Custom -ne '0') { continue }
            foreach ($g in @('displayname', 'Description', 'optionset displayname', 'optionset Description')) {
                $known = $knownLabelDrops -contains "$tableName|$physical|$g"
                $result = Compare-LabelGroup $ha.Groups[$g] $wa.Groups[$g] $known $edits
                if ($result -eq 'stop') {
                    $labelStops += "${rel}: $physical ${g}: 3082 `"$($ha.Groups[$g].T3082)`" dropped by the export"
                } elseif ($result) { $counts[$result]++ }
            }
        }
    } else {
        $headCells = Get-FormStatusCells $head.Lines
        $workCells = Get-FormStatusCells $work.Lines
        foreach ($id in @($workCells.Keys | Sort-Object)) {
            if (-not $headCells.ContainsKey($id)) { continue }   # a new cell stays as exported
            $result = Compare-LabelGroup $headCells[$id] $workCells[$id] $false $edits
            if ($result -eq 'stop') {
                $labelStops += "${rel}: $id label: 3082 `"$($headCells[$id].T3082)`" dropped by the export"
            } elseif ($result) { $counts[$result]++ }
        }
    }

    if ($edits.Count -gt 0) {
        # Line edits only, bottom up so the indexes stay valid. Every other byte is kept as is.
        $lines = New-Object 'System.Collections.Generic.List[string]'
        $lines.AddRange([string[]]$work.Lines)
        foreach ($e in @($edits | Sort-Object { $_.Index } -Descending)) {
            switch ($e.Op) {
                'replace' { $lines[$e.Index] = $e.Text }
                'remove'  { $lines.RemoveAt($e.Index) }
                'insert'  { $lines.Insert($e.Index + 1, $e.Text) }
            }
        }
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes(($lines -join "`n"))
        if ($work.Bom) { $bytes = [byte[]](0xEF, 0xBB, 0xBF) + $bytes }
        [IO.File]::WriteAllBytes($full, [byte[]]$bytes)
        foreach ($k in @('restored', 'removed', 'known')) { $labelTotals[$k] += $counts[$k] }
        $labelReport += "${rel}: $($counts.restored) restored, $($counts.removed) removed, $($counts.known) restored (known drop)"
    }
}
if ($labelReport.Count -gt 0) {
    Write-Host "Put back the repository's 3082 labels (the export writes the platform's text):" -ForegroundColor Yellow
    $labelReport | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    Write-Host ("Total: {0} files, {1} restored, {2} removed, {3} restored (known drop)." -f $labelReport.Count, $labelTotals.restored, $labelTotals.removed, $labelTotals.known)
} else {
    Write-Host "No Spanish system label changes found."
}
if ($labelStops.Count -gt 0) {
    Write-Host "3082 labels dropped by the export that the guard cannot restore safely:" -ForegroundColor Red
    $labelStops | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    Write-Host "For each one, confirm with the Web API that the environment holds it (then restore it from the repository)," -ForegroundColor Red
    Write-Host "or that it equals the 1033 text and a managed install also lacks it (then add it to `$knownLabelDrops)." -ForegroundColor Red
    Write-Host "Otherwise it is a real gap: do not commit, report it. Restorations above stay in the working tree." -ForegroundColor Red
    exit 1
}

# ---------- Summary ----------
Write-Host "`n=== Result ===" -ForegroundColor Cyan
foreach ($t in $targets) {
    $sx = Join-Path (Join-Path $repo $t.Folder) 'Other\Solution.xml'
    if (Test-Path $sx) {
        $ver = ([xml](Get-Content $sx -Raw)).ImportExportXml.SolutionManifest.Version
        Write-Host ("{0,-22} version {1}" -f $t.Name, $ver)
    }
}
$status = & git -C $repo status --porcelain --untracked-files=all -- $folders
$added    = @($status | Where-Object { $_ -match '^\?\?|^A ' }).Count
$modified = @($status | Where-Object { $_ -match '^ M|^M ' }).Count
$deleted  = @($status | Where-Object { $_ -match '^ D|^D ' }).Count
Write-Host "Files: $added new, $modified modified, $deleted deleted."
if ($status) {
    Write-Host "`nNext: review, then commit schema and code together:" -ForegroundColor Cyan
    Write-Host "  git add src/Solution src/Solution.Integrations"
    Write-Host "  git diff --cached --stat -- src/Solution src/Solution.Integrations"
    Write-Host "  git commit -m 'chore(solution): sync from dev <version>'"
} else {
    Write-Host "No schema changes since the last sync."
}
