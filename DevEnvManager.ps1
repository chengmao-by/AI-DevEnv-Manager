#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Scan')]
param(
    [Parameter(ParameterSetName='Scan')][string[]]$ProjectRoots = @(),
    [Parameter(ParameterSetName='Scan')][ValidateRange(0,20)][int]$ProjectDepth = 5,
    [Parameter(ParameterSetName='Scan')][string[]]$ExtraPaths = @(),
    [Parameter(ParameterSetName='Scan')][switch]$OnlyProjectRoots,
    [Parameter(ParameterSetName='Scan')][string]$OutputDirectory,
    [Parameter(ParameterSetName='Scan')][switch]$PassThru,
    [Parameter(ParameterSetName='Scan')][switch]$LogicalOnly,
    [Parameter(ParameterSetName='Scan')][ValidateRange(1,3600)][int]$SecondsPerPath = 180,
    [Parameter(ParameterSetName='Clean',Mandatory=$true)][ValidateSet('uv','pnpm','pip','npm')][string]$CleanCache
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw '本工具仅支持 Windows。' }
# Only this separate parameter set can invoke a native cleanup command.
if ($PSCmdlet.ParameterSetName -eq 'Clean') {
    $plan = switch ($CleanCache) {
        'uv'   { @{Names=@('uv.exe'); Args=@('cache','prune'); Info='清除未使用缓存和集中式项目环境，之后可能重新创建或下载。'} }
        'pnpm' { @{Names=@('pnpm.exe','pnpm.cmd'); Args=@('store','prune'); Info='清除未引用包；切换分支后可能需要重新下载。'} }
        'pip'  { @{Names=@('py.exe','python.exe'); Args=@('-m','pip','cache','purge'); Info='清空当前解释器的 pip HTTP 和 wheel 缓存。'} }
        'npm'  { @{Names=@('npm.cmd','npm.exe'); Args=@('cache','clean','--force'); Info='清空当前 npm 缓存，之后可能需要重新下载。'} }
    }
    $exe = $null
    foreach ($n in $plan.Names) {
        $exe = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($exe) { break }
    }
    if (-not $exe) { throw '未找到工具，请不要自动安装；先检查 PATH。' }
    if ($exe.Source -like '*\Microsoft\WindowsApps\*') { throw '拒绝执行 Windows Store 应用别名。' }
    $argList = [string[]]$plan.Args
    Write-Host "实际执行：$($exe.Source) $($argList -join ' ')" -ForegroundColor Yellow
    Write-Host "影响：$($plan.Info)"
    Write-Host '清理范围由该工具当前配置决定，可能影响所有项目。请先关闭正在安装/构建的程序并确认缓存路径、工具来源及备份。'
    Write-Host '本工具不会直接删除目录或自动迁移；如不确认请直接回车。'
    $expected = "CLEAN $CleanCache"
    $reply = Read-Host "输入 $expected 确认（区分大小写）"
    if ($reply -cne $expected) { Write-Host '已取消，未调用清理命令。'; return }
    & $exe.Source @argList
    if ($LASTEXITCODE -ne 0) { throw "清理程序退出码：$LASTEXITCODE；请检查工具输出，不自动重试。" }
    Write-Host '清理命令已完成；请重新扫描核对占用。'
    return
}

