@echo off
setlocal
cd /d "%~dp0"
if not exist "GameCinema.exe" (
  call "%~dp0build.cmd"
  if errorlevel 1 (
    pause
    exit /b 1
  )
)
start "" "%~dp0GameCinema.exe" %*