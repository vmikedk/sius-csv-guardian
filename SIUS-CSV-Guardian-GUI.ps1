# SIUS CSV Guardian window. Only a front end: every check and repair is done by SIUS-CSV-Guardian.ps1,
# run as a hidden child process with -NoGui -ResultPath, whose JSON result this window shows.
[CmdletBinding()]
param(
    # File to preselect.
    [string]$Path,
    # Tick "set aside shooter number 0" from the start (used by Run-SIUS-CSV-Guardian-ExcludePlayerZero.cmd).
    [switch]$ExcludePlayerZero,
    # Test only: build the window, run a check on -Path, print the window's state as JSON and exit without showing it.
    [switch]$SelfTest
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# The window is started without a console, so an unexpected error must be shown in a dialog to be seen.
trap {
    if (-not $SelfTest) {
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [void][Windows.Forms.MessageBox]::Show("SIUS CSV Guardian could not continue:`r`n`r`n$($_.Exception.Message)", 'SIUS CSV Guardian', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error)
        } catch { }
    }
    break
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$enginePath = Join-Path $PSScriptRoot 'SIUS-CSV-Guardian.ps1'
$engineVersion = if ((Get-Content -LiteralPath $enginePath -Raw) -match "\`$GuardianVersion = '([^']+)'") { $Matches[1] } else { '?' }
$settingsFolder = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'SIUS-CSV-Guardian'
$lastFolderFile = Join-Path $settingsFolder 'last-folder.txt'
$script:lastResult = $null

$green = [Drawing.Color]::FromArgb(222, 242, 222)
$amber = [Drawing.Color]::FromArgb(255, 236, 200)
$red = [Drawing.Color]::FromArgb(250, 215, 215)
$neutral = [Drawing.SystemColors]::Control

# --- Running the engine -------------------------------------------------------------------------

function Quote-Argument([string]$Value) { '"' + $Value.Replace('"', '\"') + '"' }

# Returns the engine's JSON result, or an object with status 'error' and the message it printed.
function Invoke-Guardian([string]$CsvPath, [bool]$DryRun, [bool]$Exclude) {
    $resultFile = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'sius-guardian-' + [Guid]::NewGuid().ToString('N') + '.json')
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Quote-Argument $enginePath),
        '-Path', (Quote-Argument $CsvPath), '-NoGui', '-ResultPath', (Quote-Argument $resultFile))
    if ($DryRun) { $arguments += '-DryRun' }
    if ($Exclude) { $arguments += '-ExcludePlayerZero' }

    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = (Get-Process -Id $PID).Path
    $info.Arguments = $arguments -join ' '
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    try {
        $process = [Diagnostics.Process]::Start($info)
        # Read both streams while waiting, so a full pipe can never block the engine.
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        while (-not $process.WaitForExit(100)) { [Windows.Forms.Application]::DoEvents() }
        $process.WaitForExit()
        $exitCode = $process.ExitCode
        $errorText = $stderr.Result.Trim()
        [void]$stdout.Result

        # The engine writes the result file on success and, with status 'error', when it stops.
        if (Test-Path -LiteralPath $resultFile) {
            return (Get-Content -LiteralPath $resultFile -Raw -Encoding UTF8 | ConvertFrom-Json)
        }
        $message = if ($errorText) { $errorText } else { "The check stopped with exit code $exitCode." }
        return [pscustomobject]@{ status = 'error'; message = $message }
    } finally {
        if (Test-Path -LiteralPath $resultFile) { Remove-Item -LiteralPath $resultFile -Force }
    }
}

# --- The window ---------------------------------------------------------------------------------

[Windows.Forms.Application]::EnableVisualStyles()
$font = New-Object Drawing.Font('Segoe UI', 10)

$form = New-Object Windows.Forms.Form
$form.Text = "SIUS CSV Guardian $engineVersion"
$form.Font = $font
$form.AutoScaleMode = [Windows.Forms.AutoScaleMode]::Font
$form.ClientSize = New-Object Drawing.Size(720, 560)
$form.MinimumSize = New-Object Drawing.Size(600, 480)
$form.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen

$layout = New-Object Windows.Forms.TableLayoutPanel
$layout.Dock = [Windows.Forms.DockStyle]::Fill
$layout.Padding = New-Object Windows.Forms.Padding(12)
$layout.ColumnCount = 1
$layout.RowCount = 7
foreach ($style in @('AutoSize', 'AutoSize', 'AutoSize', 'AutoSize', 'AutoSize', 'Percent', 'AutoSize')) {
    if ($style -eq 'Percent') { [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent, 100))) }
    else { [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::AutoSize))) }
}
$form.Controls.Add($layout)

