BeforeAll {
    $scriptPath = Join-Path $PSScriptRoot '..\SIUS-CSV-Guardian.ps1'
    $shell = (Get-Process -Id $PID).Path
    $utf8 = New-Object Text.UTF8Encoding($false)

    # $OutputReport may be empty, to let the script choose the report location itself.
    function Start-Guardian([string]$InputPath, [string]$OutputReport, [string[]]$Extra = @()) {
        $arguments = @('-NoProfile','-File',('"{0}"' -f $scriptPath),'-Path',('"{0}"' -f $InputPath),'-NoGui')
        if ($OutputReport) { $arguments += @('-ReportPath',('"{0}"' -f $OutputReport)) }
        $process = Start-Process -FilePath $shell -ArgumentList ($arguments + $Extra) -PassThru -NoNewWindow
        # Windows PowerShell 5.1 reports ExitCode as $null after WaitForExit() unless the handle is read early.
        $null = $process.Handle
        return $process
    }
    function Run-Guardian([string]$InputPath, [string]$OutputReport, [string[]]$Extra = @()) {
        $process = Start-Guardian $InputPath $OutputReport $Extra
        $process.WaitForExit()
        return $process.ExitCode
    }
    function Write-Csv([string]$FilePath, [string[]]$Rows, [string]$Eol = "`r`n") {
        [IO.File]::WriteAllText($FilePath, ($Rows -join $Eol), $utf8)
    }
    function Read-Csv([string]$FilePath) { [IO.File]::ReadAllText($FilePath, $utf8) }
    function New-Row([string]$Shooter, [string]$Flag, [int]$Fields = 28) {
        $values = @($Shooter, 'S', $Flag) + (@(1..($Fields - 3)) | ForEach-Object { "$_" })
        return ($values -join ';')
    }
}

