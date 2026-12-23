#requires -Version 5.1
function Get-DevRuleTargets {
    $codex = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $claude = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $codexRule = Join-Path $codex 'AGENTS.md'
    $codexOverride = Join-Path $codex 'AGENTS.override.md'
    if ([IO.File]::Exists($codexOverride) -and -not [string]::IsNullOrWhiteSpace([IO.File]::ReadAllText($codexOverride))) {
        $codexRule = $codexOverride
    }
    @(
        [pscustomobject]@{Name='Codex';Path=$codexRule}
        [pscustomobject]@{Name='Claude Code';Path=(Join-Path $claude 'CLAUDE.md')}
        [pscustomobject]@{Name='Gemini CLI / Antigravity（共享规则）';Path=(Join-Path $env:USERPROFILE '.gemini\GEMINI.md')}
    )
}

function Get-DevRuleContent {
    param([string]$ToolRoot = $PSScriptRoot)
    $template = [IO.File]::ReadAllText((Join-Path $ToolRoot 'rules\Codex-AGENTS.md'))
    $checker = (Join-Path $ToolRoot 'Check-RepositoryUpdate.ps1').Replace("'","''")
    $scanner = (Join-Path $ToolRoot 'DevEnvManager.ps1').Replace("'","''")
    $local = @(
        '## 本机工具入口'
        ''
        '- 工作前优先使用当前轮次的 DevEnvManager Hook 检查结果；若没有该结果，在可用的 PowerShell 7 中执行：`& ''' + $checker + ''' -PassThru`。'
        '- 需要针对当前项目核查时执行：`& ''' + $scanner + ''' -OnlyProjectRoots -ProjectRoots (Get-Location).Path -LogicalOnly -PassThru`。'
        '- 若当前运行环境无法访问上述 Windows 路径，可通过仓库 URL 进行只读版本检查，并直接检查当前项目已有环境。'
    ) -join "`r`n"
    $local + "`r`n`r`n" + $template
}

function Get-DevRuleBatchPreview {
    param([object[]]$Targets,[string]$Rule)
    foreach ($target in $Targets) {
        $preview = Get-DevRulePreview -Path $target.Path -Rule $Rule
        $preview | Add-Member -NotePropertyName Name -NotePropertyValue $target.Name -PassThru
    }
}

function Save-DevRuleBatch {
    param([object[]]$Previews)
    foreach ($preview in $Previews) {
        try {
            $message = Save-DevRulePreview $preview
            [pscustomobject]@{Name=$preview.Name;Path=$preview.Path;Success=$true;Message=$message}
        } catch {
            [pscustomobject]@{Name=$preview.Name;Path=$preview.Path;Success=$false;Message=$_.Exception.Message}
        }
    }
}

function Get-DevRulePreview {
    param([string]$Path,[string]$Rule)
    if ([string]::IsNullOrWhiteSpace($Rule)) { throw '规则内容不能为空。' }
    $start = '<!-- DevEnvManager:begin -->'
    $end = '<!-- DevEnvManager:end -->'
    if ($Rule.Contains($start) -or $Rule.Contains($end)) { throw '规则正文不能包含管理标记。' }
    $existing = if ([IO.File]::Exists($Path)) { [IO.File]::ReadAllText($Path) } else { '' }
    $block = "$start`r`n$($Rule.Trim())`r`n$end"
    $first = $existing.IndexOf($start,[StringComparison]::Ordinal)
    $last = $existing.IndexOf($end,[StringComparison]::Ordinal)
    if ($first -ge 0 -or $last -ge 0) {
        if ($first -lt 0 -or $last -lt $first -or $existing.IndexOf($start,$first+$start.Length,[StringComparison]::Ordinal) -ge 0 -or $existing.IndexOf($end,$last+$end.Length,[StringComparison]::Ordinal) -ge 0) {
            throw '文件中的管理标记异常，请手工修复。'
        }
        $updated = $existing.Substring(0,$first) + $block + $existing.Substring($last+$end.Length)
    } elseif ($existing.Contains($Rule.Trim())) {
        $updated = $existing
    } else {
        $updated = $existing + $(if ($existing) {"`r`n`r`n"}) + $block + "`r`n"
    }
    [pscustomobject]@{Path=$Path;Original=$existing;Updated=$updated;Exists=[IO.File]::Exists($Path)}
}

function Save-DevRulePreview {
    param($Preview)
    $path = $Preview.Path
    $parent = [IO.Path]::GetDirectoryName($path)
    # Avoid replacing a linked file or creating a file through a linked parent.
    for ($check = $path; $check; $check = [IO.Path]::GetDirectoryName($check)) {
        if (Test-Path -LiteralPath $check) {
            $item = Get-Item -LiteralPath $check -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "拒绝写入链接路径：$check" }
        }
    }
    $exists = [IO.File]::Exists($path)
    $current = if ($exists) {[IO.File]::ReadAllText($path)} else {''}
    if ($exists -ne $Preview.Exists -or $current -cne $Preview.Original) { throw '规则文件已变化，请重新预览。' }
    if ($current -ceq $Preview.Updated) { return '内容已一致。' }
    [void][IO.Directory]::CreateDirectory($parent)
    $temp = Join-Path $parent ('.devenv-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllText($temp,$Preview.Updated,[Text.UTF8Encoding]::new($false))
    if ($exists) {
        $backup = $path + '.devenv-' + [Guid]::NewGuid().ToString('N') + '.bak'
        [IO.File]::Replace($temp,$path,$backup)
        return "已保存，备份：$backup"
    }
    [IO.File]::Move($temp,$path)
    return '已创建规则文件。'
}
