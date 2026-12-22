[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [string]$Path,
    [switch]$DryRun,
    [switch]$NoGui,
    [string]$ReportPath,
    # Folder for the repaired copy. Default: an "Upload" folder next to the source file.
    [string]$OutputDir,
    # Legacy behaviour: modify the source file itself (a backup is made first).
    [switch]$InPlace,
    # Folder for the report and the excluded shooter-0 rows. Default: a "Guardian" folder next to the
    # source file. Kept apart from the Upload folder so that only the repaired copy is there.
    [string]$LogDir,
    # Also write the result as JSON to this file (used by SIUS-CSV-Guardian-GUI.ps1).
    [string]$ResultPath,
    # 1-based column holding the shooter number when the file has no PlayerNumber header.
    [ValidateRange(1,1000)]
    [int]$PlayerColumn = 1,
    # Expected number of fields per row. 0 = use the most common count in the file.
    [ValidateRange(0,1000)]
    [int]$ExpectedFields = 0,
    # Remove rows whose shooter number is 0 from the output and save them to <name>.skipped.csv.
    # Rows are never reassigned to another shooter.
    [switch]$ExcludePlayerZero
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
# Keep in step with the VERSION file (a test checks this).
$GuardianVersion = '4.1.0'

# Double-clicked users see no console error, so show any error that stops the script in a dialog too.
# 'break' then lets the error end the script as before, with a nonzero exit code.
trap {
    if (-not $NoGui) {
        try {
            Add-Type -AssemblyName System.Windows.Forms
            $text = "SIUS CSV Guardian $GuardianVersion stopped with an error:`r`n`r`n$($_.Exception.Message)`r`n`r`nDo not upload anything from this run. Fix the problem and run again."
            [void][Windows.Forms.MessageBox]::Show($text,'SIUS CSV Guardian',[Windows.Forms.MessageBoxButtons]::OK,[Windows.Forms.MessageBoxIcon]::Error)
        } catch { }
    }
    # Tell a program that reads -ResultPath (the GUI) why the run stopped.
    if ($ResultPath) {
        try {
            $errorResult = [pscustomobject]@{ version = $GuardianVersion; status = 'error'; message = $_.Exception.Message }
            [IO.File]::WriteAllText($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ResultPath), ($errorResult | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
        } catch { }
    }
    break
}

function Get-CsvFields {
    param([string]$Line)
    $fields = New-Object System.Collections.Generic.List[object]
    $start = 0; $inQuotes = $false; $i = 0
    while ($i -lt $Line.Length) {
        $c = $Line[$i]
        if ($c -eq '"') {
            if ($inQuotes -and ($i + 1) -lt $Line.Length -and $Line[$i + 1] -eq '"') { $i += 2; continue }
            $inQuotes = -not $inQuotes
        } elseif ($c -eq ';' -and -not $inQuotes) {
            $fields.Add([pscustomobject]@{ Start=$start; Length=$i-$start; Raw=$Line.Substring($start,$i-$start) })
            $start = $i + 1
        }
        $i++
    }
    if ($inQuotes) { throw 'Unbalanced quote in CSV row.' }
    $fields.Add([pscustomobject]@{ Start=$start; Length=$Line.Length-$start; Raw=$Line.Substring($start) })
    # The leading comma keeps a single-field result an array instead of unrolling it.
    return ,$fields.ToArray()
}

function Get-UnquotedValue {
    param([string]$Raw)
    if ($Raw.Length -ge 2 -and $Raw[0] -eq '"' -and $Raw[$Raw.Length-1] -eq '"') {
        return $Raw.Substring(1,$Raw.Length-2).Replace('""','"')
    }
    return $Raw
}

function Replace-Field {
    param([string]$Line, $Field, [string]$Value)
    return $Line.Substring(0,$Field.Start) + $Value + $Line.Substring($Field.Start+$Field.Length)
}

# Reads a file while allowing other processes (SIUS) to keep it open, retrying if it is locked.
function Read-BytesShared {
    param([string]$FilePath, [int]$Attempts = 5, [int]$DelayMs = 1000)
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            $stream = New-Object IO.FileStream($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            try {
                $memory = New-Object IO.MemoryStream
                $stream.CopyTo($memory)
                return ,$memory.ToArray()
            } finally { $stream.Dispose() }
        } catch {
            if ($attempt -ge $Attempts) {
                throw "Could not read '$FilePath' after $Attempts attempts. It may be locked by another process (for example SIUS Data). Close it or try again. Details: $($_.Exception.Message)"
            }
            Start-Sleep -Milliseconds $DelayMs
        }
    }
}

# Size and last-write time, to notice SIUS writing to the file while Guardian is running.
function Get-FileStamp {
    param([string]$FilePath)
    # The length comes from an open handle: on NTFS the directory entry of a file that another
    # program has open can show an old size.
    $stream = New-Object IO.FileStream($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try { $length = $stream.Length } finally { $stream.Dispose() }
    return "$length|$([IO.File]::GetLastWriteTimeUtc($FilePath).Ticks)"
}

# Test hook only: when SIUS_GUARDIAN_TEST_PAUSE is set, signal "<value>.ready" and wait for "<value>.go",
# so a test can change the source file at this exact point. Does nothing in normal use.
function Wait-TestPause {
    $signal = $env:SIUS_GUARDIAN_TEST_PAUSE
    if (-not $signal) { return }
    [IO.File]::WriteAllText("$signal.ready", '')
    $deadline = (Get-Date).AddSeconds(60)
    while (-not (Test-Path -LiteralPath "$signal.go") -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 50 }
}

# Decodes strictly. A file that is not valid UTF-8 (and has no BOM) is decoded as Latin-1,
# which round-trips every byte exactly, so characters such as aeo/AEO in Windows-1252 are never replaced.
function Read-TextPreservingEncoding {
    param([byte[]]$Bytes)
    $offset = 0
    $bom = [byte[]]@()
    $note = ''
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        $encoding = New-Object Text.UTF8Encoding($false,$true); $bom = [byte[]](0xEF,0xBB,0xBF); $offset = 3
    } elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        $encoding = [Text.Encoding]::Unicode; $bom = [byte[]](0xFF,0xFE); $offset = 2
    } elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        $encoding = [Text.Encoding]::BigEndianUnicode; $bom = [byte[]](0xFE,0xFF); $offset = 2
    } else {
        $encoding = New-Object Text.UTF8Encoding($false,$true)
    }
    try {
        $text = $encoding.GetString($Bytes,$offset,$Bytes.Length-$offset)
    } catch {
        if ($bom.Length) { throw }
        $encoding = [Text.Encoding]::GetEncoding(28591)
        $text = $encoding.GetString($Bytes,0,$Bytes.Length)
        $note = 'The file is not valid UTF-8 and was handled byte-for-byte as a single-byte encoding (probably Windows-1252). Characters were not altered.'
    }
    return [pscustomobject]@{ Text=$text; Encoding=$encoding; Bom=$bom; Note=$note }
}