Describe 'SIUS CSV Guardian' {
    BeforeEach {
        # Pester cleans TestDrive per Describe/Context, not per It: start every test from an empty folder.
        Get-ChildItem -LiteralPath $TestDrive -Force | Remove-Item -Recurse -Force
        $case = Join-Path $TestDrive 'input.csv'
        $upload = Join-Path $TestDrive 'Upload'
        $guardian = Join-Path $TestDrive 'Guardian'
    }

    It 'reports the same version as the VERSION file' {
        $version = (Get-Content (Join-Path $PSScriptRoot '..\VERSION') -Raw).Trim()
        (Get-Content $scriptPath -Raw) | Should -Match ([regex]::Escape("`$GuardianVersion = '$version'"))
        Write-Csv $case @((New-Row '5' '1'))
        Run-Guardian $case (Join-Path $TestDrive 'ver.txt') | Should -Be 0
        Read-Csv (Join-Path $TestDrive 'ver.txt') | Should -Match ([regex]::Escape("SIUS CSV Guardian $version report"))
    }

    Context 'default mode (repaired copy)' {
        It 'writes a repaired copy and leaves the source untouched' {
            $rows = @((New-Row '5' '0'), (New-Row '5' '1'))
            Write-Csv $case $rows
            Run-Guardian $case (Join-Path $TestDrive 'r.txt') | Should -Be 0
            Read-Csv $case | Should -Be ($rows -join "`r`n")
            $out = Read-Csv (Join-Path $upload 'input.csv')
            $out | Should -Match ';False;'
            $out | Should -Match ';True;'
            @(Get-ChildItem "$case.backup-*" -ErrorAction SilentlyContinue).Count | Should -Be 0
        }

        It 'replaces the copy from an earlier run' {
            Write-Csv $case @((New-Row '5' '0'))
            Run-Guardian $case (Join-Path $TestDrive 'r1.txt') | Should -Be 0
            Write-Csv $case @((New-Row '5' '1'))
            Run-Guardian $case (Join-Path $TestDrive 'r2.txt') | Should -Be 0
            Read-Csv (Join-Path $upload 'input.csv') | Should -Match ';True;'
        }

        It 'writes nothing but the report during dry run' {
            Write-Csv $case @((New-Row '7' '0'))
            Run-Guardian $case (Join-Path $TestDrive 'dry.txt') @('-DryRun') | Should -Be 0
            Test-Path $upload | Should -BeFalse
            Test-Path (Join-Path $TestDrive 'dry.txt') | Should -BeTrue
        }

        It 'refuses an output folder equal to the source folder' {
            Write-Csv $case @((New-Row '7' '0'))
            Run-Guardian $case (Join-Path $TestDrive 'x.txt') @('-OutputDir', ('"{0}"' -f $TestDrive)) | Should -Not -Be 0
        }

        It 'refuses a log folder equal to the output folder' {
            Write-Csv $case @((New-Row '7' '0'))
            Run-Guardian $case (Join-Path $TestDrive 'x.txt') @('-LogDir', ('"{0}"' -f $upload)) | Should -Not -Be 0
            Test-Path (Join-Path $upload 'input.csv') | Should -BeFalse
        }

        It 'keeps the report and excluded rows out of the Upload folder' {
            Write-Csv $case @((New-Row '0' '1'), (New-Row '5' '1'))
            Run-Guardian $case '' @('-ExcludePlayerZero') | Should -Be 0
            @(Get-ChildItem $upload | ForEach-Object Name) | Should -Be @('input.csv')
            @(Get-ChildItem $guardian -Filter 'input.report-*.txt').Count | Should -Be 1
            @(Get-ChildItem $guardian -Filter 'input.skipped-*.csv').Count | Should -Be 1
        }
    }

    Context '-InPlace' {
        It 'preserves repeated shooter sessions and changes only field three' {
            @('PlayerNumber;Session;Flag;Score','42;A;0;100','42;B;1;99') -join "`r`n" | Set-Content $case -NoNewline
            Run-Guardian $case (Join-Path $TestDrive 'r.txt') @('-InPlace') | Should -Be 0
            (Get-Content $case -Raw) | Should -Be (@('PlayerNumber;Session;Flag;Score','42;A;False;100','42;B;True;99') -join "`r`n")
            (Get-ChildItem "$case.backup-*").Count | Should -Be 1
        }

        It 'is idempotent' {
            '7;S1;0;10' | Set-Content $case -NoNewline
            Run-Guardian $case (Join-Path $TestDrive 'one.txt') @('-InPlace') | Should -Be 0
            $afterFirst = Get-Content $case -Raw
            Run-Guardian $case (Join-Path $TestDrive 'two.txt') @('-InPlace') | Should -Be 0
            (Get-Content $case -Raw) | Should -Be $afterFirst
            @(Get-ChildItem "$case.backup-*").Count | Should -Be 1
        }

        It 'writes nothing if SIUS changes the file after it was read' {
            $rows = @((New-Row '5' '0'))
            Write-Csv $case $rows
            $signal = Join-Path $TestDrive 'pause'
            $env:SIUS_GUARDIAN_TEST_PAUSE = $signal
            try { $process = Start-Guardian $case (Join-Path $TestDrive 'p.txt') @('-InPlace') }
            finally { Remove-Item Env:SIUS_GUARDIAN_TEST_PAUSE }
            $deadline = (Get-Date).AddSeconds(60)
            while (-not (Test-Path "$signal.ready") -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 50 }
            Test-Path "$signal.ready" | Should -BeTrue
            # SIUS appends a new session row after Guardian has read the file.
            [IO.File]::AppendAllText($case, "`r`n" + (New-Row '6' '1'), $utf8)
            [IO.File]::WriteAllText("$signal.go", '')
            $process.WaitForExit()
            $process.ExitCode | Should -Not -Be 0
            Read-Csv $case | Should -Be (($rows + (New-Row '6' '1')) -join "`r`n")
            @(Get-ChildItem "$case.backup-*" -ErrorAction SilentlyContinue).Count | Should -Be 0
        }
    }

    It 'handles quoted semicolons without shifting fields' {
        Write-Csv $case @('7;"Session;Final";0;10')
        Run-Guardian $case (Join-Path $TestDrive 'q.txt') | Should -Be 0
        Read-Csv (Join-Path $upload 'input.csv') | Should -Be '7;"Session;Final";False;10'
    }

    Context 'shooter number 0' {
        It 'detects it by position when the file has no header, and keeps the rows by default' {
            $rows = @((New-Row '0' '1'), (New-Row '147101' '1'))
            Write-Csv $case $rows
            Run-Guardian $case (Join-Path $TestDrive 'z.txt') | Should -Be 2
            (Read-Csv (Join-Path $upload 'input.csv')) -split "`r`n" | Should -HaveCount 2
            Read-Csv (Join-Path $TestDrive 'z.txt') | Should -Match 'Shooter number 0 rows: 1'
        }

        It 'detects it through a PlayerNumber header' {
            @('PlayerNumber;Session;Flag;Score','0;A;False;100','5;B;False;90') -join "`r`n" | Set-Content $case -NoNewline
            Run-Guardian $case (Join-Path $TestDrive 'h.txt') | Should -Be 2
            Read-Csv (Join-Path $TestDrive 'h.txt') | Should -Match 'Shooter number 0 rows: 2'
        }

        It 'removes the rows into a skipped file with -ExcludePlayerZero and never reassigns them' {
            $zero = @(1..10 | ForEach-Object { New-Row '0' '1' })
            $real = @(1..21 | ForEach-Object { New-Row '147101' '1' })
            Write-Csv $case ($zero + $real)
            Run-Guardian $case (Join-Path $TestDrive 'e.txt') @('-ExcludePlayerZero') | Should -Be 0
            $out = (Read-Csv (Join-Path $upload 'input.csv')) -split "`r`n"
            $out | Should -HaveCount 21
            ($out | Where-Object { $_ -notmatch '^147101;' }) | Should -BeNullOrEmpty
            ($out | ForEach-Object { ($_ -split ';').Count } | Select-Object -Unique) | Should -Be 28
            $skippedFile = @(Get-ChildItem $guardian -Filter 'input.skipped-*.csv')
            $skippedFile | Should -HaveCount 1
            $skipped = (Read-Csv $skippedFile[0].FullName) -split "`r`n" | Where-Object { $_ -ne '' }
            $skipped | Should -HaveCount 10
            ($skipped | Where-Object { $_ -notmatch '^0;' }) | Should -BeNullOrEmpty
        }
    }

    Context '-ResultPath (read by the GUI)' {
        It 'writes the outcome, the problem rows and the file paths as JSON' {
            Write-Csv $case @((New-Row '5' '0'), (New-Row '0' '1'), (New-Row '5' 'X'))
            $json = Join-Path $TestDrive 'result.json'
            Run-Guardian $case (Join-Path $TestDrive 'rp.txt') @('-ResultPath', ('"{0}"' -f $json)) | Should -Be 2
            $result = Get-Content $json -Raw | ConvertFrom-Json
            $result.status | Should -Be 'attention'
            $result.replacements | Should -Be 2
            $result.outputPath | Should -Be (Join-Path $upload 'input.csv')
            $result.reportPath | Should -Be (Join-Path $TestDrive 'rp.txt')
            @($result.problems | ForEach-Object row) | Should -Be @(2, 3)
            $result.problems[1].field | Should -Be 'field 3'
            $result.problems[1].message | Should -Match "unexpected value 'X'"
        }

        It 'says ok and names the skipped file when shooter-0 rows are set aside' {
            Write-Csv $case @((New-Row '5' '0'), (New-Row '0' '1'))
            $json = Join-Path $TestDrive 'result.json'
            Run-Guardian $case '' @('-ExcludePlayerZero', '-ResultPath', ('"{0}"' -f $json)) | Should -Be 0
            $result = Get-Content $json -Raw | ConvertFrom-Json
            $result.status | Should -Be 'warning'
            Test-Path $result.skippedPath | Should -BeTrue
            $result.problems[0].message | Should -Match 'set aside'
        }

        It 'has no output file during a dry run' {
            Write-Csv $case @((New-Row '5' '0'))
            $json = Join-Path $TestDrive 'result.json'
            Run-Guardian $case '' @('-DryRun', '-ResultPath', ('"{0}"' -f $json)) | Should -Be 0
            $result = Get-Content $json -Raw | ConvertFrom-Json
            $result.status | Should -Be 'ok'
            $result.dryRun | Should -BeTrue
            $result.outputPath | Should -BeNullOrEmpty
        }

        It 'writes status error with the reason when the run stops' {
            $json = Join-Path $TestDrive 'result.json'
            Run-Guardian (Join-Path $TestDrive 'missing.csv') '' @('-ResultPath', ('"{0}"' -f $json)) | Should -Not -Be 0
            $result = Get-Content $json -Raw | ConvertFrom-Json
            $result.status | Should -Be 'error'
            $result.message | Should -Match 'missing.csv'
        }
    }

    Context 'GUI window (Windows only)' {
        BeforeAll {
            $guiPath = Join-Path $PSScriptRoot '..\SIUS-CSV-Guardian-GUI.ps1'
            function Get-GuiState([string[]]$GuiArgs) {
                $output = & $shell -NoProfile -File $guiPath -SelfTest @GuiArgs
                return ($output -join "`n") | ConvertFrom-Json
            }
        }

        It 'starts with Check and Repair disabled when no file is chosen' -Skip:($env:OS -ne 'Windows_NT') {
            $state = Get-GuiState @()
            $state.checkEnabled | Should -BeFalse
            $state.repairEnabled | Should -BeFalse
            $state.title | Should -Match 'SIUS CSV Guardian \d'
        }

        It 'checks a file without writing it and lists the problem rows' -Skip:($env:OS -ne 'Windows_NT') {
            Write-Csv $case @((New-Row '5' '0'), (New-Row '5' 'X'))
            $state = Get-GuiState @('-Path', $case)
            $state.status | Should -Match '1 row\(s\) need attention'
            $state.status | Should -Match 'Check only, nothing was written'
            @($state.rows) -join "`n" | Should -Match "2 \| field 3 \| unexpected value 'X'"
            $state.repairEnabled | Should -BeTrue
            $state.reportEnabled | Should -BeTrue
            Test-Path $upload | Should -BeFalse
        }

        It 'reports a clean file as ready and ticks the shooter-0 option when asked' -Skip:($env:OS -ne 'Windows_NT') {
            Write-Csv $case @((New-Row '5' '0'))
            $state = Get-GuiState @('-Path', $case, '-ExcludePlayerZero')
            $state.excludeChecked | Should -BeTrue
            $state.status | Should -Match 'No problems found'
        }
    }

    Context 'header detection' {
        It 'treats a first row with a non-numeric shooter number but a 0/1 third field as data' {
            Write-Csv $case @((New-Row '' '1'), (New-Row '5' '0'))
            Run-Guardian $case (Join-Path $TestDrive 'hd.txt') | Should -Be 0
            $out = (Read-Csv (Join-Path $upload 'input.csv')) -split "`r`n"
            $out[0] | Should -Match '^;S;True;'
            $out[1] | Should -Match '^5;S;False;'
            $report = Read-Csv (Join-Path $TestDrive 'hd.txt')
            $report | Should -Match 'Header row: none'
            $report | Should -Match "Row 1 has a shooter number that is not a number \(''\)"
        }

        It 'treats a first row with a non-numeric shooter number and a non-Boolean third field as a header' {
            Write-Csv $case @('Nr;Session;Flag;Score', '5;A;0;100')
            Run-Guardian $case (Join-Path $TestDrive 'hh.txt') | Should -Be 0
            Read-Csv (Join-Path $upload 'input.csv') | Should -Be ('Nr;Session;Flag;Score', '5;A;False;100' -join "`r`n")
            Read-Csv (Join-Path $TestDrive 'hh.txt') | Should -Match 'Header row: row 1'
        }
    }

    Context 'validation' {
        It 'flags a third field that is not 0/1/True/False' {
            Write-Csv $case @((New-Row '5' '1'), (New-Row '5' 'X'))
            Run-Guardian $case (Join-Path $TestDrive 'v.txt') | Should -Be 2
            Read-Csv (Join-Path $TestDrive 'v.txt') | Should -Match "row 2 field 3: unexpected value 'X'"
        }

        It 'flags an empty file' {
            [IO.File]::WriteAllBytes($case, [byte[]]@())
            Run-Guardian $case (Join-Path $TestDrive 'empty.txt') | Should -Be 2
            Read-Csv (Join-Path $TestDrive 'empty.txt') | Should -Match 'The file contains no data rows'
            Read-Csv (Join-Path $upload 'input.csv') | Should -Be ''
        }

        It 'flags a file that has only a header row' {
            Write-Csv $case @('PlayerNumber;Session;Flag;Score')
            Run-Guardian $case (Join-Path $TestDrive 'header-only.txt') | Should -Be 2
            Read-Csv (Join-Path $TestDrive 'header-only.txt') | Should -Match 'The file contains no data rows'
        }

        It 'flags rows whose field count differs from the rest' {
            Write-Csv $case @((New-Row '5' '1'), (New-Row '5' '1'), (New-Row '5' '1' 20))
            Run-Guardian $case (Join-Path $TestDrive 'f.txt') | Should -Be 2
            Read-Csv (Join-Path $TestDrive 'f.txt') | Should -Match 'row 3: 20 fields, expected 28'
        }

        It 'leaves a row with the wrong field count unchanged' {
            $short = New-Row '5' '1' 20
            Write-Csv $case @((New-Row '5' '1'), (New-Row '5' '1'), $short)
            Run-Guardian $case (Join-Path $TestDrive 'w.txt') | Should -Be 2
            $out = (Read-Csv (Join-Path $upload 'input.csv')) -split "`r`n"
            $out[2] | Should -Be $short
            $out[0] | Should -Match ';True;'
            Read-Csv (Join-Path $TestDrive 'w.txt') | Should -Match 'Third-field Boolean replacements: 2'
        }
    }

    Context 'file handling' {
        It 'keeps non-UTF-8 bytes (Windows-1252) exactly as they were' {
            $bytes = [Text.Encoding]::GetEncoding(28591).GetBytes("5;Bj" + [char]0xF8 + "rn " + [char]0xC6 + ";1;10")
            [IO.File]::WriteAllBytes($case, $bytes)
            Run-Guardian $case (Join-Path $TestDrive 'enc.txt') | Should -Be 0
            $expected = [Text.Encoding]::GetEncoding(28591).GetBytes("5;Bj" + [char]0xF8 + "rn " + [char]0xC6 + ";True;10")
            [IO.File]::ReadAllBytes((Join-Path $upload 'input.csv')) | Should -Be $expected
        }

        It 'preserves a UTF-8 BOM and LF line endings' {
            $body = $utf8.GetBytes("5;A;0;1`n5;B;1;2`n")
            [IO.File]::WriteAllBytes($case, ([byte[]](0xEF,0xBB,0xBF) + $body))
            Run-Guardian $case (Join-Path $TestDrive 'bom.txt') | Should -Be 0
            $out = [IO.File]::ReadAllBytes((Join-Path $upload 'input.csv'))
            $out[0..2] | Should -Be @(0xEF,0xBB,0xBF)
            $utf8.GetString($out, 3, $out.Length - 3) | Should -Be "5;A;False;1`n5;B;True;2`n"
        }

        It 'keeps mixed line endings exactly as they were' {
            [IO.File]::WriteAllText($case, "5;A;0;1`r`n5;B;1;2`n5;C;0;3`r`n", $utf8)
            Run-Guardian $case (Join-Path $TestDrive 'mix.txt') | Should -Be 0
            Read-Csv (Join-Path $upload 'input.csv') | Should -BeExactly "5;A;False;1`r`n5;B;True;2`n5;C;False;3`r`n"
        }

        It 'keeps CR-only line endings' {
            [IO.File]::WriteAllText($case, "5;A;0;1`r5;B;1;2", $utf8)
            Run-Guardian $case (Join-Path $TestDrive 'cr.txt') | Should -Be 0
            Read-Csv (Join-Path $upload 'input.csv') | Should -BeExactly "5;A;False;1`r5;B;True;2"
        }

        It 'does not add a final line ending when the excluded last row had none' {
            [IO.File]::WriteAllText($case, "5;A;0;1`r`n0;B;1;2", $utf8)
            Run-Guardian $case (Join-Path $TestDrive 'last.txt') @('-ExcludePlayerZero') | Should -Be 0
            Read-Csv (Join-Path $upload 'input.csv') | Should -BeExactly '5;A;False;1'
        }

        It 'preserves UTF-16 LE with BOM' {
            $unicode = [Text.Encoding]::Unicode
            [IO.File]::WriteAllBytes($case, ([byte[]](0xFF,0xFE) + $unicode.GetBytes("5;Bj" + [char]0xF8 + "rn;0;1`r`n")))
            Run-Guardian $case (Join-Path $TestDrive 'u16.txt') | Should -Be 0
            $out = [IO.File]::ReadAllBytes((Join-Path $upload 'input.csv'))
            $out[0..1] | Should -Be @(0xFF,0xFE)
            $unicode.GetString($out, 2, $out.Length - 2) | Should -BeExactly ("5;Bj" + [char]0xF8 + "rn;False;1`r`n")
        }

        It 'warns when the selected file is already in an Upload folder' {
            New-Item -ItemType Directory -Path $upload | Out-Null
            $copy = Join-Path $upload 'input.csv'
            Write-Csv $copy @((New-Row '5' '1'))
            Run-Guardian $copy (Join-Path $TestDrive 'again.txt') | Should -Be 0
            Read-Csv (Join-Path $TestDrive 'again.txt') | Should -Match "already in an 'Upload' folder"
        }

        It 'reads a file that another process still has open for writing' {
            $stream = New-Object IO.FileStream($case, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
            try {
                $data = $utf8.GetBytes((New-Row '5' '1'))
                $stream.Write($data, 0, $data.Length); $stream.Flush()
                Run-Guardian $case (Join-Path $TestDrive 'lock.txt') | Should -Be 0
            } finally { $stream.Dispose() }
            Read-Csv (Join-Path $upload 'input.csv') | Should -Match ';True;'
        }
    }
}
