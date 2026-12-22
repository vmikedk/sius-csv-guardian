@echo off
rem Opens the SIUS CSV Guardian window. Options are passed to it, e.g.  Run-SIUS-CSV-Guardian.cmd -ExcludePlayerZero
rem For unattended or scripted use, run SIUS-CSV-Guardian.ps1 directly (see README.md).
start "" PowerShell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0SIUS-CSV-Guardian-GUI.ps1" %*
