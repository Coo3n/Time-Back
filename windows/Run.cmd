@echo off
cd /d "%~dp0\.."
py -3 windows\app.pyw
if errorlevel 1 pause