$script:targets = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
$script:notes = [System.Collections.Generic.List[string]]::new()
$script:toolsFound = [System.Collections.Generic.List[object]]::new()
$script:allocationAvailable = $false
if (-not $LogicalOnly) {
    try {
        if (-not ('DevEnvStorageMetrics' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'StorageMetrics.cs')
        }
        $script:allocationAvailable = $true
    } catch { $script:notes.Add('实际分配空间读取不可用，仅统计逻辑大小。') }
}
function Normalize-Path([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        $p = [Environment]::ExpandEnvironmentVariables($Path.Trim('"'))
        if ($p -match '^\\\\\?\\[A-Za-z]:\\') { $p=$p.Substring(4) }
        if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path (Get-Location).Path $p }
        $f = [IO.Path]::GetFullPath($p)
        $root = [IO.Path]::GetPathRoot($f)
        if ($f.Length -gt $root.Length) { $f = $f.TrimEnd([char[]]'\/') }
        return $f
    } catch { $script:notes.Add("无效路径：$Path"); return $null }
}
function Add-Target([string]$Tool,[string]$Kind,[string]$Path,[string]$Advice,[string]$Fingerprint='') {
    $p = Normalize-Path $Path
    if (-not $p) { return }
    try { $item = Get-Item -LiteralPath $p -Force -ErrorAction Stop } catch {
        if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { $script:notes.Add("无法读取候选：$p ($($_.CategoryInfo.Category))") }; return
    }
    if ($script:targets.ContainsKey($p)) {
        $old = $script:targets[$p]
        if ($old.Tool -notlike "*$Tool*") { $old.Tool += "; $Tool" }
        if ($old.Kind -ne $Kind -and $old.Kind -notlike "*$Kind*") { $old.Kind += "; $Kind"; $old.Advice += "; $Advice" }
        if (-not $old.Fingerprint -and $Fingerprint) { $old.Fingerprint=$Fingerprint }
        return
    }
    $script:targets.Add($p,[pscustomobject]@{Tool=$Tool;Kind=$Kind;Path=$p;Advice=$Advice;Fingerprint=$Fingerprint})
}
function Join-Safe([string]$Base,[string]$Child) { if ($Base) { Join-Path $Base $Child } }
function Add-Paths([string]$Tool,[string]$Kind,[string]$Base,[string[]]$Children,[string]$Advice) {
    if (-not $Base) { return }
    foreach ($c in $Children) { Add-Target $Tool $Kind (Join-Path $Base $c) $Advice }
}
function Is-Reparse($Item) { return (($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) }
function Has-ReparseAncestor([string]$Path) {
    $p=$Path
    while ($p) {
        try { $x=Get-Item -LiteralPath $p -Force -ErrorAction Stop; if (Is-Reparse $x) { return $true } } catch { return $true }
        $parent=[IO.Path]::GetDirectoryName($p)
        if (-not $parent -or $parent -eq $p) { break }; $p=$parent
    }; return $false
}
function Get-Usage([string]$Path,[int]$Limit,$CombinedMetrics) {
    [long]$bytes=0; [long]$count=0; [int]$skipped=0; [int]$errors=0; $timed=$false
    $metrics=if ($script:allocationAvailable) { New-Object DevEnvStorageMetrics }
    $clock=[Diagnostics.Stopwatch]::StartNew(); $stack=[System.Collections.Generic.Stack[string]]::new()
    if (Has-ReparseAncestor $Path) { return [pscustomobject]@{Bytes=0;Files=0;Skipped=1;Errors=0;Status='Skipped: link or inaccessible ancestor';AllocatedBytes=$null;AllocationUnknownFiles=0;DuplicateLinks=0} }
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        if ($clock.Elapsed.TotalSeconds -ge $Limit) { $timed=$true; break }
        $p=$stack.Pop()
        try {
            $item=Get-Item -LiteralPath $p -Force -ErrorAction Stop
            if (Is-Reparse $item) { $skipped++; continue }
            if (-not $item.PSIsContainer) {
                $bytes += [long]$item.Length; $count++
                if ($metrics) { $metrics.Add($item.FullName,$CombinedMetrics) }
                continue
            }
            # Enumerate lazily; avoid building a huge list of every file.
            foreach ($child in $item.EnumerateFileSystemInfos()) {
                if ($clock.Elapsed.TotalSeconds -ge $Limit) { $timed=$true; break }
                try {
                    if (Is-Reparse $child) { $skipped++; continue }
                    if (($child.Attributes -band [IO.FileAttributes]::Directory) -ne 0) { $stack.Push($child.FullName) }
                    else {
                        $bytes += [long]$child.Length; $count++
                        if ($metrics) { $metrics.Add($child.FullName,$CombinedMetrics) }
                    }
                } catch { $errors++ }
            }
        } catch { $errors++ }
        if ($timed) { break }
    }
    $status=if ($timed) {'Partial: time limit'} elseif ($errors -or $skipped) {'Partial: errors or links'} else {'OK'}
    [pscustomobject]@{Bytes=$bytes;Files=$count;Skipped=$skipped;Errors=$errors;Status=$status
        AllocatedBytes=if ($metrics) {$metrics.AllocatedBytes} else {$null}
        AllocationUnknownFiles=if ($metrics) {$metrics.UnknownFiles} else {$count}
        DuplicateLinks=if ($metrics) {$metrics.DuplicateLinks} else {0}}
}
function Get-LockFingerprint([string]$Dir,[string[]]$Names,[string]$Prefix) {
    foreach ($n in $Names) {
        $p=Join-Path $Dir $n
        try {
            $f=Get-Item -LiteralPath $p -Force -ErrorAction Stop
            if (-not $f.PSIsContainer -and -not (Is-Reparse $f) -and $f.Length -le 25MB) {
                return "$Prefix/$n/$((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash)"
            }
        } catch { }
    }; return ''
}
$h=$env:USERPROFILE; $l=$env:LOCALAPPDATA; $a=$env:APPDATA; $pf=$env:ProgramFiles; $pd=$env:ProgramData
$protect='用户数据/配置可能混合，禁止批量清理；应用内管理。'
$rebuild='项目独立环境；保留锁文件；可评估重建，不能仅凭重复提示删除。'
$cache='可重新下载的候选缓存；先核实配置和运行状态，再使用原生命令。'
if (-not $OnlyProjectRoots) {
$codexHome=if ($env:CODEX_HOME) {$env:CODEX_HOME} else {Join-Safe $h '.codex'}
$claudeHome=if ($env:CLAUDE_CONFIG_DIR) {$env:CLAUDE_CONFIG_DIR} else {Join-Safe $h '.claude'}
Add-Target 'Codex' 'AI data' $codexHome $protect
Add-Paths 'Codex' 'Session/log data' $codexHome @('sessions','archived_sessions','log','logs') $protect
Add-Paths 'Codex' 'AI data' $l @('OpenAI','Codex','Packages\OpenAI.Codex') $protect
Add-Paths 'Codex' 'AI data' $a @('Codex','OpenAI') $protect
Add-Paths 'Codex' 'Install' $l @('Programs\Codex') '通过应用安装器管理。'
Add-Target 'Claude Code' 'AI data' $claudeHome $protect
Add-Paths 'Claude Code' 'Session/plugin data' $claudeHome @('projects','plugins','debug','cache') $protect
Add-Paths 'Claude Code' 'Install/cache' $l @('Claude','claude-code','Programs\Claude','Programs\claude-code') $protect
Add-Paths 'Claude Code' 'AI data' $a @('Claude','Claude Code') $protect
Add-Paths 'Gemini CLI / Antigravity' 'Shared AI data' $h @('.gemini','.agents') $protect
Add-Paths 'Antigravity' 'Agent data' $h @('.gemini\antigravity','.gemini\antigravity\brain','.gemini\antigravity\scratch','.antigravity\extensions') $protect
Add-Paths 'Antigravity' 'Global configuration' $h @('.gemini\config','.gemini\config\rules') $protect
Add-Paths 'Antigravity' 'Editor cache/data' $a @('Antigravity\User\globalStorage','Antigravity\logs','Antigravity\Service Worker','Antigravity\Code Cache','Antigravity\CachedExtensionVSIXs') $protect
Add-Paths 'Antigravity' 'Editor cache/data' $a @('Antigravity\Cache','Antigravity\CachedData','Antigravity\GPUCache','Antigravity\User\workspaceStorage') $protect
Add-Paths 'Antigravity' 'AI data' $h @('.antigravity','.antigravity-server') $protect
Add-Paths 'Antigravity' 'AI data' $a @('Antigravity','Google\Antigravity') $protect
Add-Paths 'Antigravity' 'AI data' $l @('Antigravity','Google\Antigravity','Programs\Antigravity') $protect
Add-Paths 'Antigravity' 'Install' $pf @('Antigravity','Google\Antigravity') '通过安装器管理。'
Add-Paths 'Antigravity' 'Install/cache' $l @('Programs\Google\Antigravity','antigravity-updater','Antigravity\cache') $protect
# Custom installation locations registered by Windows installers.
foreach ($key in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
    foreach ($entry in @(Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue)) {
        $app=Get-ItemProperty -LiteralPath $entry.PSPath -ErrorAction SilentlyContinue
        if ($app.DisplayName -match 'Antigravity' -and $app.InstallLocation) {
            Add-Target 'Antigravity' 'Registered install' $app.InstallLocation '通过 Windows 应用管理或安装器管理。'
        }
    }
}
Add-Paths 'AI tools' 'Shared cache' $l @('ms-playwright','Temp\playwright') '浏览器二进制；不要手工删除正在使用的版本。'
Add-Paths 'Python' 'Installation' $l @('Programs\Python','Python') '保留项目使用的解释器。'
Add-Paths 'Python' 'Installation' $a @('Python') '可能含用户安装的包。'
Add-Paths 'Python/Conda' 'Installation/envs' $h @('miniconda3','anaconda3','miniforge3','.conda\envs','.virtualenvs') $rebuild
Add-Paths 'Python/Conda' 'Installation/envs' $pd @('miniconda3','anaconda3') $rebuild
Add-Target 'pip' 'Cache' $env:PIP_CACHE_DIR $cache
Add-Paths 'pip' 'Cache' $l @('pip\Cache') $cache
Add-Target 'uv' 'Cache' $env:UV_CACHE_DIR '可设置 UV_CACHE_DIR；prune 可能清除集中式环境。'
Add-Paths 'uv' 'Cache' $l @('uv\cache') '可设置 UV_CACHE_DIR；prune 可能清除集中式环境。'
Add-Target 'uv' 'Python install' $env:UV_PYTHON_INSTALL_DIR '可配置 UV_PYTHON_INSTALL_DIR 后重新安装所需版本。'
Add-Target 'uv' 'Tools' $env:UV_TOOL_DIR '可配置 UV_TOOL_DIR；不要移动现有工具环境。'
Add-Paths 'uv' 'Managed data' $a @('uv') $rebuild
Add-Paths 'uv' 'Managed data' $l @('uv\python','uv\tools') $rebuild
Add-Paths 'Node.js' 'Installation' $pf @('nodejs') '通过版本管理器管理。'
Add-Target 'Node.js/nvm' 'Installation' $env:NVM_HOME '用 nvm 管理各版本。'
Add-Paths 'Node.js' 'Installation' $l @('nvm','Volta','fnm','nodejs') '用版本管理器管理。'
Add-Paths 'npm' 'Global packages' $a @('npm') '含全局 CLI，禁止批量删除。'
Add-Target 'npm' 'Cache' $env:NPM_CONFIG_CACHE $cache
Add-Paths 'npm' 'Cache' $l @('npm-cache') $cache
Add-Paths 'npm' 'Cache' $a @('npm-cache') $cache
Add-Target 'pnpm' 'Store' $env:PNPM_STORE_DIR '确认 pnpm store path；同盘 store 可复用硬链接。'
Add-Target 'pnpm' 'Store' $env:NPM_CONFIG_STORE_DIR '确认 pnpm store path；同盘 store 可复用硬链接。'
Add-Target 'pnpm' 'Install/cache' $env:PNPM_HOME '含 CLI 或缓存；不要整目录删除。'
Add-Paths 'pnpm' 'Store' $l @('pnpm\store') '确认 pnpm store path；同盘 store 可复用硬链接。'
Add-Paths 'pnpm' 'Store' $h @('.pnpm-store') '确认 pnpm store path；同盘 store 可复用硬链接。'
foreach ($drive in @(Get-PSDrive -PSProvider FileSystem | Where-Object {$_.Name -match '^[A-Za-z]$' -and $_.Root -match '^[A-Za-z]:\\$'})) {
    Add-Paths 'pnpm' 'Store' $drive.Root @('.pnpm-store') '确认 pnpm store path；同盘 store 可复用硬链接。'
}
Add-Target 'Java' 'JDK' $env:JAVA_HOME '通过 JDK 安装器或版本管理器配置。'
foreach ($base in @($pf,${env:ProgramFiles(x86)},$l)) {
    Add-Paths 'Java' 'JDK root' $base @('Java','Eclipse Adoptium','Microsoft\jdk','Amazon Corretto','BellSoft','Zulu','OpenJDK') '检查版本与项目要求；不要随意卸载。'
}
Add-Paths 'Java' 'JDK root' $h @('.jdks','.gradle\jdks') '保留正在使用的 JDK。'
$gradle=if ($env:GRADLE_USER_HOME) {$env:GRADLE_USER_HOME} else {Join-Safe $h '.gradle'}
Add-Target 'Gradle' 'User home' $gradle '建议将 GRADLE_USER_HOME 配置到非系统盘；停止 Gradle 后制定迁移计划。'
Add-Paths 'Gradle' 'Cache' $gradle @('caches','wrapper\dists') '由 Gradle 自身回收；勿删除使用中的分发和缓存。'
Add-Target 'Gradle' 'Installation' $env:GRADLE_HOME '保留 Wrapper 所需版本。'
Add-Paths 'Docker' 'User data' $h @('.docker') $protect
Add-Paths 'Docker' 'VHD/data' $l @('Docker\wsl','Docker','Docker Desktop') 'Docker Desktop Settings 中调整磁盘镜像位置；不要直接移动 VHDX。'
Add-Paths 'Docker' 'Data' $pd @('Docker','DockerDesktop','DockerDesktop\vm-data') '可能含镜像、卷、容器状态；应用内管理。'
Add-Paths 'Docker' 'Installation' $pf @('Docker') '使用官方安装方式。'
# WSL registration can locate imported distributions outside AppData without launching WSL.
try {
    foreach ($k in @(Get-ChildItem -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction Stop)) {
        $v=Get-ItemProperty -LiteralPath $k.PSPath
        if ($v.BasePath) { Add-Target "WSL/$($v.DistributionName)" 'Distribution data' $v.BasePath '含 Linux 文件系统/VHDX，先备份，通过受支持的 WSL 管理方式迁移。' }
    }
} catch { if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { $script:notes.Add('WSL 注册表读取不完整。') } }
Add-Paths 'WSL' 'Data' $l @('wsl') '可能含 Linux 文件系统；不能直接删除。'
if ($l) {
    $pkg=Join-Path $l 'Packages'
    if (Test-Path -LiteralPath $pkg) {
        foreach ($d in @(Get-ChildItem -LiteralPath $pkg -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($d.Name -match 'Ubuntu|Debian|Kali|SUSE|Fedora|ArchLinux|Pengwin|WindowsSubsystemForLinux') {
                Add-Target 'WSL' 'Distribution data' (Join-Path $d.FullName 'LocalState') '用 WSL 官方管理方式，禁止直接删除。'
            }
            if ($d.Name -match 'OpenAI.*Codex') { Add-Target 'Codex' 'Package data' $d.FullName $protect }
            elseif ($d.Name -match 'Anthropic.*Claude') { Add-Target 'Claude Code' 'Package data' $d.FullName $protect }
            elseif ($d.Name -match 'Google.*Antigravity') { Add-Target 'Antigravity' 'Package data' $d.FullName $protect }
        }
    }
}
# Discover PATH without running any external program.
foreach ($name in @('codex','claude','gemini','agy','antigravity','python','py','uv','node','npm','pnpm','java','javac','gradle','docker','wsl')) {
    $commands=@(Get-Command $name -All -CommandType Application,ExternalScript -ErrorAction SilentlyContinue)
    foreach ($c in $commands) {
        $script:toolsFound.Add([pscustomobject]@{Name=$name;Path=$c.Source})
        if ($name -in @('agy','antigravity')) {
            $bin=[IO.Path]::GetDirectoryName($c.Source)
            Add-Target 'Antigravity' 'CLI entrypoint' $c.Source '通过已安装的 Antigravity 管理 CLI。'
            if ($bin -match 'Antigravity' -and [IO.Path]::GetFileName($bin) -eq 'bin') {
                Add-Target 'Antigravity' 'Install' ([IO.Path]::GetDirectoryName($bin)) '通过安装器管理。'
            }
        }
        if ($name -in @('python','node','java','javac')) {
            $bin=[IO.Path]::GetDirectoryName($c.Source)
            if ($bin -notmatch '\\(WindowsApps|Windows|System32|SysWOW64|shims|bin)$' -and $bin -notmatch '\\Microsoft\\WindowsApps\\') {
                if ($name -in @('java','javac')) { continue }
                if ($name -eq 'python' -and (Test-Path -LiteralPath (Join-Path $bin 'Lib'))) { Add-Target 'Python' 'Installation' $bin 'PATH 指向的解释器。' }
                if ($name -eq 'node' -and (Test-Path -LiteralPath (Join-Path $bin 'node_modules'))) { Add-Target 'Node.js' 'Installation' $bin 'PATH 指向的安装目录。' }
            } elseif ($name -in @('java','javac')) {
                $jdk=[IO.Path]::GetDirectoryName($bin)
                if ($jdk -and (Test-Path -LiteralPath (Join-Path $jdk 'release'))) { Add-Target 'Java' 'JDK' $jdk 'PATH 指向的 JDK。' }
            }
        }
    }
}
# Discover additional toolchain versions using install metadata, not executable invocation.
foreach ($target in @($script:targets.Values)) {
    if ($target.Kind -match 'JDK|Installation|Python install|Installation/envs') {
        if (Has-ReparseAncestor $target.Path) { continue }
        $dirs=@(Get-Item -LiteralPath $target.Path -Force -ErrorAction SilentlyContinue)+@(Get-ChildItem -LiteralPath $target.Path -Directory -Force -ErrorAction SilentlyContinue)
        foreach ($d in $dirs) {
            if (-not $d -or -not $d.PSIsContainer -or (Is-Reparse $d)) { continue }
            $release=Join-Path $d.FullName 'release'
            if ((Test-Path -LiteralPath (Join-Path $d.FullName 'bin\java.exe')) -and (Test-Path -LiteralPath $release)) {
                $fp=Get-LockFingerprint $d.FullName @('release') 'JDK metadata'
                Add-Target 'Java' 'JDK version' $d.FullName '相同 release 文件仅表示版本元数据一致。' $fp
            } elseif (Test-Path -LiteralPath (Join-Path $d.FullName 'node.exe')) {
                try { $f=Get-Item -LiteralPath (Join-Path $d.FullName 'node.exe') -Force; if (-not (Is-Reparse $f)) { $ver=$f.VersionInfo.FileVersion; if ($ver) { Add-Target 'Node.js' 'Runtime version' $d.FullName $rebuild "Node executable version/$ver" } } } catch {}
            } elseif (Test-Path -LiteralPath (Join-Path $d.FullName 'python.exe')) {
                try { $f=Get-Item -LiteralPath (Join-Path $d.FullName 'python.exe') -Force; if (-not (Is-Reparse $f)) { $ver=$f.VersionInfo.FileVersion; if ($ver) { Add-Target 'Python' 'Interpreter version' $d.FullName $rebuild "Python executable version/$ver" } } } catch {}
            }
        }
    }
}
} # end known-location discovery
# Project search is bounded by user-selected roots/depth; no whole-drive scan by default.
if ($ProjectRoots.Count -eq 0 -and -not $OnlyProjectRoots) {
    $ProjectRoots=@((Join-Safe $h 'source\repos'),(Join-Safe $h 'Projects'),(Join-Safe $h 'Dev'),(Join-Safe $h 'Documents\GitHub'),'D:\Dev','D:\Projects')
    $ProjectRoots=@($ProjectRoots | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container -ErrorAction SilentlyContinue) })
}
$visited=[System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$queue=[System.Collections.Generic.Queue[object]]::new()
foreach ($r in $ProjectRoots) {
    $p=Normalize-Path $r
    if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container -ErrorAction SilentlyContinue)) { $script:notes.Add("项目根不存在：$r"); continue }
    if (Has-ReparseAncestor $p) { $script:notes.Add("跳过链接/不可达项目根：$p"); continue }
    $queue.Enqueue([pscustomobject]@{Path=$p;Depth=0})
}
$projectCount=0
while ($queue.Count -gt 0) {
    if ($projectCount -ge 20000) { $script:notes.Add('项目发现达到 20000 目录上限；请缩小 ProjectRoots。'); break }
    $entry=$queue.Dequeue(); if (-not $visited.Add($entry.Path)) { continue }; $projectCount++
    $dir=$entry.Path
    # Detect environments with arbitrary names by pyvenv.cfg.
    if (Test-Path -LiteralPath (Join-Path $dir 'pyvenv.cfg') -PathType Leaf -ErrorAction SilentlyContinue) {
        $parent=[IO.Path]::GetDirectoryName($dir)
        $lock=Get-LockFingerprint $parent @('uv.lock','poetry.lock','Pipfile.lock','requirements.txt') 'Python dependencies'
        $cfg=Get-LockFingerprint $dir @('pyvenv.cfg') 'venv metadata'
        $fp=if ($lock -and $cfg) { "$lock/$cfg" } else { '' }
        Add-Target 'Python' 'Virtual environment' $dir $rebuild $fp
        continue
    }
    try { $children=@(Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction Stop) } catch { $script:notes.Add("无法枚举项目目录：$dir"); continue }
    foreach ($child in $children) {
        if (Is-Reparse $child) { continue }
        $n=$child.Name
        if ($n -eq 'node_modules') {
            $fp=Get-LockFingerprint $dir @('pnpm-lock.yaml','package-lock.json','yarn.lock','npm-shrinkwrap.json','bun.lock','bun.lockb') 'Node dependencies'
            Add-Target 'Node.js' 'Project dependencies' $child.FullName $rebuild $fp; continue
        }
        if ($n -in @('.venv','venv','env','virtualenv') -and (Test-Path -LiteralPath (Join-Path $child.FullName 'pyvenv.cfg'))) {
            $lock=Get-LockFingerprint $dir @('uv.lock','poetry.lock','Pipfile.lock','requirements.txt') 'Python dependencies'
            $cfg=Get-LockFingerprint $child.FullName @('pyvenv.cfg') 'venv metadata'
            $fp=if ($lock -and $cfg) { "$lock/$cfg" } else { '' }
            Add-Target 'Python' 'Virtual environment' $child.FullName $rebuild $fp; continue
        }
        if ($n -in @('.gradle','.m2')) { Add-Target 'Java/Gradle' 'Project cache' $child.FullName $rebuild; continue }
        if ($n -in @('.git','.svn','.hg','.idea','.vscode','__pycache__','.pytest_cache','.mypy_cache','.ruff_cache','build','dist','target','out','.next','.nuxt','AppData','Windows','Program Files','Program Files (x86)','ProgramData','System Volume Information','$RECYCLE.BIN')) { continue }
        if ($entry.Depth -lt $ProjectDepth) { $queue.Enqueue([pscustomobject]@{Path=$child.FullName;Depth=$entry.Depth+1}) }
    }
}
foreach ($p in $ExtraPaths) { Add-Target 'Custom' 'User-selected path' $p '仅扫描；需自行判断数据性质。' }

