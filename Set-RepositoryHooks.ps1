#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('All','Codex','Antigravity')][string]$Client = 'All',
    [switch]$Apply
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'RuleManager.ps1')
$launcher = Join-Path $PSScriptRoot 'Run-RepositoryHook.cmd'
if (-not [IO.File]::Exists($launcher)) { throw '找不到 Hook 启动器。' }
$codexHome = if ($env:CODEX_HOME) {$env:CODEX_HOME} else {Join-Path $env:USERPROFILE '.codex'}
$targets = @(
    [pscustomobject]@{Name='Codex';Path=(Join-Path $codexHome 'hooks.json')}
    [pscustomobject]@{Name='Antigravity';Path=(Join-Path $env:USERPROFILE '.gemini\config\hooks.json')}
)
if ($Client -ne 'All') { $targets = @($targets | Where-Object Name -eq $Client) }

function Set-JsonProperty($Object,[string]$Name,$Value) {
    $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
}

$previews = foreach ($target in $targets) {
    $exists = [IO.File]::Exists($target.Path)
    $original = if ($exists) {[IO.File]::ReadAllText($target.Path)} else {''}
    $configuration = if ($original.Trim()) {$original | ConvertFrom-Json} else {[pscustomobject]@{}}
    if ($configuration -isnot [pscustomobject]) { throw "Hook 配置根必须是对象：$($target.Path)" }
    if ($target.Name -eq 'Codex') {
        if ($null -eq $configuration.hooks) { Set-JsonProperty $configuration 'hooks' ([pscustomobject]@{}) }
        if ($configuration.hooks -isnot [pscustomobject]) { throw 'Codex hooks 必须是对象。' }
        $handler = [pscustomobject]@{type='command';command="cmd.exe /d /c call `"$launcher`" Codex";timeout=30;statusMessage='AI DevEnv repository check'}
        $groups = @($configuration.hooks.UserPromptSubmit | Where-Object { $null -ne $_ })
        $found = $false
        foreach ($group in $groups) {
            foreach ($existingHandler in @($group.hooks)) {
                if ($existingHandler.statusMessage -eq $handler.statusMessage -and $existingHandler.command -match 'Run-RepositoryHook\.cmd') {
                    if ($found) { throw '存在重复的 DevEnvManager Codex Hook。' }
                    $existingHandler.command=$handler.command; $existingHandler.timeout=$handler.timeout
                    $found=$true
                }
            }
        }
        if (-not $found) { $groups += [pscustomobject]@{hooks=@($handler)} }
        Set-JsonProperty $configuration.hooks 'UserPromptSubmit' $groups
    } else {
        $name='DevEnvManager.RepositoryCheck'
        $existing = $configuration.PSObject.Properties[$name]
        if ($existing -and @($existing.Value.PreInvocation | Where-Object {$_.command -match 'Run-RepositoryHook\.cmd'}).Count -eq 0) {
            throw '同名 Antigravity Hook 已存在，请先核对。'
        }
        $handler = [pscustomobject]@{type='command';command="call `"$launcher`" Antigravity";timeout=30}
        Set-JsonProperty $configuration $name ([pscustomobject]@{enabled=$true;PreInvocation=@($handler)})
    }
    [pscustomobject]@{Name=$target.Name;Path=$target.Path;Exists=$exists;Original=$original;Updated=($configuration | ConvertTo-Json -Depth 80)}
}
if ($Apply) {
    $results = @(Save-DevRuleBatch -Previews @($previews))
    $results | Format-Table Name,Path,Success,Message -Wrap -AutoSize
    if (@($results | Where-Object {-not $_.Success}).Count) { throw 'Hook 配置保存失败。' }
} else {
    $previews | Select-Object Name,Path,@{Name='NeedsUpdate';Expression={$_.Original -cne $_.Updated}} | Format-Table -AutoSize
    Write-Host '仅预览，使用 -Apply 安装。Codex 仍需要在客户端审核并信任新增 Hook。'
}
