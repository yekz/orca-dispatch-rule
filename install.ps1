#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param([string]$Directory = (Join-Path $HOME '.orca/instructions'), [switch]$Update)
$ErrorActionPreference = 'Stop'
$dir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
$rule = Join-Path $dir 'dispatch.md'
$config = Join-Path $dir 'opencode.json'
$ref = $rule.Replace('\','/')
if ($ref -match '[\s"''`$;&|<>]') { throw '请选择不含空格或 shell 特殊字符的安装路径。' }
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'dispatch.md'))
$json = ConvertTo-Json -InputObject @{ instructions = @($ref) } -Compress
$files = [ordered]@{ $rule = $source; $config = $json }
$files[(Join-Path $dir 'select-model.ps1')] = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'select-model.ps1'))
$files[(Join-Path $dir 'workbuddy-promo.cjs')] = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'workbuddy-promo.cjs'))
$changed = foreach ($path in $files.Keys) {
    if ([IO.File]::Exists($path)) {
        $current = [IO.File]::ReadAllText($path)
        if ($current.Replace("`r`n","`n").TrimEnd() -ceq $files[$path].Replace("`r`n","`n").TrimEnd()) { continue }
        if (!$Update) { throw "已有不同内容 $path ，请先检查差异。如需备份后替换，请加 -Update。" }
    }
    $path
}
foreach ($path in $changed) {
    if ($PSCmdlet.ShouldProcess($path, '安装 Orca 调度规则或引用配置')) {
        [IO.Directory]::CreateDirectory($dir) | Out-Null
        if ([IO.File]::Exists($path)) {
            $backup = "$path.$([guid]::NewGuid().ToString('N')).bak"
            [IO.File]::Copy($path,$backup)
            Write-Output "备份 $backup"
        }
        [IO.File]::WriteAllText($path,$files[$path])
    }
}
$hint = "Orca主会话执行任务前读取${ref}并按其调度和验收。受派代理自主选择执行方式及内部编排。"
Write-Output "Orca / Codex 参数（追加）`n-c developer_instructions=$hint"
Write-Output "Orca / OpenCode 环境（合并）`nOPENCODE_CONFIG=$($config.Replace('\','/'))"
Write-Output "Orca 专用 DSH 配置片段（合并）`n- id: system-prompt`n  config:`n    personaSuffix: $hint"
