@echo off
rem Same as Run-SIUS-CSV-Guardian.cmd, but sets aside rows with shooter number 0
rem (saved to Guardian\<name>.skipped-<timestamp>.csv next to the source file; never reassigned).
call "%~dp0Run-SIUS-CSV-Guardian.cmd" -ExcludePlayerZero
exit /b %ERRORLEVEL%