$ordered=@($script:targets.Values | Sort-Object @{Expression={$_.Path.Length}},Path)
$rows=[System.Collections.Generic.List[object]]::new(); $i=0
$combined=if ($script:allocationAvailable) { New-Object DevEnvStorageMetrics }
foreach ($t in $ordered) {
    $i++; Write-Progress -Activity '扫描开发环境（只读）' -Status "$i/$($ordered.Count) $($t.Path)" -PercentComplete (100*$i/[Math]::Max(1,$ordered.Count))
    $covered=''
    foreach ($parent in $rows) {
        if ($t.Path.StartsWith($parent.Path.TrimEnd([char[]]'\')+'\',[StringComparison]::OrdinalIgnoreCase)) { $covered=$parent.Path; break }
    }
    $aggregate=if (-not $covered) {$combined}
    $usage=Get-Usage $t.Path $SecondsPerPath $aggregate
    $rows.Add([pscustomobject]@{Tool=$t.Tool;Kind=$t.Kind;GiB=[Math]::Round($usage.Bytes/1GB,3);Bytes=$usage.Bytes;AllocatedGiB=if ($null -ne $usage.AllocatedBytes) {[Math]::Round($usage.AllocatedBytes/1GB,3)} else {$null};AllocatedBytes=$usage.AllocatedBytes;AllocationUnknownFiles=$usage.AllocationUnknownFiles;DuplicateLinks=$usage.DuplicateLinks;Files=$usage.Files;SkippedLinks=$usage.Skipped;Errors=$usage.Errors;Status=$usage.Status;NestedUnder=$covered;Path=$t.Path;Fingerprint=$t.Fingerprint;Advice=$t.Advice})
}
Write-Progress -Activity '扫描开发环境（只读）' -Completed
$duplicates=@($rows | Where-Object {$_.Fingerprint} | Group-Object Fingerprint | Where-Object {$_.Count -gt 1} | ForEach-Object {
    [pscustomobject]@{Evidence=$_.Name;Count=$_.Count;Paths=@($_.Group.Path);Note='疑似重复，仅版本/锁文件/配置元数据一致；不是文件内容完全相同，也不是可删除依据。'}
})
$multiPath=@($script:toolsFound | Group-Object Name | Where-Object {$_.Count -gt 1} | ForEach-Object {[pscustomobject]@{Name=$_.Name;Paths=@($_.Group.Path)}})
$drives=@(Get-PSDrive -PSProvider FileSystem | Where-Object {$_.Name -match '^[A-Za-z]$' -and $null -ne $_.Free -and $null -ne $_.Used} | ForEach-Object {[pscustomobject]@{Drive=$_.Name;FreeGiB=[Math]::Round($_.Free/1GB,2);UsedGiB=[Math]::Round($_.Used/1GB,2)}})
$topRows=@($rows | Where-Object { -not $_.NestedUnder })
$report=[pscustomobject]@{Version='2.2';Created=(Get-Date).ToString('o');Unit='Logical file length and allocated data bytes';ProjectRoots=@($ProjectRoots);ProjectDepth=$ProjectDepth;SecondsPerPath=$SecondsPerPath;Drives=$drives;Usage=@($rows.ToArray());DuplicateCandidates=$duplicates;ToolEntrypoints=@($script:toolsFound.ToArray());MultipleEntrypoints=$multiPath;Notes=@($script:notes.ToArray());Summary=[pscustomobject]@{AllocatedBytes=if ($combined) {$combined.AllocatedBytes} else {$null};AllocationUnknownFiles=if ($combined) {$combined.UnknownFiles} else {$null};DuplicateLinks=if ($combined) {$combined.DuplicateLinks} else {$null};IncompleteRoots=@($topRows | Where-Object Status -ne 'OK').Count}}
if (-not $PassThru) {
Write-Host "`n磁盘剩余空间（GiB）" -ForegroundColor Cyan; $drives | Format-Table -AutoSize | Out-Host
Write-Host '开发环境占用（逻辑文件大小；嵌套项不应相加；硬链接/稀疏磁盘/压缩可能高估）' -ForegroundColor Cyan
$rows | Sort-Object Bytes -Descending | Format-Table GiB,AllocatedGiB,Tool,Kind,Status,Path -AutoSize -Wrap | Out-Host
if ($combined) {
    Write-Host ("非嵌套根实际分配空间：{0:N3} GiB；已去重硬链接：{1}；未测文件：{2}；不完整根：{3}" -f ($combined.AllocatedBytes/1GB),$combined.DuplicateLinks,$combined.UnknownFiles,$report.Summary.IncompleteRoots)
}
Write-Host '疑似重复环境（无自动删除）' -ForegroundColor Cyan
foreach ($g in $duplicates) { Write-Host "$($g.Count) 个：$($g.Evidence)"; $g.Paths | ForEach-Object { Write-Host "  $_" } }
Write-Host 'PATH 多入口（可能是同一工具的 shim 或多个版本）' -ForegroundColor Cyan
foreach ($g in $multiPath) { Write-Host "$($g.Name): $($g.Paths -join '; ')" }
Write-Host '缓存与迁移建议' -ForegroundColor Cyan
$rows | Where-Object {$_.Bytes -ge 100MB} | Sort-Object Bytes -Descending | Format-Table GiB,Path,Advice -Wrap -AutoSize | Out-Host
if ($script:notes.Count) { Write-Host '扫描提示：' -ForegroundColor Yellow; $script:notes | ForEach-Object {Write-Host "- $_"} }
Write-Host '仅扫描已知位置和指定项目；未列出的自定义位置不代表不存在。默认没有写入、删除、启动 Docker/WSL 或运行第三方 CLI。'
}
if ($OutputDirectory) {
    $dest=Normalize-Path $OutputDirectory
    if (-not $dest) { throw '报告目录无效。' }
    $reportDir=Join-Path $dest ('DevEnv-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
    New-Item -ItemType Directory -Path $reportDir -ErrorAction Stop | Out-Null
    $rows | Sort-Object Bytes -Descending | Export-Csv -LiteralPath (Join-Path $reportDir 'usage.csv') -NoTypeInformation -Encoding UTF8
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $reportDir 'report.json') -Encoding UTF8
    Write-Host "报告已保存：$reportDir（可能包含本机用户名和项目路径，请注意隐私）"
}
if ($PassThru) { $report }