function Write-TextAtomically {
    param([string]$FilePath,[string]$Text,$Encoding,[byte[]]$Bom)
    $directory = [IO.Path]::GetDirectoryName($FilePath)
    if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory) }
    $temp = [IO.Path]::Combine($directory, ('.guardian-' + [IO.Path]::GetRandomFileName() + '.tmp'))
    try {
        $body = $Encoding.GetBytes($Text)
        $all = New-Object byte[] ($Bom.Length + $body.Length)
        if ($Bom.Length) { [Array]::Copy($Bom,0,$all,0,$Bom.Length) }
        [Array]::Copy($body,0,$all,$Bom.Length,$body.Length)
        [IO.File]::WriteAllBytes($temp,$all)
        # [NullString]::Value, not $null: PowerShell passes $null to a string parameter as '', which Replace rejects.
        if (Test-Path -LiteralPath $FilePath) { [IO.File]::Replace($temp,$FilePath,[NullString]::Value) }
        else { [IO.File]::Move($temp,$FilePath) }
    } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force } }
}

function Show-FilePicker {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object Windows.Forms.OpenFileDialog
    $dialog.Title = 'Select SIUS CSV file'
    $dialog.Filter = 'CSV files (*.csv)|*.csv|All files (*.*)|*.*'
    if (Test-Path 'C:\SIUS\SiusData\Data') { $dialog.InitialDirectory='C:\SIUS\SiusData\Data' }
    if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return $null }
    return $dialog.FileName
}

