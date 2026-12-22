# SIUS CSV Guardian 4.1

A cautious Windows utility that prepares SIUS CSV exports for DGI SPConnector while preserving every shooting-session row.

## Confirmed repair

The utility changes only the third semicolon-separated field when its complete value is `0` or `1`:

- `0` becomes `False`
- `1` becomes `True`

SPConnector 1.3.0 reads that field with `Boolean.Parse`, which only accepts `False`/`True`. Rows are never merged, deduplicated or reordered. If the same shooter has several sessions, each stays a separate row.

By default the **original file is not touched**: the repaired copy is written to an `Upload` folder next to it (`-OutputDir` to change). Point SPConnector at that copy. The report and any excluded rows go to a separate `Guardian` folder next to the source (`-LogDir` to change), so `Upload` holds only the file to send.

`-InPlace` modifies the source instead and makes a `.backup-YYYYMMDD-HHMMSS` first. If the file changes while Guardian runs (SIUS still writing), nothing is written and the run stops with an error, so rows SIUS just added are never lost.

## Shooter number 0

An upload containing a result group with shooter number 0 made DGI answer HTTP 500. The utility finds these rows by position (field 1, `-PlayerColumn` to change) when the file has no header, or through a `PlayerNumber` header when there is one. A first row with a non-numeric shooter field is treated as a header only if its third field is not `0`, `1`, `True` or `False`; otherwise it is processed as data and the report warns about it, so a data row is never skipped as a header.

- Default: rows are kept and reported (exit code 2).
- `-ExcludePlayerZero` (or `Run-SIUS-CSV-Guardian-ExcludePlayerZero.cmd`): rows are removed from the repaired copy and saved to `Guardian\<name>.skipped-<timestamp>.csv`. They are **never reassigned** to another shooter; review them by hand.

## Validation

- Field count per row is compared with `-ExpectedFields` (default: the most common count in the file; SIUS Data 7.5p exports 28).
- A third field that is not `0/1/True/False` is reported with row and field number and left unchanged.
- Rows with the wrong field count are reported and left unchanged, because their fields may be shifted.
- Unparseable rows are reported and left unchanged. The remaining rows are still processed.
- A file with no data rows (empty, or only a header) is reported and gives exit code 2, since it most likely means the export went wrong.

## Windows use

1. Finish the shooting session. A file still open in SIUS is read with shared access and retried a few times; if it is still locked, close SIUS or try again.
2. Download `SIUS-CSV-Guardian-<version>.zip` from the [Releases page](https://github.com/vmikedk/sius-csv-guardian/releases/latest) and extract it to a normal folder.
3. Double-click `Run-SIUS-CSV-Guardian.cmd`. The SIUS CSV Guardian window opens. (`Run-SIUS-CSV-Guardian-ExcludePlayerZero.cmd` opens it with the shooter-0 option already ticked.)
4. Click **Choose file...** and select the CSV. The window remembers the folder for next time.
5. Optionally tick **Set aside rows with shooter number 0**.
6. Click **Check (changes nothing)** to see what would happen, or **Repair and make upload copy**.
7. Read the coloured status line and the list below it:
   - **Green:** ready to upload.
   - **Amber:** read the listed rows and notes first.
   - **Red:** the run stopped with an error; do not upload anything from that run.

   **Open report** shows the full report, saved in the `Guardian` folder.
8. Click **Show upload copy** to open the `Upload` folder with the file selected. Upload that file through SPConnector, then check the result in DGI.

The window only shows results: every check and repair is done by `SIUS-CSV-Guardian.ps1`, the same script used for unattended runs below.

## Dry run and unattended use

```powershell
PowerShell.exe -NoProfile -ExecutionPolicy Bypass -File .\SIUS-CSV-Guardian.ps1 -Path "C:\SIUS\SiusData\Data\20261114.csv" -DryRun -NoGui
```

Remove `-DryRun` to write the copy. Without `-NoGui`, a file picker and a result dialog are shown instead of the window. Options: `-OutputDir`, `-LogDir`, `-ReportPath`, `-ResultPath` (the result as JSON, used by the window), `-InPlace`, `-PlayerColumn`, `-ExpectedFields`, `-ExcludePlayerZero`. Exit codes: `0` = no unresolved rows; `2` = unresolved shooter 0 rows (not excluded), malformed/short/wrong-length rows, an unexpected third-field value, or no data rows at all; other nonzero = error.

## Compatibility and assumptions

- Windows PowerShell 5.1 or PowerShell 7.
- Semicolon-delimited CSV, including correctly escaped quoted fields.
- UTF-8, UTF-8 BOM, UTF-16 LE and UTF-16 BE are preserved. A BOM-less file that is not valid UTF-8 is handled byte for byte (for example Windows-1252), so characters such as æ, ø, å are not altered.
- Line endings (CRLF, LF, CR, or a mix) are kept exactly as they are, row by row.
- Embedded newlines inside quoted fields are not supported.

## Tests

Pester 5 tests are in `tests/SIUS-CSV-Guardian.Tests.ps1`:

```powershell
Invoke-Pester .\tests
```

## Open source

Licensed under the MIT License. See `LICENSE`.
