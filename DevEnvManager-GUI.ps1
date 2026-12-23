#requires -Version 5.1
param([switch]$SelfTest)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
. (Join-Path $PSScriptRoot 'RuleManager.ps1')
[Windows.Forms.Application]::EnableVisualStyles()
$engine = Join-Path $PSScriptRoot 'DevEnvManager.ps1'
$script:report = $null
$script:worker = $null
$script:pending = $null
$script:updateWorker = $null
$script:updatePending = $null
$script:updateReport = $null
$script:closingRequested = $false
$script:rulePreview = $null
$script:failure = $null

function New-Label($text) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $text
    $label.AutoSize = $true
    $label.Margin = New-Object Windows.Forms.Padding(8,10,8,5)
    $label
}
function New-Button($text) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $text
    $button.AutoSize = $true
    $button.Height = 34
    $button.FlatStyle = 'Flat'
    $button.Margin = New-Object Windows.Forms.Padding(5)
    $button
}
function New-Flow {
    $flow = New-Object Windows.Forms.FlowLayoutPanel
    $flow.Dock = 'Fill'
    $flow.AutoSize = $true
    $flow.WrapContents = $true
    $flow.Padding = New-Object Windows.Forms.Padding(4)
    $flow
}
function New-TextArea {
    $box = New-Object Windows.Forms.TextBox
    $box.Dock = 'Fill'
    $box.Multiline = $true
    $box.ScrollBars = 'Both'
    $box.WordWrap = $false
    $box
}
function New-Grid($columns) {
    $grid = New-Object Windows.Forms.DataGridView
    $grid.Dock = 'Fill'
    $grid.ReadOnly = $true
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.RowHeadersVisible = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.MultiSelect = $false
    $grid.BackgroundColor = [Drawing.Color]::White
    $grid.BorderStyle = 'None'
    $grid.AutoSizeColumnsMode = 'DisplayedCells'
    foreach ($column in $columns) { [void]$grid.Columns.Add($column,$column) }
    $grid
}
function New-Tab($name) {
    $tab = New-Object Windows.Forms.TabPage
    $tab.Text = $name
    $tab.Padding = New-Object Windows.Forms.Padding(10)
    [void]$tabs.TabPages.Add($tab)
    $tab
}
function New-Layout($parent,$rowCount) {
    $layout = New-Object Windows.Forms.TableLayoutPanel
    $layout.Dock = 'Fill'
    $layout.ColumnCount = 1
    $layout.RowCount = $rowCount
    [void]$layout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent',100)))
    $parent.Controls.Add($layout)
    $layout
}
function Add-Row($layout,$control,$index,$sizeType,$size) {
    [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle($sizeType,$size)))
    $layout.Controls.Add($control,0,$index)
}
function Show-Error($message) {
    $script:failure = [string]$message
    if (-not $SelfTest) { [void][Windows.Forms.MessageBox]::Show([string]$message,'操作失败','OK','Error') }
}
function Format-GiB($bytes) {
    if ($null -eq $bytes) { return '未测量' }
    return ('{0:N3}' -f ($bytes/1GB))
}

$form = New-Object Windows.Forms.Form
$form.Text = 'AI 开发环境管理工具 · v2.2'
$form.Size = New-Object Drawing.Size(1250,850)
$form.MinimumSize = New-Object Drawing.Size(950,650)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object Drawing.Font('Microsoft YaHei UI',10)
$form.BackColor = [Drawing.Color]::FromArgb(242,246,251)
$root = New-Layout $form 3
$heading = New-Label 'AI 开发环境管理工具   /   Windows'
$heading.Font = New-Object Drawing.Font('Microsoft YaHei UI',18,[Drawing.FontStyle]::Bold)
$heading.ForeColor = [Drawing.Color]::FromArgb(22,51,80)
$tabs = New-Object Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$status = New-Label '就绪 · 默认只读 · 未扫描'
Add-Row $root $heading 0 'Absolute' 58
Add-Row $root $tabs 1 'Percent' 100
Add-Row $root $status 2 'Absolute' 42