if (-not $Path) {
    if ($NoGui) { throw 'Supply a CSV path when using -NoGui.' }
    $Path = Show-FilePicker
    if (-not $Path) { Write-Host 'Cancelled. No file was changed.'; exit 0 }
}
$Path = (Resolve-Path -LiteralPath $Path).Path
if ([IO.Path]::GetExtension($Path) -ne '.csv') { throw 'The selected file is not a .csv file.' }

$sourceDir = [IO.Path]::GetDirectoryName($Path)
$baseName = [IO.Path]::GetFileNameWithoutExtension($Path)
if ($InPlace) {
    $outputPath = $Path
    $outputFolder = $sourceDir
} else {
    if (-not $OutputDir) { $OutputDir = Join-Path $sourceDir 'Upload' }
    $outputFolder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
    if ($outputFolder.TrimEnd('\','/') -ieq $sourceDir.TrimEnd('\','/')) {
        throw 'OutputDir must be a different folder than the source file. Use -InPlace to modify the original.'
    }
    $outputPath = Join-Path $outputFolder ([IO.Path]::GetFileName($Path))
}
if (-not $LogDir) { $LogDir = Join-Path $sourceDir 'Guardian' }
$logFolder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogDir)
if (-not $InPlace -and $logFolder.TrimEnd('\','/') -ieq $outputFolder.TrimEnd('\','/')) {
    throw 'LogDir must be a different folder than OutputDir, so that only the repaired copy is in the upload folder.'
}
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
# Timestamped, so a file from an earlier run is never mistaken for this run's result.
$skippedPath = Join-Path $logFolder "$baseName.skipped-$stamp.csv"

$stampBeforeRead = Get-FileStamp $Path
$source = Read-TextPreservingEncoding (Read-BytesShared $Path)
$sourceChangedWhileReading = (Get-FileStamp $Path) -ne $stampBeforeRead
if ($sourceChangedWhileReading -and $InPlace -and -not $DryRun) {
    throw "'$Path' changed while it was being read (SIUS may still be writing to it). Nothing was written. Finish the session in SIUS and run again."
}
$newline = if ($source.Text.Contains("`r`n")) { "`r`n" } elseif ($source.Text.Contains("`n")) { "`n" } else { [Environment]::NewLine }
# Each row keeps its own line ending, so a file with mixed endings comes out exactly as it went in.
# The capture group makes Split return the endings too: line, ending, line, ending, ..., last line.
$parts = [regex]::Split($source.Text, "(`r`n|`n|`r)")
$lineList = New-Object System.Collections.Generic.List[string]
$endingList = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $parts.Length; $i += 2) {
    $lineList.Add($parts[$i])
    $endingList.Add($(if ($i + 1 -lt $parts.Length) { $parts[$i + 1] } else { '' }))
}
# A final line ending leaves an empty last piece that is not a row.
if ($lineList.Count -gt 1 -and $lineList[$lineList.Count-1] -eq '') {
    $lineList.RemoveAt($lineList.Count-1); $endingList.RemoveAt($endingList.Count-1)
}
$lines = $lineList.ToArray()
$endings = $endingList.ToArray()

$warnings = New-Object System.Collections.Generic.List[string]
# Each issue keeps its row and message apart (for -ResultPath) and its report line ($_.Text).
$issues = New-Object System.Collections.Generic.List[object]
function Add-Issue([int]$Row, [string]$Message, [string]$Where = '') {
    $issues.Add([pscustomobject]@{ Row = $Row; Field = $Where; Message = $Message; Text = "row $Row$(if ($Where) { " $Where" }): $Message" })
}
$invalidRows = New-Object System.Collections.Generic.List[int]
$badValueRows = New-Object System.Collections.Generic.List[int]
$playerZeroRows = New-Object System.Collections.Generic.List[int]
$outLines = New-Object System.Collections.Generic.List[string]
$skippedLines = New-Object System.Collections.Generic.List[string]
$changed = 0; $inspected = 0
if ($source.Note) { $warnings.Add($source.Note) }
if (-not $InPlace -and -not $PSBoundParameters.ContainsKey('OutputDir') -and [IO.Path]::GetFileName($sourceDir) -ieq 'Upload') {
    $warnings.Add("The selected file is already in an 'Upload' folder, so it is probably a repaired copy. Select the original SIUS file instead; the copy is written to '$outputFolder'.")
}
if ($sourceChangedWhileReading) { $warnings.Add('The source file changed while it was being read (SIUS may still be writing to it). The repaired copy may be missing the newest rows; run again once the session is finished.') }

