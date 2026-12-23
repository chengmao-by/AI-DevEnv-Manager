#requires -Version 5.1
[CmdletBinding()]
param([switch]$Apply)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'RuleManager.ps1')
$targets = @(Get-DevRuleTargets)
$rule = Get-DevRuleContent -ToolRoot $PSScriptRoot
$previews = @(Get-DevRuleBatchPreview -Targets $targets -Rule $rule)
if ($Apply) {
    $results = @(Save-DevRuleBatch -Previews $previews)
    $results | Format-Table Name,Path,Success,Message -Wrap -AutoSize
    if (@($results | Where-Object { -not $_.Success }).Count) { throw '部分规则保存失败，请检查结果。' }
} else {
    $previews | Select-Object Name,Path,Exists,@{Name='NeedsUpdate';Expression={$_.Original -cne $_.Updated}} | Format-Table -AutoSize
    Write-Host '当前仅显示规则安装状态。使用 -Apply 明确安装或更新所有四种 AI 的规则。'
}
