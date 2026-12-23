#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateRange(1,60)][int]$TimeoutSeconds = 12,
    [switch]$PassThru
)
$ErrorActionPreference = 'Stop'
$repositoryUrl = 'https://github.com/chengmao-by/AI-DevEnv-Manager'
$reference = 'refs/heads/main'

function Invoke-ReadOnlyGit([string]$Arguments,[string]$Directory) {
    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $gitPath
    $startInfo.Arguments = $Arguments
    $startInfo.WorkingDirectory = $Directory
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $startInfo.EnvironmentVariables['GCM_INTERACTIVE'] = 'Never'
    $startInfo.EnvironmentVariables['GIT_OPTIONAL_LOCKS'] = '0'
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            # Only stop the subprocess started by this checker.
            try { $process.Kill() } catch {}
            return [pscustomobject]@{Success=$false;TimedOut=$true;Output=''}
        }
        [pscustomobject]@{Success=($process.ExitCode -eq 0);TimedOut=$false;Output=$stdout.GetAwaiter().GetResult()}
    } finally { $process.Dispose() }
}

$result = [pscustomobject]@{
    Repository=$repositoryUrl
    Branch='main'
    CheckedAt=(Get-Date).ToString('o')
    LocalRevision=$null
    RemoteRevision=$null
    Status='Unavailable'
    Message=''
}
$git = Get-Command git.exe,git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$gitPath = if ($git) { $git.Source } else {
    $standardGit = Join-Path $env:ProgramFiles 'Git\cmd\git.exe'
    if ([IO.File]::Exists($standardGit)) { $standardGit }
}
if (-not $gitPath) {
    $result.Message='未找到 Git。可使用已授权的浏览器或 GitHub 连接器查看主分支最新提交。'
} else {
    try {
        if (Test-Path -LiteralPath (Join-Path $PSScriptRoot '.git')) {
            $local = Invoke-ReadOnlyGit 'rev-parse --verify HEAD' $PSScriptRoot
            if ($local.Success -and $local.Output.Trim() -match '^[a-fA-F0-9]{40,64}$') {
                $result.LocalRevision = $local.Output.Trim().ToLowerInvariant()
            }
        }
        # Use the known HTTPS repository directly; never use an arbitrary configured remote.
        # Run outside the repository so the local checkout cannot rewrite the requested URL.
        $remote = Invoke-ReadOnlyGit "-c credential.helper= -c protocol.allow=never -c protocol.https.allow=always ls-remote --exit-code `"$repositoryUrl.git`" $reference" ([IO.Path]::GetTempPath())
        if ($remote.Success -and $remote.Output.Trim() -match '^([a-fA-F0-9]{40,64})\s+refs/heads/main$') {
            $result.RemoteRevision = $Matches[1].ToLowerInvariant()
            if (-not $result.LocalRevision) {
                $result.Status='LocalVersionUnknown'
                $result.Message='已查询远程主分支。本地没有可识别的 Git 提交，请核对本地版本。'
            } elseif ($result.LocalRevision -eq $result.RemoteRevision) {
                $result.Status='Current'
                $result.Message='本地 HEAD 与远程主分支提交一致。'
            } else {
                $result.Status='Different'
                $result.Message='本地和远程提交不同，请核对提交及变更后决定是否更新；本工具未修改工作树。'
            }
        } elseif ($remote.TimedOut) {
            $result.Message='远程查询超时。继续使用已验证的本地工具和规则。'
        } else {
            $result.Message='远程查询失败。继续使用已验证的本地工具和规则。'
        }
    } catch {
        $result.Message='版本查询不可用。继续使用已验证的本地工具和规则。'
    }
}
if ($PassThru) {
    $result
} else {
    $result | Format-List Repository,Branch,CheckedAt,Status,LocalRevision,RemoteRevision,Message
}