# Pass 1: parse every row once.
$parsed = New-Object object[] $lines.Count
$parseErrors = @{}
$firstRow = -1
for ($row=0; $row -lt $lines.Count; $row++) {
    if ([string]::IsNullOrWhiteSpace($lines[$row])) { continue }
    if ($firstRow -lt 0) { $firstRow = $row }
    try { $parsed[$row] = Get-CsvFields $lines[$row] } catch { $parseErrors[$row] = $_.Exception.Message }
}

# Header detection: a PlayerNumber header names the column. Otherwise the first row is a header
# only if its shooter field is not a number AND its third field is not a 0/1/True/False value:
# a data row with an empty or odd shooter number must not be skipped as if it were a header.
$playerIndex = $PlayerColumn - 1
$headerRow = -1
$booleanLike = '^(0|1|true|false)$'
if ($firstRow -ge 0 -and $null -ne $parsed[$firstRow]) {
    $first = $parsed[$firstRow]
    $named = -1
    for ($i=0; $i -lt $first.Count; $i++) {
        if ((Get-UnquotedValue $first[$i].Raw).Trim() -ieq 'PlayerNumber') { $named = $i; break }
    }
    if ($named -ge 0) {
        $playerIndex = $named; $headerRow = $firstRow
    } elseif ($first.Count -gt $playerIndex) {
        $firstShooter = (Get-UnquotedValue $first[$playerIndex].Raw).Trim()
        $firstThird = if ($first.Count -ge 3) { (Get-UnquotedValue $first[2].Raw).Trim() } else { '' }
        if ($firstShooter -notmatch '^\d+$') {
            if ($firstThird -match $booleanLike) {
                $warnings.Add("Row $($firstRow+1) has a shooter number that is not a number ('$firstShooter') but its field 3 holds a 0/1/True/False value, so it was treated as data, not as a header. Check that row.")
            } else {
                $headerRow = $firstRow
            }
        }
    }
}
if ($headerRow -ge 0) { $warnings.Add("Row $($headerRow+1) was treated as a header and left unchanged.") }

