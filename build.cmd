@echo off
setlocal
cd /d "%~dp0"
set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
  echo csc.exe not found.
  exit /b 1
)
"%CSC%" /nologo /target:winexe /codepage:65001 /optimize+ /win32icon:src\app.ico /out:GameCinema.exe src\GameCinema.cs
if errorlevel 1 (
  echo Build failed: GameCinema.exe
  exit /b 1
)
echo Build OK: GameCinema.exe
exit /b 0