$scanTab = New-Tab '磁盘扫描'
$scanLayout = New-Layout $scanTab 5
$options = New-Flow
$options.Controls.Add((New-Label '项目根目录（每行一个）'))
$browse = New-Button '添加项目…'
$options.Controls.Add($browse)
$only = New-Object Windows.Forms.CheckBox
$only.Text = '仅指定项目'
$only.AutoSize = $true
$only.Margin = New-Object Windows.Forms.Padding(8,10,8,5)
$options.Controls.Add($only)
$logical = New-Object Windows.Forms.CheckBox
$logical.Text = '快速模式（逻辑大小）'
$logical.AutoSize = $true
$logical.Margin = $only.Margin
$options.Controls.Add($logical)
$options.Controls.Add((New-Label '项目深度'))
$depth = New-Object Windows.Forms.NumericUpDown
$depth.Minimum = 0
$depth.Maximum = 20
$depth.Value = 5
$depth.Width = 55
$options.Controls.Add($depth)
$options.Controls.Add((New-Label '单目录秒数'))
$timeout = New-Object Windows.Forms.NumericUpDown
$timeout.Minimum = 1
$timeout.Maximum = 3600
$timeout.Value = 180
$timeout.Width = 75
$options.Controls.Add($timeout)
$paths = New-TextArea
$extraPanel = New-Flow
$extraPanel.Controls.Add((New-Label '自定义扫描路径（分号分隔）'))
$extra = New-Object Windows.Forms.TextBox
$extra.Width = 275
$extraPanel.Controls.Add($extra)
$scan = New-Button '开始只读扫描'
$scan.BackColor = [Drawing.Color]::FromArgb(20,103,156)
$scan.ForeColor = [Drawing.Color]::White
$stop = New-Button '停止'
$stop.Enabled = $false
$export = New-Button '导出 CSV / JSON…'
$export.Enabled = $false
$extraPanel.Controls.AddRange(@($scan,$stop,$export))
$overview = New-Label '选择项目目录，或直接扫描已知全局开发环境。'
$usage = New-Grid @('工具','类型','逻辑 GiB','分配 GiB','未测文件','状态','路径','嵌套于','建议')
foreach ($column in @($usage.Columns[2],$usage.Columns[3])) {
    $column.ValueType = [double]
    $column.DefaultCellStyle.Format = 'N3'
    $column.DefaultCellStyle.NullValue = '未测量'
}
$usage.Columns[4].ValueType = [long]
Add-Row $scanLayout $options 0 'Absolute' 45
Add-Row $scanLayout $paths 1 'Absolute' 78
Add-Row $scanLayout $extraPanel 2 'Absolute' 48
Add-Row $scanLayout $overview 3 'Absolute' 65
Add-Row $scanLayout $usage 4 'Percent' 100

$duplicateTab = New-Tab '重复环境 / PATH'
$duplicateLayout = New-Layout $duplicateTab 3
Add-Row $duplicateLayout (New-Label '根据版本和锁文件识别候选，请结合项目兼容性判断。') 0 'Absolute' 40
$duplicateGrid = New-Grid @('证据','数量','路径')
Add-Row $duplicateLayout $duplicateGrid 1 'Percent' 60
$entryGrid = New-Grid @('命令','入口路径')
Add-Row $duplicateLayout $entryGrid 2 'Percent' 40