# Expected field count: explicit, otherwise the most common count among data rows.
$counts = @{}
for ($row=0; $row -lt $lines.Count; $row++) {
    if ($row -eq $headerRow -or $null -eq $parsed[$row]) { continue }
    $n = $parsed[$row].Count
    if ($counts.ContainsKey($n)) { $counts[$n] = $counts[$n] + 1 } else { $counts[$n] = 1 }
}
$expected = $ExpectedFields
if ($expected -le 0 -and $counts.Count -gt 0) {
    $expected = [int](($counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key)
}

# Pass 2: repair, validate, and optionally set aside shooter-0 rows.
for ($row=0; $row -lt $lines.Count; $row++) {
    $original = $lines[$row]
    $number = $row + 1
    if ([string]::IsNullOrWhiteSpace($original)) { $outLines.Add($original + $endings[$row]); continue }
    $inspected++
    if ($parseErrors.ContainsKey($row)) {
        $invalidRows.Add($number); Add-Issue $number $parseErrors[$row]
        $outLines.Add($original + $endings[$row]); continue
    }
    if ($row -eq $headerRow) { $outLines.Add($original + $endings[$row]); continue }

    $fields = $parsed[$row]
    if ($fields.Count -lt 3) {
        $invalidRows.Add($number); Add-Issue $number "only $($fields.Count) field(s), field 3 is missing"
        $outLines.Add($original + $endings[$row]); continue
    }
    if ($expected -gt 0 -and $fields.Count -ne $expected) {
        # Fields may be shifted in a row of the wrong length, so field 3 is not trusted: leave the row as it is.
        $invalidRows.Add($number); Add-Issue $number "$($fields.Count) fields, expected $expected"
        $outLines.Add($original + $endings[$row]); continue
    }

    $line = $original
    $converted = $false
    $third = (Get-UnquotedValue $fields[2].Raw).Trim()
    if ($third -ceq '0' -or $third -ceq '1') {
        $replacement = if ($third -eq '0') { 'False' } else { 'True' }
        if ($fields[2].Raw.StartsWith('"')) { $replacement = '"' + $replacement + '"' }
        $line = Replace-Field $line $fields[2] $replacement
        $converted = $true
    } elseif ($third -ine 'true' -and $third -ine 'false') {
        $badValueRows.Add($number); Add-Issue $number "unexpected value '$third' (expected 0, 1, True or False)" 'field 3'
    }

    if ($fields.Count -gt $playerIndex -and (Get-UnquotedValue $fields[$playerIndex].Raw).Trim() -match '^0+$') {
        $playerZeroRows.Add($number)
        if ($ExcludePlayerZero) { $skippedLines.Add($original); continue }
    }

    $outLines.Add($line + $endings[$row])
    if ($converted) { $changed++ }
}

if ($playerZeroRows.Count) {
    if ($ExcludePlayerZero) {
        $warnings.Add("Shooter number 0 (field $($playerIndex+1)) was found in $($playerZeroRows.Count) row(s). They were removed from the output and saved to '$skippedPath'. They were NOT reassigned to any shooter; check them manually.")
    } else {
        $warnings.Add("Shooter number 0 (field $($playerIndex+1)) was found. These rows remain in the output and DGI is likely to answer HTTP 500. Re-run with -ExcludePlayerZero to set them aside. They are never reassigned to another shooter.")
    }
}
# An export with no data rows most likely means the export went wrong, not that there is nothing to do.
$dataRows = $inspected - $(if ($headerRow -ge 0) { 1 } else { 0 })
if ($dataRows -le 0) { $warnings.Add('The file contains no data rows. Check the SIUS export before uploading anything.') }
if ($invalidRows.Count) { $warnings.Add('Some rows could not be safely parsed or have an unexpected field count and were left unchanged.') }
if ($badValueRows.Count) { $warnings.Add('Some rows have a third field that SPConnector cannot parse as Boolean. They were left unchanged.') }

$resultText = [string]::Concat($outLines.ToArray())
# If the source had no final line ending and its last row was excluded, do not end the output with one.
if ($endings.Length -gt 0 -and $endings[$endings.Length-1] -eq '') { $resultText = $resultText -replace '(\r\n|\n|\r)$', '' }
$backup = "$Path.backup-$stamp"
if (-not $ReportPath) { $ReportPath = Join-Path $logFolder "$baseName.report-$stamp.txt" }
$mode = if ($DryRun) { 'DRY RUN - nothing written except this report' } elseif ($InPlace) { 'REPAIR IN PLACE' } else { 'REPAIR TO COPY' }
$headerText = if ($headerRow -ge 0) { "row $($headerRow+1)" } else { 'none' }
$report = New-Object System.Collections.Generic.List[string]
$report.AddRange([string[]]@(
    "SIUS CSV Guardian $GuardianVersion report", "Mode: $mode", "Source file: $Path",
    "Output file: $(if ($DryRun) { '(dry run)' } else { $outputPath })",
    "Rows inspected: $inspected", "Header row: $headerText",
    "Shooter number field: $($playerIndex+1)", "Expected fields per row: $(if ($expected -gt 0) { $expected } else { 'unknown' })",
    "Third-field Boolean replacements: $changed",
    "Shooter number 0 rows: $(if($playerZeroRows.Count){$playerZeroRows -join ', '}else{'none detected'})",
    "Shooter number 0 rows excluded: $(if ($ExcludePlayerZero) { $skippedLines.Count } else { 'no (-ExcludePlayerZero not used)' })",
    "Unparseable, short or wrong-length rows: $(if($invalidRows.Count){$invalidRows -join ', '}else{'none'})",
    "Rows with unexpected third-field value: $(if($badValueRows.Count){$badValueRows -join ', '}else{'none'})",
    'Session handling: no rows were merged, deduplicated, reordered, or assigned to another shooter.',
    "Warnings: $(if($warnings.Count){$warnings -join ' | '}else{'none'})"
))
if ($issues.Count) { $report.Add('Details:'); foreach ($item in $issues) { $report.Add("  - $($item.Text)") } }

if (-not $DryRun) {
    # Saved first, so the excluded rows exist somewhere before they disappear from the output.
    if ($skippedLines.Count) {
        $skippedText = [string]::Join($newline,$skippedLines.ToArray()) + $newline
        Write-TextAtomically $skippedPath $skippedText $source.Encoding $source.Bom
        $report.Add("Excluded rows saved to: $skippedPath")
    }
    if ($InPlace) {
        if ($changed -gt 0 -or $skippedLines.Count -gt 0) {
            Wait-TestPause
            # Rows SIUS added after the read are not in $resultText, so replacing the file now would lose them.
            if ((Get-FileStamp $Path) -ne $stampBeforeRead) {
                throw "'$Path' changed after it was read (SIUS may still be writing to it). Nothing was written, so no rows were lost. Finish the session in SIUS and run again."
            }
            Copy-Item -LiteralPath $Path -Destination $backup -ErrorAction Stop
            try {
                Write-TextAtomically $Path $resultText $source.Encoding $source.Bom
            } catch [IO.IOException] {
                throw "Could not replace '$Path'. It may be open in another program (for example SIUS Data). The original is unchanged and a backup is at '$backup'. Close it and run again, or run without -InPlace. Details: $($_.Exception.Message)"
            }
            $report.Add("Backup: $backup")
        } else { $report.Add('Backup: not created because the CSV required no changes.') }
    } else {
        Write-TextAtomically $outputPath $resultText $source.Encoding $source.Bom
        $report.Add('Source file: left untouched.')
    }
}
$reportFolder = [IO.Path]::GetDirectoryName($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath))
if (-not (Test-Path -LiteralPath $reportFolder)) { [void](New-Item -ItemType Directory -Path $reportFolder) }
[IO.File]::WriteAllLines($ReportPath,$report.ToArray(),(New-Object Text.UTF8Encoding($true)))
$report | ForEach-Object { Write-Host $_ }
Write-Host "Report: $ReportPath"