# 1. File choice
$filePanel = New-Object Windows.Forms.TableLayoutPanel
$filePanel.Dock = [Windows.Forms.DockStyle]::Fill
$filePanel.AutoSize = $true
$filePanel.ColumnCount = 2
[void]$filePanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent, 100)))
[void]$filePanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::AutoSize)))
$fileBox = New-Object Windows.Forms.TextBox
$fileBox.Name = 'FileBox'
$fileBox.ReadOnly = $true
$fileBox.Dock = [Windows.Forms.DockStyle]::Fill
$chooseButton = New-Object Windows.Forms.Button
$chooseButton.Name = 'ChooseButton'
$chooseButton.Text = 'Choose file...'
$chooseButton.AutoSize = $true
$filePanel.Controls.Add($fileBox, 0, 0)
$filePanel.Controls.Add($chooseButton, 1, 0)
$fileLabel = New-Object Windows.Forms.Label
$fileLabel.Text = 'SIUS CSV file:'
$fileLabel.AutoSize = $true
$layout.Controls.Add($fileLabel, 0, 0)
$layout.Controls.Add($filePanel, 0, 1)

# 2. Option
$excludeBox = New-Object Windows.Forms.CheckBox
$excludeBox.Name = 'ExcludeBox'
$excludeBox.Text = 'Set aside rows with shooter number 0 (saved separately, never given to another shooter)'
$excludeBox.AutoSize = $true
$excludeBox.Checked = [bool]$ExcludePlayerZero
$excludeBox.Margin = New-Object Windows.Forms.Padding(3, 8, 3, 8)
$layout.Controls.Add($excludeBox, 0, 2)

# 3. Actions
$actionPanel = New-Object Windows.Forms.FlowLayoutPanel
$actionPanel.AutoSize = $true
$checkButton = New-Object Windows.Forms.Button
$checkButton.Name = 'CheckButton'
$checkButton.Text = 'Check (changes nothing)'
$checkButton.AutoSize = $true
$repairButton = New-Object Windows.Forms.Button
$repairButton.Name = 'RepairButton'
$repairButton.Text = 'Repair and make upload copy'
$repairButton.AutoSize = $true
$actionPanel.Controls.Add($checkButton)
$actionPanel.Controls.Add($repairButton)
$layout.Controls.Add($actionPanel, 0, 3)

# 4. Status
$statusLabel = New-Object Windows.Forms.Label
$statusLabel.Name = 'StatusLabel'
$statusLabel.Dock = [Windows.Forms.DockStyle]::Fill
$statusLabel.AutoSize = $false
$statusLabel.Height = 64
$statusLabel.Padding = New-Object Windows.Forms.Padding(10)
$statusLabel.Font = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)
$statusLabel.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
$statusLabel.BorderStyle = [Windows.Forms.BorderStyle]::FixedSingle
$layout.Controls.Add($statusLabel, 0, 4)

# 5. Problems and warnings
$list = New-Object Windows.Forms.ListView
$list.Name = 'ProblemList'
$list.View = [Windows.Forms.View]::Details
$list.FullRowSelect = $true
$list.Dock = [Windows.Forms.DockStyle]::Fill
[void]$list.Columns.Add('Row', 60)
[void]$list.Columns.Add('Where', 80)
[void]$list.Columns.Add('What needs attention', 540)
$layout.Controls.Add($list, 0, 5)

# 6. Afterwards
$afterPanel = New-Object Windows.Forms.FlowLayoutPanel
$afterPanel.AutoSize = $true
$openUploadButton = New-Object Windows.Forms.Button
$openUploadButton.Name = 'OpenUploadButton'
$openUploadButton.Text = 'Show upload copy'
$openUploadButton.AutoSize = $true
$openReportButton = New-Object Windows.Forms.Button
$openReportButton.Name = 'OpenReportButton'
$openReportButton.Text = 'Open report'
$openReportButton.AutoSize = $true
$closeButton = New-Object Windows.Forms.Button
$closeButton.Text = 'Close'
$closeButton.AutoSize = $true
$afterPanel.Controls.Add($openUploadButton)
$afterPanel.Controls.Add($openReportButton)
$afterPanel.Controls.Add($closeButton)
$layout.Controls.Add($afterPanel, 0, 6)
$form.CancelButton = $closeButton

# --- Behaviour ----------------------------------------------------------------------------------

function Set-Status([string]$Text, [Drawing.Color]$Color) {
    $statusLabel.Text = $Text
    $statusLabel.BackColor = $Color
}

function Update-Buttons {
    $hasFile = [bool]$fileBox.Text
    $checkButton.Enabled = $hasFile
    $repairButton.Enabled = $hasFile
    $r = $script:lastResult
    $openUploadButton.Enabled = ($null -ne $r) -and ($r.status -ne 'error') -and $r.outputPath -and (Test-Path -LiteralPath $r.outputPath)
    $openReportButton.Enabled = ($null -ne $r) -and ($r.status -ne 'error') -and $r.reportPath -and (Test-Path -LiteralPath $r.reportPath)
}

