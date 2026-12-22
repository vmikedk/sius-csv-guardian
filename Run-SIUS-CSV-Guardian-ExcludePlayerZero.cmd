@echo off
rem Same as Run-SIUS-CSV-Guardian.cmd, with "Set aside rows with shooter number 0" already ticked.
call "%~dp0Run-SIUS-CSV-Guardian.cmd" -ExcludePlayerZero