$unresolved = ($dataRows -le 0) -or ($invalidRows.Count -gt 0) -or ($badValueRows.Count -gt 0) -or (($playerZeroRows.Count -gt 0) -and -not $ExcludePlayerZero)

if ($ResultPath) {
    # The same facts as the report, for a program to read: the GUI shows these instead of parsing text.
    $problems = New-Object System.Collections.Generic.List[object]
    foreach ($item in $issues) { $problems.Add([pscustomobject]@{ row = $item.Row; field = $item.Field; message = $item.Message }) }
    $zeroMessage = if ($ExcludePlayerZero) { 'shooter number 0: set aside, not in the copy' } else { 'shooter number 0: still in the copy, DGI is likely to answer HTTP 500' }
    foreach ($zeroRow in $playerZeroRows) { $problems.Add([pscustomobject]@{ row = $zeroRow; field = "field $($playerIndex+1)"; message = $zeroMessage }) }
    $result = [pscustomobject]@{
        version            = $GuardianVersion
        status             = $(if ($unresolved) { 'attention' } elseif ($warnings.Count) { 'warning' } else { 'ok' })
        dryRun             = [bool]$DryRun
        inPlace            = [bool]$InPlace
        sourcePath         = $Path
        outputPath         = $(if ($DryRun) { $null } else { $outputPath })
        outputFolder       = $outputFolder
        reportPath         = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath)
        skippedPath        = $(if (-not $DryRun -and $skippedLines.Count) { $skippedPath } else { $null })
        rowsInspected      = $inspected
        dataRows           = $dataRows
        replacements       = $changed
        headerRow          = $(if ($headerRow -ge 0) { $headerRow + 1 } else { $null })
        playerZeroRows     = @($playerZeroRows.ToArray())
        playerZeroExcluded = [bool]$ExcludePlayerZero
        warnings           = @($warnings.ToArray())
        problems           = @($problems.ToArray() | Sort-Object row)
    }
    $resultFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ResultPath)
    [IO.File]::WriteAllText($resultFull, ($result | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
}

if (-not $NoGui) {
    Add-Type -AssemblyName System.Windows.Forms
    $icon = if ($warnings.Count) { [Windows.Forms.MessageBoxIcon]::Warning } else { [Windows.Forms.MessageBoxIcon]::Information }
    [void][Windows.Forms.MessageBox]::Show(($report -join [Environment]::NewLine),'SIUS CSV Guardian',[Windows.Forms.MessageBoxButtons]::OK,$icon)
}
if ($unresolved) { exit 2 }
