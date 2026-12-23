#requires -Version 5.1
$ErrorActionPreference='Stop'
$scriptPath=Join-Path $PSScriptRoot 'DevEnvManager.ps1'
$tokens=$null; $errorsFound=$null
[void][System.Management.Automation.Language.Parser]::ParseFile($scriptPath,[ref]$tokens,[ref]$errorsFound)
if ($errorsFound.Count -gt 0) { $errorsFound | Format-List | Out-Host; throw '脚本解析失败。' }
Write-Host '语法解析通过。'
$testRoot=Join-Path $env:TEMP ('DevEnvManager-test-'+[Guid]::NewGuid().ToString('N'))
$projects=Join-Path $testRoot 'projects'; $reports=Join-Path $testRoot 'reports'
foreach ($name in @('A','B')) {
    $p=Join-Path $projects $name
    $modules=Join-Path $p 'node_modules'; $venv=Join-Path $p '.venv'
    New-Item -ItemType Directory -Path $modules,$venv -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $p 'package-lock.json') -Value '{"lockfileVersion":3}' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $modules 'marker.txt') -Value 'test-only' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $p 'requirements.txt') -Value 'example==1.0' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $venv 'pyvenv.cfg') -Value 'version = 3.12.0' -Encoding UTF8
}
& $scriptPath -OnlyProjectRoots -ProjectRoots $projects -OutputDirectory $reports -SecondsPerPath 5
$report=Get-ChildItem -LiteralPath $reports -Directory | Select-Object -First 1
$data=Get-Content -LiteralPath (Join-Path $report.FullName 'report.json') -Raw | ConvertFrom-Json
if (@($data.Usage | Where-Object Kind -eq 'Project dependencies').Count -ne 2) { throw 'Node 环境识别失败。' }
if (@($data.Usage | Where-Object Kind -eq 'Virtual environment').Count -ne 2) { throw 'Python 环境识别失败。' }
if (@($data.DuplicateCandidates).Count -ne 2) { throw '重复检测失败。' }
foreach ($name in @('A','B')) { if (-not (Test-Path -LiteralPath (Join-Path $projects "$name\node_modules\marker.txt"))) { throw '测试文件缺失。' } }
if ($null -eq $data.Summary.AllocatedBytes -or $data.Summary.AllocationUnknownFiles -ne 0) { throw '实际分配空间统计失败。' }
$fileA=Join-Path $projects 'A\node_modules\marker.txt'
$fileB=Join-Path $projects 'B\node_modules\linked.txt'
New-Item -ItemType HardLink -Path $fileB -Target $fileA | Out-Null
$hardLinkReport=& $scriptPath -OnlyProjectRoots -ProjectRoots $projects -PassThru -SecondsPerPath 5
if ($hardLinkReport.Summary.DuplicateLinks -ne 1) { throw '跨目录硬链接去重失败。' }
if ($hardLinkReport.Summary.AllocatedBytes -ne $data.Summary.AllocatedBytes) { throw '硬链接不应增加实际分配空间。' }
$logicalReport=& $scriptPath -OnlyProjectRoots -ProjectRoots $projects -PassThru -LogicalOnly
if ($null -ne $logicalReport.Summary.AllocatedBytes) { throw '快速模式分配空间应为空。' }
. (Join-Path $PSScriptRoot 'RuleManager.ps1')
$rulePath=Join-Path $testRoot 'fixture-rules.md'
[IO.File]::WriteAllText($rulePath,'Existing rule')
$preview=Get-DevRulePreview $rulePath 'Test rule'
if (-not $preview.Updated.Contains('Existing rule')) { throw '合并预览丢失已有规则。' }
Save-DevRulePreview $preview | Out-Host
$repeat=Get-DevRulePreview $rulePath 'Test rule'
if ($repeat.Original -cne $repeat.Updated) { throw '规则合并不是幂等操作。' }
$change=Get-DevRulePreview $rulePath 'Updated rule'
Save-DevRulePreview $change | Out-Host
if ((Get-Content -Raw -LiteralPath $rulePath) -notmatch 'Updated rule' -or @(Get-ChildItem -LiteralPath $testRoot -Filter '*.bak').Count -ne 2) { throw '规则更新或备份失败。' }
$generatedRule=Get-DevRuleContent -ToolRoot $PSScriptRoot
if (-not $generatedRule.Contains((Join-Path $PSScriptRoot 'Check-RepositoryUpdate.ps1')) -or $generatedRule -notmatch 'git ls-remote' -or $generatedRule -notmatch '优先复用') { throw '工作前版本检查规则生成失败。' }
$fakeTargets=@('Codex','Claude','Gemini-Antigravity') | ForEach-Object { [pscustomobject]@{Name=$_;Path=(Join-Path $testRoot "$_.md")} }
$batch=@(Get-DevRuleBatchPreview -Targets $fakeTargets -Rule $generatedRule)
if ($batch.Count -ne 3 -or @($fakeTargets | Where-Object {Test-Path -LiteralPath $_.Path}).Count -ne 0) { throw '批量预览应保持只读。' }
$saved=@(Save-DevRuleBatch -Previews $batch)
if ($saved.Count -ne 3 -or @($saved | Where-Object {-not $_.Success}).Count) { throw '批量规则保存失败。' }
$repeatBatch=@(Get-DevRuleBatchPreview -Targets $fakeTargets -Rule $generatedRule)
if (@($repeatBatch | Where-Object {$_.Original -cne $_.Updated}).Count) { throw '批量规则合并重复执行产生了变化。' }
$versionCheck=& (Join-Path $PSScriptRoot 'Check-RepositoryUpdate.ps1') -TimeoutSeconds 5 -PassThru
if ($versionCheck.Repository -ne 'https://github.com/chengmao-by/AI-DevEnv-Manager' -or $versionCheck.Status -notin @('Current','Different','LocalVersionUnknown','Unavailable')) { throw '远程更新检查返回异常。' }
Write-Host "批量规则合并、工作前检查规则、仓库版本检查通过（$($versionCheck.Status)）。"
Write-Host '实际分配空间、跨目录硬链接、仅逻辑模式和规则合并自检通过。'
Write-Host "自检通过。没有执行清理；测试数据保留在：$testRoot" -ForegroundColor Green
