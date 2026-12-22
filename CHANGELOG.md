# Changelog

## 4.1.0

- New window (`SIUS-CSV-Guardian-GUI.ps1`), opened by both `.cmd` files with no console window. It has a file chooser that remembers the last folder, a shooter-0 checkbox, separate Check (dry run) and Repair buttons, a coloured status line, a list of the rows that need attention, and buttons that open the upload copy and the report.
- The window only shows results; the repair is still done by `SIUS-CSV-Guardian.ps1`, run in the background.
- New `-ResultPath` option: writes the result, including the reason when a run stops, as JSON.
- `.gitattributes` keeps `.cmd` files with Windows line endings.

## 4.0.0

Breaking changes: the report and excluded rows move to a `Guardian` folder, the excluded-rows file is renamed, and a file with no data rows now gives exit code 2.

- An error that stops the run is shown in a dialog when the tool is double-clicked, not only in the console.
- The report names the Guardian version that made it.
- Line endings are kept row by row, so a file with mixed endings is no longer normalised.
- A warning when the selected file is already in an `Upload` folder (probably a repaired copy).
- Fixed a test helper that read no exit code on Windows PowerShell 5.1.
- A release workflow builds the ZIP for each version tag.

- Rows with the wrong field count are now really left unchanged (3.0.0 still converted their third field while the report said they were unchanged).
- The report and excluded shooter-0 rows are written to a `Guardian` folder (`-LogDir`) instead of the `Upload` folder, so only the repaired copy is there to upload.
- The excluded-rows file is timestamped (`<name>.skipped-<timestamp>.csv`), so a file from an earlier run is never mistaken for the current one.
- `-InPlace` refuses to replace the source if it changed after it was read, so rows SIUS added meanwhile are not lost; excluded rows are saved before the source is replaced; a locked file gives a clear message.
- A first row with a non-numeric shooter number is only treated as a header when its third field is not `0/1/True/False`; before, a data row with an empty shooter number was silently skipped as a header.
- A file with no data rows (empty, or only a header) now gives a warning and exit code 2 instead of reporting success.
- In copy mode, a source that changed while it was being read gives a warning.
- Fixed: replacing an existing file failed (`File.Replace` got an empty string instead of null), which broke `-InPlace` and every repeated run on the same file.
- Tests start each case from an empty TestDrive (Pester only cleans it per Context, so earlier tests leaked files into later ones).
- Windows CI runs the tests on Windows PowerShell 5.1 and PowerShell 7.

## 3.0.0

- Default is now to write a repaired copy to an `Upload` folder (`-OutputDir`) and leave the SIUS file untouched; `-InPlace` restores the old behaviour.
- Shooter number 0 is detected by position (`-PlayerColumn`, default 1) when the file has no `PlayerNumber` header; a non-numeric first row is treated as a header.
- New `-ExcludePlayerZero` sets those rows aside in `<name>.skipped.csv`. Rows are never reassigned.
- Reads the file with shared access and retries, so a file still open in SIUS can be read.
- Strict UTF-8 decoding with a byte-exact fallback, so Windows-1252 characters are no longer replaced.
- Validates field count and the third-field value; reports row and field for every issue.
- Removed the restore-on-failure copy that could overwrite newer data; temp files are named `.guardian-*.tmp`.
- Tests rewritten for the new behaviour; fixed a CRLF-sensitive assertion.

## 2.0.0

- Converts confirmed third-field `0`/`1` values to `False`/`True`.
- Preserves repeated shooters and multiple sessions as independent rows.
- Adds dry-run, timestamped backups, atomic writes, and human-readable reports.
- Detects header-based `PlayerNumber 0` cases without mutating ambiguous data.
- Adds quoted-field parsing, encoding preservation, tests, documentation, and MIT license.