$managementTab = New-Tab '缓存与迁移'
$managementLayout = New-Layout $managementTab 4
Add-Row $managementLayout (New-Label '清理会进入独立终端，展示原生命令并要求你亲自输入确认。') 0 'Absolute' 42
$cleanOptions = New-Flow
$cacheTool = New-Object Windows.Forms.ComboBox
$cacheTool.DropDownStyle = 'DropDownList'
$cacheTool.Width = 150
$cacheTool.Items.AddRange(@('uv','pnpm','pip','npm'))
$cacheTool.SelectedIndex = 0
$clean = New-Button '查看清理命令和确认'
$cleanOptions.Controls.AddRange(@($cacheTool,$clean))
Add-Row $managementLayout $cleanOptions 1 'Absolute' 55
$advice = New-Grid @('工具','逻辑 GiB','分配 GiB','路径','建议')
foreach ($column in @($advice.Columns[1],$advice.Columns[2])) {
    $column.ValueType = [double]
    $column.DefaultCellStyle.Format = 'N3'
    $column.DefaultCellStyle.NullValue = '未测量'
}
Add-Row $managementLayout $advice 2 'Percent' 70
$migration = New-TextArea
$migration.ReadOnly = $true
$migration.WordWrap = $true
$migration.Text = "迁移规划：先选择有空间的磁盘，再备份配置和锁文件，使用工具支持的缓存目录设置。`r`nPython venv 通过锁文件重新创建；pnpm store 尽量与项目同卷；Gradle 使用 Wrapper 和 GRADLE_USER_HOME；Docker/WSL 使用官方迁移方式；AI 会话和凭据保留原位。`r`n详细步骤见 使用说明.md。"
Add-Row $managementLayout $migration 3 'Percent' 30

$ruleTab = New-Tab 'AI 全局规则'
$ruleLayout = New-Layout $ruleTab 4
$ruleOptions = New-Flow
$ruleTargets = @(Get-DevRuleTargets)
$ruleSelect = New-Object Windows.Forms.ComboBox
$ruleSelect.DropDownStyle = 'DropDownList'
$ruleSelect.Width = 260
[void]$ruleSelect.Items.Add('全部四种 AI')
foreach ($target in $ruleTargets) { [void]$ruleSelect.Items.Add($target.Name) }
$ruleSelect.SelectedIndex = 0
$previewRule = New-Button '预览合并'
$saveRule = New-Button '确认保存'
$saveRule.Enabled = $false
$ruleOptions.Controls.AddRange(@($ruleSelect,$previewRule,$saveRule))
Add-Row $ruleLayout $ruleOptions 0 'Absolute' 54
$rulePath = New-Label '全部四种 AI · Gemini CLI 与 Antigravity 共享一份全局文件'
Add-Row $ruleLayout $rulePath 1 'Absolute' 42
$ruleText = New-TextArea
$ruleText.Text = Get-DevRuleContent -ToolRoot $PSScriptRoot
Add-Row $ruleLayout $ruleText 2 'Percent' 50
$previewText = New-TextArea
$previewText.ReadOnly = $true
$previewText.Text = '合并预览将在这里显示。已有内容会被保留，更新时创建备份。'
Add-Row $ruleLayout $previewText 3 'Percent' 50

$notesTab = New-Tab '扫描详情'
$notes = New-TextArea
$notes.ReadOnly = $true
$notes.WordWrap = $true
$notesTab.Controls.Add($notes)

$updateTab = New-Tab '仓库更新'
$updateLayout = New-Layout $updateTab 3
$updateOptions = New-Flow
$updateButton = New-Button '检查 GitHub 更新'
$openRepository = New-Button '打开仓库'
$installHooks = New-Button '安装 / 修复 Hook'
$showHookAudit = New-Button '查看 Hook 记录'
$updateOptions.Controls.AddRange(@($updateButton,$openRepository,$installHooks,$showHookAudit))
Add-Row $updateLayout $updateOptions 0 'Absolute' 55
$updateLabel = New-Label '查询远程主分支提交，不下载源码或修改本地文件。'
Add-Row $updateLayout $updateLabel 1 'Absolute' 48
$updateText = New-TextArea
$updateText.ReadOnly = $true
$updateText.WordWrap = $true
$updateText.Text = 'https://github.com/chengmao-by/AI-DevEnv-Manager'
Add-Row $updateLayout $updateText 2 'Percent' 100

