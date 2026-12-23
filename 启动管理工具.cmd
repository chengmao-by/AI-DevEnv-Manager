@echo off
setlocal
set "gui=%~dp0DevEnvManager-GUI.ps1"
set "guiTest="
if /i "%~1"=="-SelfTest" set "guiTest=-SelfTest"
where pwsh.exe >nul 2>nul
if not errorlevel 1 (
    pwsh.exe -NoProfile -STA -File "%gui%" %guiTest%
) else if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" (
    "%ProgramFiles%\PowerShell\7\pwsh.exe" -NoProfile -STA -File "%gui%" %guiTest%
) else (
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "$runtime = Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' -ErrorAction SilentlyContinue | Sort-Object Version -Descending | Select-Object -First 1; $exe = if ($runtime) { Join-Path $runtime.InstallLocation 'dependencies\native\powershell\pwsh.exe' }; if ($exe -and (Test-Path -LiteralPath $exe)) { if ($env:guiTest) { & $exe -NoProfile -STA -File $env:gui -SelfTest } else { & $exe -NoProfile -STA -File $env:gui }; exit $LASTEXITCODE }; $exe = Join-Path $PSHOME 'powershell.exe'; if ($env:guiTest) { & $exe -NoProfile -STA -File $env:gui -SelfTest } else { & $exe -NoProfile -STA -File $env:gui }; exit $LASTEXITCODE"
)
set "guiExit=%ERRORLEVEL%"
if not "%guiExit%"=="0" pause
exit /b %guiExit%
