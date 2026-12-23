@echo off
setlocal
set "hookScript=%~dp0Invoke-RepositoryHook.ps1"
set "hookClient=%~1"
if /i not "%hookClient%"=="Codex" if /i not "%hookClient%"=="Antigravity" exit /b 1
if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" (
    "%ProgramFiles%\PowerShell\7\pwsh.exe" -NoProfile -NonInteractive -File "%hookScript%" -Client %hookClient%
) else (
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$runtime = Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' -ErrorAction SilentlyContinue | Sort-Object Version -Descending | Select-Object -First 1; $exe = if ($runtime) { Join-Path $runtime.InstallLocation 'dependencies\native\powershell\pwsh.exe' }; if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }; if ($exe -and (Test-Path -LiteralPath $exe)) { [Console]::InputEncoding = [Text.UTF8Encoding]::new($false); [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding; [Console]::In.ReadToEnd() | & $exe -NoProfile -NonInteractive -File $env:hookScript -Client $env:hookClient; exit $LASTEXITCODE }; exit 1"
)
exit /b %ERRORLEVEL%