function Display-Report($result) {
    $usage.Rows.Clear()
    $duplicateGrid.Rows.Clear()
    $entryGrid.Rows.Clear()
    $advice.Rows.Clear()
    foreach ($row in @($result.Usage | Sort-Object Bytes -Descending)) {
        $logicalGiB = $row.Bytes/1GB
        $allocatedGiB = if ($null -ne $row.AllocatedBytes) { $row.AllocatedBytes/1GB }
        [void]$usage.Rows.Add([object[]]@($row.Tool,$row.Kind,$logicalGiB,$allocatedGiB,$row.AllocationUnknownFiles,$row.Status,$row.Path,$row.NestedUnder,$row.Advice))
        [void]$advice.Rows.Add([object[]]@($row.Tool,$logicalGiB,$allocatedGiB,$row.Path,$row.Advice))
    }
    foreach ($group in @($result.DuplicateCandidates)) {
        [void]$duplicateGrid.Rows.Add([object[]]@($group.Evidence,$group.Count,($group.Paths -join ' | ')))
    }
    foreach ($entry in @($result.ToolEntrypoints)) { [void]$entryGrid.Rows.Add([object[]]@($entry.Name,$entry.Path)) }
    $driveText = @($result.Drives | ForEach-Object {"$($_.Drive): 剩余 $($_.FreeGiB) GiB"}) -join '    '
    $overview.Text = "已扫描 $($result.Usage.Count) 项 | 非嵌套目录分配 $(Format-GiB $result.Summary.AllocatedBytes) GiB | 不完整根 $($result.Summary.IncompleteRoots) | 未测文件 $($result.Summary.AllocationUnknownFiles)`r`n$driveText"
    $notes.Text = "扫描时间 $($result.Created)`r`n逻辑大小为文件长度；分配大小取 Windows 文件数据分配，硬链接去重。跳过的链接、权限或超时会造成不完整统计。`r`n" + ($result.Notes -join "`r`n")
    $export.Enabled = $true
}
$browse.Add_Click({
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    try { if ($dialog.ShowDialog() -eq 'OK') { $paths.AppendText($dialog.SelectedPath + "`r`n") } } finally { $dialog.Dispose() }
})
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 200
$timer.Add_Tick({
    if (-not $script:worker) { return }
    $progress = @($script:worker.Streams.Progress)
    if ($progress.Count) { $status.Text = $progress[-1].StatusDescription }
    if (-not $script:pending.IsCompleted) { return }
    $timer.Stop()
    try {
        $result = @($script:worker.EndInvoke($script:pending))
        if ($script:worker.HadErrors) { throw ($script:worker.Streams.Error | Out-String) }
        if ($result.Count -ne 1 -or -not $result[0].Summary) { throw '扫描未返回有效结果。' }
        $script:report = $result[0]
        Display-Report $script:report
        $status.Text = '扫描完成 · 可导出报告'
    } catch {
        $status.Text = '扫描已停止或失败'
        if (-not $script:cancelled) { Show-Error $_.Exception.Message }
    } finally {
        $script:worker.Dispose()
        $script:worker = $null
        $scan.Enabled = $true
        $clean.Enabled = $true
        $stop.Enabled = $false
        if (($SelfTest -or $script:closingRequested) -and -not $script:updateWorker) { $form.Close() }
    }
})
$scan.Add_Click({
    try {
        $script:cancelled = $false
        $roots = @($paths.Lines | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })
        $extras = @($extra.Text.Split(';') | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })
        if ($only.Checked -and -not ($roots.Count + $extras.Count)) { throw '请至少指定一个目录。' }
        $script:worker = [PowerShell]::Create()
        [void]$script:worker.AddCommand($engine).AddParameter('PassThru').AddParameter('ProjectRoots',$roots).AddParameter('ExtraPaths',$extras).AddParameter('ProjectDepth',[int]$depth.Value).AddParameter('SecondsPerPath',[int]$timeout.Value)
        if ($only.Checked) { [void]$script:worker.AddParameter('OnlyProjectRoots') }
        if ($logical.Checked) { [void]$script:worker.AddParameter('LogicalOnly') }
        $script:pending = $script:worker.BeginInvoke()
        $scan.Enabled = $false
        $clean.Enabled = $false
        $stop.Enabled = $true
        $status.Text = '正在扫描…'
        $timer.Start()
    } catch {
        if ($script:worker) { $script:worker.Dispose(); $script:worker = $null }
        Show-Error $_.Exception.Message
        if ($SelfTest -and -not $script:updateWorker) { $form.Close() }
    }
})
$stop.Add_Click({
    if ($script:worker) {
        $script:cancelled = $true
        $stop.Enabled = $false
        $status.Text = '正在停止…'
        [void]$script:worker.BeginStop($null,$null)
    }
})
$export.Add_Click({
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    try {
        if ($dialog.ShowDialog() -ne 'OK') { return }
        $dir = Join-Path $dialog.SelectedPath ('DevEnv-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
        [void][IO.Directory]::CreateDirectory($dir)
        $script:report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $dir 'report.json') -Encoding UTF8
        $script:report.Usage | Export-Csv -LiteralPath (Join-Path $dir 'usage.csv') -NoTypeInformation -Encoding UTF8
        $status.Text = "报告已保存 $dir"
    } catch { Show-Error $_.Exception.Message } finally { $dialog.Dispose() }
})
$clean.Add_Click({
    try {
        $hostExe = (Get-Process -Id $PID).Path
        Start-Process -FilePath $hostExe -ArgumentList "-NoProfile -NoExit -File `"$engine`" -CleanCache $($cacheTool.SelectedItem)"
    } catch { Show-Error $_.Exception.Message }
})
$invalidateRule = {
    $script:rulePreview = $null
    $saveRule.Enabled = $false
    $rulePath.Text = if ($ruleSelect.SelectedIndex -eq 0) {
        '全部四种 AI · Gemini CLI 与 Antigravity 共享一份全局文件'
    } else { $ruleTargets[$ruleSelect.SelectedIndex-1].Path }
    $previewText.Text = '请重新预览合并。'
}
$ruleSelect.Add_SelectedIndexChanged($invalidateRule)
$ruleText.Add_TextChanged($invalidateRule)
$previewRule.Add_Click({
    try {
        $selectedTargets = if ($ruleSelect.SelectedIndex -eq 0) { $ruleTargets } else { @($ruleTargets[$ruleSelect.SelectedIndex-1]) }
        $script:rulePreview = @(Get-DevRuleBatchPreview -Targets $selectedTargets -Rule $ruleText.Text)
        $previewText.Text = (@($script:rulePreview | ForEach-Object {"=== $($_.Name) · $($_.Path) ===`r`n$($_.Updated)"}) -join "`r`n`r`n")
        $saveRule.Enabled = $true
    } catch { Show-Error $_.Exception.Message }
})
$saveRule.Add_Click({
    if (-not $script:rulePreview) { return }
    if ([Windows.Forms.MessageBox]::Show("将合并规则到：`r`n$($script:rulePreview.Path -join "`r`n")`r`n是否确认？",'确认保存','YesNo','Question') -ne 'Yes') { return }
    try {
        $results = @(Save-DevRuleBatch -Previews $script:rulePreview)
        $previewText.Text = (@($results | ForEach-Object {"$($_.Name) · $($_.Path)`r`n$($_.Message)"}) -join "`r`n`r`n")
        $status.Text = "规则保存完成：$(@($results | Where-Object Success).Count)/$($results.Count) 个文件成功"
        $saveRule.Enabled = $false
    } catch { Show-Error $_.Exception.Message }
})

$updateTimer = New-Object Windows.Forms.Timer
$updateTimer.Interval = 200
$updateTimer.Add_Tick({
    if (-not $script:updateWorker -or -not $script:updatePending.IsCompleted) { return }
    $updateTimer.Stop()
    try {
        $result = @($script:updateWorker.EndInvoke($script:updatePending))
        if ($script:updateWorker.HadErrors -or $result.Count -ne 1 -or -not $result[0].Status) { throw '版本检查未返回有效结果。' }
        $script:updateReport = $result[0]
        $updateLabel.Text = $script:updateReport.Message
        $updateText.Text = $script:updateReport | Format-List Repository,Branch,CheckedAt,Status,LocalRevision,RemoteRevision,Message | Out-String
    } catch {
        $updateLabel.Text = '版本检查未完成，可重试。'
        if (-not $script:closingRequested) { Show-Error $_.Exception.Message }
    } finally {
        $script:updateWorker.Dispose()
        $script:updateWorker = $null
        $updateButton.Enabled = $true
        if (($SelfTest -or $script:closingRequested) -and -not $script:worker) { $form.Close() }
    }
})
function Start-RepositoryCheck {
    try {
        $script:updateWorker = [PowerShell]::Create()
        [void]$script:updateWorker.AddCommand((Join-Path $PSScriptRoot 'Check-RepositoryUpdate.ps1')).AddParameter('PassThru')
        $script:updatePending = $script:updateWorker.BeginInvoke()
        $updateButton.Enabled = $false
        $updateLabel.Text = '正在查询 GitHub 主分支…'
        $updateTimer.Start()
    } catch {
        if ($script:updateWorker) { $script:updateWorker.Dispose(); $script:updateWorker = $null }
        Show-Error $_.Exception.Message
    }
}
$updateButton.Add_Click({ Start-RepositoryCheck })
$openRepository.Add_Click({ Start-Process 'https://github.com/chengmao-by/AI-DevEnv-Manager' })
$installHooks.Add_Click({
    try {
        $installer = Join-Path $PSScriptRoot 'Set-RepositoryHooks.ps1'
        $preview = & $installer | Out-String
        $updateText.Text = $preview
        if ([Windows.Forms.MessageBox]::Show("安装或更新 Codex 与 Antigravity 的只读仓库检查 Hook？已有配置会备份。Codex 仍需要审核信任该 Hook。",'确认安装 Hook','YesNo','Question') -ne 'Yes') { return }
        $updateText.Text = (& $installer -Apply | Out-String) + "`r`nCodex：打开设置 → Hooks，审核信任 AI DevEnv repository check。"
        $updateLabel.Text = 'Hook 配置已保存。'
    } catch { Show-Error $_.Exception.Message }
})
$showHookAudit.Add_Click({
    try {
        $audit = Join-Path $env:LOCALAPPDATA 'AI-DevEnv-Manager\HookChecks.jsonl'
        $updateLabel.Text = '最近 Hook 检查记录（仅本机）'
        if (Test-Path -LiteralPath $audit) {
            $updateText.Text = (Get-Content -LiteralPath $audit -Tail 50 | ForEach-Object {$_ | ConvertFrom-Json} | Format-Table Client,Event,StartedAt,Status,RemoteRevision,SessionId -Wrap -AutoSize | Out-String -Width 180)
        } else { $updateText.Text = '尚无 Hook 检查记录。' }
    } catch { Show-Error $_.Exception.Message }
})
$form.Add_FormClosing({
    $script:closingRequested = $true
    if ($script:worker) {
        $_.Cancel = $true
        $stop.PerformClick()
    }
    if ($script:updateWorker) {
        $_.Cancel = $true
        [void]$script:updateWorker.BeginStop($null,$null)
    }
})
if ($SelfTest) {
    $fixture = Join-Path $env:TEMP ('DevEnv-GUI-' + [Guid]::NewGuid().ToString('N'))
    $folder = Join-Path $fixture 'node_modules'
    [void][IO.Directory]::CreateDirectory($folder)
    [IO.File]::WriteAllText((Join-Path $folder 'test.txt'),'test')
    $paths.Text = $fixture
    $only.Checked = $true
    $form.Add_Shown({ Start-RepositoryCheck; $scan.PerformClick() })
} else { $form.Add_Shown({ Start-RepositoryCheck }) }
try {
    [void]$form.ShowDialog()
    if ($SelfTest) {
        if ($script:failure -or -not $script:report -or -not $script:updateReport -or $usage.Rows.Count -ne 1 -or $advice.Rows.Count -ne 1 -or -not $export.Enabled) { throw "GUI 自检失败：$script:failure" }
        Write-Host "GUI 自检通过：异步扫描、结果表格和仓库更新检查（$($script:updateReport.Status)）。"
    }
} finally {
    $timer.Dispose()
    $updateTimer.Dispose()
    $form.Dispose()
}
