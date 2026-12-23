#requires -Version 5.1
function Get-DevRuleTargets {
    $codex = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $claude = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    @(
        [pscustomobject]@{Name='Codex';Path=(Join-Path $codex 'AGENTS.md')}
        [pscustomobject]@{Name='Claude Code';Path=(Join-Path $claude 'CLAUDE.md')}
        [pscustomobject]@{Name='Gemini CLI / Antigravity（共享规则）';Path=(Join-Path $env:USERPROFILE '.gemini\GEMINI.md')}
    )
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
