@setlocal DisableDelayedExpansion
@echo off
set "Path=%SystemRoot%\System32;%SystemRoot%;%SystemRoot%\System32\Wbem;%SystemRoot%\System32\WindowsPowerShell\v1.0\"
set "_psexe=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\reg.exe" (
  set "Path=%SystemRoot%\Sysnative;%SystemRoot%;%SystemRoot%\Sysnative\Wbem;%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\;%Path%"
  set "_psexe=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
)

set "_ps1=%~dp0install.ps1"
set "_self=%~f0"
set "_args=%*"

if not exist "%_ps1%" (
  echo ERROR: Missing "%_ps1%"
  exit /b 7
)

rem Packages: local ones next to this script if present (-Source Auto), otherwise downloaded from Microsoft.
rem Options (-Source, -WorkDir, -DownloadDir, -DownloadOnly, -NoProvision, -SkipWinget, ...) pass through.
rem Match -Source only as a whole option (" -Source " or " -Source:"), not inside a path such as D:\my-source.
set "_src=-Source Auto"
echo( %_args% _| findstr /i /r /c:" -Source[ :]" 1>nul && set "_src="

rem Started from Explorer (double-click, or Run as administrator): the window closes as soon as this script ends, so
rem install.ps1 waits for Enter (-PauseAtEnd) and the result stays readable. It runs without -NonInteractive then,
rem which would make it fail to wait. From a console, a script or CI, nothing changes.
set "_pause="
call :started_from_explorer && set "_pause=-PauseAtEnd"

rem In an administrator window the installer runs here, unattended. Otherwise it runs without -NonInteractive so
rem install.ps1 can ask for administrator rights (UAC) and continue in a new window. It passes on the options with
rem relative paths already resolved, and installs nothing without elevation (-DownloadOnly needs none).
set "_noni="
if not defined _pause whoami /groups 2>nul | findstr /i /c:"S-1-16-16384" /c:"S-1-16-12288" 1>nul && set "_noni=-NonInteractive"
"%_psexe%" -NoLogo -NoProfile %_noni% -ExecutionPolicy Bypass -File "%_ps1%" %_pause% %_src% %_args%
exit /b %ERRORLEVEL%

:started_from_explorer
rem Explorer runs a .cmd with no options, as cmd.exe /c ""<full path>" " (double-click) or "cmd.exe" /C "<full path>"
rem (Run as administrator). Without the quotes, both end in "/c <full path> ". A console, a script, a scheduled task
rem or PowerShell's "& .\Install-Store.cmd" start it in another form. Delayed expansion keeps the path's characters
rem (& ^ % !) from being parsed, and only a yes or no leaves this block.
if defined _args exit /b 1
setlocal EnableDelayedExpansion
set "_ccl=!cmdcmdline:"=!"
set "_rest=!_ccl:*/c =!"
if /i "!_rest!"=="!_self! " exit /b 0
exit /b 1
