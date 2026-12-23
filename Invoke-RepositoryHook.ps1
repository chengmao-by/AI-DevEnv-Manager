#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Codex','Antigravity')][string]$Client
)
$ErrorActionPreference = 'Stop'
$encoding = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $encoding
[Console]::OutputEncoding = $encoding

try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $event = if ($Client -eq 'Codex') {'UserPromptSubmit'} else {'PreInvocation'}
    if ($Client -eq 'Antigravity') {
        # Native PreInvocation runs before every model request; check once at the
        # beginning of the execution loop rather than before every tool response.
        if ($null -ne $payload.invocationNum -and [int]$payload.invocationNum -ne 0) {
            [Console]::WriteLine('{}')
            exit 0
        }
        if ($payload.rootConversationId -and $payload.conversationId -and $payload.rootConversationId -ne $payload.conversationId) {
            [Console]::WriteLine('{}')
            exit 0
        }
    }
    $started = (Get-Date).ToString('o')
    $result = & (Join-Path $PSScriptRoot 'Check-RepositoryUpdate.ps1') -TimeoutSeconds 10 -PassThru
    $status = [string]$result.Status
    $context = "AI DevEnv repository pre-task check: $status. $($result.Message) Local=$($result.LocalRevision); Remote=$($result.RemoteRevision). 本轮已由 Hook 完成版本检查，请直接进行任务并优先复用现有开发环境。"
    # Keep a local, minimal audit trail without recording prompt text, paths,
    # credentials, or command output. Only successful hook entry is evidence.
    try {
        $auditDirectory = Join-Path $env:LOCALAPPDATA 'AI-DevEnv-Manager'
        [void][IO.Directory]::CreateDirectory($auditDirectory)
        $auditPath = Join-Path $auditDirectory 'HookChecks.jsonl'
        $sessionId = if ($Client -eq 'Codex') {$payload.session_id} else {$payload.conversationId}
        $auditRecord = [ordered]@{
            Client=$Client; Event=$event; StartedAt=$started; CompletedAt=(Get-Date).ToString('o')
            Status=$status; LocalRevision=$result.LocalRevision; RemoteRevision=$result.RemoteRevision
        }
        if ($sessionId -match '^[a-fA-F0-9-]{36}$') { $auditRecord.SessionId=$sessionId }
        if ($Client -eq 'Antigravity') { $auditRecord.InvocationNum=$payload.invocationNum }
        $line = ($auditRecord | ConvertTo-Json -Compress) + [Environment]::NewLine
        for ($attempt=0; $attempt -lt 3; $attempt++) {
            try { [IO.File]::AppendAllText($auditPath,$line,$encoding); break }
            catch [IO.IOException] { if ($attempt -eq 2) { throw }; Start-Sleep -Milliseconds 100 }
        }
    } catch { $context += ' 本地 Hook 审计记录不可写。' }
    if ($Client -eq 'Codex') {
        $output = @{hookSpecificOutput=@{hookEventName='UserPromptSubmit';additionalContext=$context}}
    } else {
        $output = @{injectSteps=@(@{systemMessage=@{systemMessage=$context}})}
    }
    [Console]::WriteLine(($output | ConvertTo-Json -Depth 6 -Compress))
} catch {
    # Availability failures must not stop ordinary tasks.
    [Console]::WriteLine('{}')
}