function Select-File([string]$FilePath) {
    $fileBox.Text = $FilePath
    $script:lastResult = $null
    $list.Items.Clear()
    Set-Status 'Click Check to look for problems, or Repair to make the upload copy.' $neutral
    Update-Buttons
}

function Add-ListItem([string]$Row, [string]$Where, [string]$What) {
    $item = New-Object Windows.Forms.ListViewItem($Row)
    [void]$item.SubItems.Add($Where)
    [void]$item.SubItems.Add($What)
    [void]$list.Items.Add($item)
}

function Show-Result($Result) {
    $script:lastResult = $Result
    $list.Items.Clear()
    if ($Result.status -eq 'error') {
        Set-Status 'Stopped with an error. Nothing should be uploaded from this run.' $red
        Add-ListItem '' '' $Result.message
        Update-Buttons
        return
    }
    $problemCount = @($Result.problems).Count
    $done = if ($Result.dryRun) { 'Check only, nothing was written.' } else { 'Upload copy written.' }
    $replaced = if ($Result.dryRun) { "$($Result.replacements) value(s) would be repaired" } else { "$($Result.replacements) value(s) repaired" }
    switch ($Result.status) {
        'ok' {
            if ($Result.dryRun) { Set-Status "No problems found. $replaced. Click Repair to make the upload copy." $green }
            else { Set-Status "Ready to upload. $replaced. Upload the copy in the Upload folder with SPConnector." $green }
        }
        'warning' { Set-Status "$done $replaced. Read the notes below before uploading." $amber }
        default { Set-Status "$done $problemCount row(s) need attention before uploading. $replaced." $amber }
    }
    foreach ($problem in @($Result.problems)) { Add-ListItem ([string]$problem.row) ([string]$problem.field) ([string]$problem.message) }
    foreach ($warning in @($Result.warnings)) { Add-ListItem '' 'note' ([string]$warning) }
    Update-Buttons
}

function Start-Run([bool]$DryRun) {
    if (-not $fileBox.Text) { return }
    $form.UseWaitCursor = $true
    $checkButton.Enabled = $false; $repairButton.Enabled = $false; $chooseButton.Enabled = $false
    Set-Status $(if ($DryRun) { 'Checking...' } else { 'Repairing...' }) $neutral
    [Windows.Forms.Application]::DoEvents()
    try {
        $result = Invoke-Guardian $fileBox.Text $DryRun $excludeBox.Checked
    } catch {
        $result = [pscustomobject]@{ status = 'error'; message = $_.Exception.Message }
    } finally {
        $form.UseWaitCursor = $false
        $chooseButton.Enabled = $true
    }
    Show-Result $result
}

$chooseButton.Add_Click({
    $dialog = New-Object Windows.Forms.OpenFileDialog
    $dialog.Title = 'Select SIUS CSV file'
    $dialog.Filter = 'CSV files (*.csv)|*.csv|All files (*.*)|*.*'
    $start = $null
    if (Test-Path -LiteralPath $lastFolderFile) { $start = (Get-Content -LiteralPath $lastFolderFile -Raw).Trim() }
    if (-not $start -or -not (Test-Path -LiteralPath $start)) { $start = 'C:\SIUS\SiusData\Data' }
    if (Test-Path -LiteralPath $start) { $dialog.InitialDirectory = $start }
    if ($dialog.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) {
        Select-File $dialog.FileName
        try {
            if (-not (Test-Path -LiteralPath $settingsFolder)) { [void](New-Item -ItemType Directory -Path $settingsFolder) }
            [IO.File]::WriteAllText($lastFolderFile, [IO.Path]::GetDirectoryName($dialog.FileName))
        } catch { }
    }
})
$checkButton.Add_Click({ Start-Run $true })
$repairButton.Add_Click({ Start-Run $false })
$openUploadButton.Add_Click({ Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $script:lastResult.outputPath) })
$openReportButton.Add_Click({ Start-Process -FilePath $script:lastResult.reportPath })
$closeButton.Add_Click({ $form.Close() })

if ($Path) { Select-File ((Resolve-Path -LiteralPath $Path).Path) }
else { Select-File '' ; Set-Status 'Choose the SIUS CSV file to check.' $neutral }

if ($SelfTest) {
    # Exercise the real flow without showing the window, and report what the user would see.
    if ($fileBox.Text) { Start-Run $true }
    [pscustomobject]@{
        title          = $form.Text
        status         = $statusLabel.Text
        rows           = @($list.Items | ForEach-Object { @($_.SubItems | ForEach-Object { $_.Text }) -join ' | ' })
        checkEnabled   = $checkButton.Enabled
        repairEnabled  = $repairButton.Enabled
        excludeChecked = $excludeBox.Checked
        reportEnabled  = $openReportButton.Enabled
    } | ConvertTo-Json -Depth 4
    $form.Dispose()
    return
}

[void]$form.ShowDialog()
$form.Dispose()
