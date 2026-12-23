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
$form.Text = 'AI 开发环境管理工具 · v2.0'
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
foreach ($target in $ruleTargets) { [void]$ruleSelect.Items.Add($target.Name) }
$ruleSelect.SelectedIndex = 0
$previewRule = New-Button '预览合并'
$saveRule = New-Button '确认保存'
$saveRule.Enabled = $false
$ruleOptions.Controls.AddRange(@($ruleSelect,$previewRule,$saveRule))
Add-Row $ruleLayout $ruleOptions 0 'Absolute' 54
$rulePath = New-Label $ruleTargets[0].Path
Add-Row $ruleLayout $rulePath 1 'Absolute' 42
$ruleText = New-TextArea
$ruleText.Text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'rules\Codex-AGENTS.md'))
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
        if ($SelfTest) { $form.Close() }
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
        if ($SelfTest) { $form.Close() }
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
    $rulePath.Text = $ruleTargets[$ruleSelect.SelectedIndex].Path
    $previewText.Text = '请重新预览合并。'
}
$ruleSelect.Add_SelectedIndexChanged($invalidateRule)
$ruleText.Add_TextChanged($invalidateRule)
$previewRule.Add_Click({
    try {
        $script:rulePreview = Get-DevRulePreview $ruleTargets[$ruleSelect.SelectedIndex].Path $ruleText.Text
        $previewText.Text = $script:rulePreview.Updated
        $saveRule.Enabled = $true
    } catch { Show-Error $_.Exception.Message }
})
$saveRule.Add_Click({
    if (-not $script:rulePreview) { return }
    if ([Windows.Forms.MessageBox]::Show("将合并规则到：`r`n$($script:rulePreview.Path)`r`n是否确认？",'确认保存','YesNo','Question') -ne 'Yes') { return }
    try {
        $status.Text = Save-DevRulePreview $script:rulePreview
        $saveRule.Enabled = $false
    } catch { Show-Error $_.Exception.Message }
})
$form.Add_FormClosing({
    if ($script:worker) {
        $_.Cancel = $true
        $stop.PerformClick()
    }
})
if ($SelfTest) {
    $fixture = Join-Path $env:TEMP ('DevEnv-GUI-' + [Guid]::NewGuid().ToString('N'))
    $folder = Join-Path $fixture 'node_modules'
    [void][IO.Directory]::CreateDirectory($folder)
    [IO.File]::WriteAllText((Join-Path $folder 'test.txt'),'test')
    $paths.Text = $fixture
    $only.Checked = $true
    $form.Add_Shown({ $scan.PerformClick() })
}
try {
    [void]$form.ShowDialog()
    if ($SelfTest) {
        if ($script:failure -or -not $script:report -or $usage.Rows.Count -ne 1 -or $advice.Rows.Count -ne 1 -or -not $export.Enabled) { throw "GUI 自检失败：$script:failure" }
        Write-Host 'GUI 自检通过：真实窗口、异步扫描、结果表格、缓存建议和报告状态。'
    }
} finally {
    $timer.Dispose()
    $form.Dispose()
}
