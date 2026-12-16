#Requires -Version 7.0
[CmdletBinding()]
param([switch]$External, [switch]$Refresh, [switch]$SkipQuota,
      [string[]]$SkipProvider = @(), [string]$CodexPath)

$ErrorActionPreference = 'Stop'
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$cli = if ($env:ORCA_CLI_COMMAND) { $env:ORCA_CLI_COMMAND } else { 'orca' }

function Read-Week {
    $exe = $CodexPath
    if (!$exe) { $exe = (Get-Command codex.exe -ErrorAction Ignore).Source }
    if (!$exe) {
        $paths = @(Get-Process codex -ErrorAction Ignore | Select-Object -ExpandProperty Path -Unique)
        if ($paths.Count -eq 1) { $exe = $paths[0] }
    }
    if (!$exe) { return }
    $p = [Diagnostics.Process]::new()
    try {
        $p.StartInfo = [Diagnostics.ProcessStartInfo]::new($exe, 'app-server')
        $p.StartInfo.UseShellExecute = $false
        $p.StartInfo.CreateNoWindow = $true
        $p.StartInfo.RedirectStandardInput = $true
        $p.StartInfo.RedirectStandardOutput = $true
        $p.StartInfo.RedirectStandardError = $true
        if (!$p.Start()) { return }
        $null = $p.StandardError.ReadToEndAsync()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $requests = @(
            '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"orca_dispatch","version":"1"}}}',
            '{"id":2,"method":"account/rateLimits/read","params":{}}'
        )
        foreach ($req in $requests) {
            $p.StandardInput.WriteLine($req)
            do {
                $line = $p.StandardOutput.ReadLineAsync()
                if (!$line.Wait([Math]::Max(0,6000-[int]$timer.ElapsedMilliseconds)) -or !$line.Result) { return }
                $msg = $line.Result | ConvertFrom-Json
            } until ($msg.id -eq ($req | ConvertFrom-Json).id)
            if ($msg.error) { return }
        }
        $limits = $msg.result.rateLimits
        foreach ($w in @($limits.primary,$limits.secondary)) {
            if ($w.windowDurationMins -ne 10080 -or $null -eq $w.usedPercent) { continue }
            $days = ($w.resetsAt-$now)/86400
            $left = 100-$w.usedPercent
            if ($days -gt 0 -and $days -le 7 -and $left -ge 0 -and $left -le 100) {
                $daily = $left/$days
                $mode = if ($daily -gt 110/7) {'internal'} elseif ($daily -lt 90/7) {'external'} else {'balanced'}
                return @{mode=$mode;left=$left;days=[Math]::Round($days,2);daily=[Math]::Round($daily,2)}
            }
        }
    } finally {
        try { if (!$p.HasExited) { $p.Kill() } } catch {}
        $p.Dispose()
    }
}

function Read-Models($agent) {
    $dir = Join-Path $HOME '.orca/cache/dispatch'
    $file = Join-Path $dir "$agent.json"
    try {
        if (!$Refresh -and (Test-Path $file)) {
            $cache = Get-Content $file -Raw | ConvertFrom-Json
            if ($cache.cli -eq $cli -and $cache.version -eq $env:ORCA_APP_VERSION -and
                ($now -ge $cache.at -and $now-$cache.at -lt 600) -and $cache.ids) { return $cache.ids }
        }
    } catch {}
    $raw = & $cli agent models --agent $agent --json 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'model lookup failed' }
    $models = ($raw | Out-String | ConvertFrom-Json).result.models
    if (!$models) { throw 'empty catalog' }
    $ids = foreach ($m in $models) {
        $id = $m.id
        if ($id.StartsWith('[')) { $id = ($id | ConvertFrom-Json) -join '/' }
        if ($id -cmatch '^[a-z0-9_-]+/(deepseek-v4\.1-flash(-free)?|hy4flash-free)$') { $id }
    }
    try {
        [IO.Directory]::CreateDirectory($dir) | Out-Null
        $data = @{cli=$cli;version=$env:ORCA_APP_VERSION;at=$now;ids=@($ids)} | ConvertTo-Json -Compress
        $tmp = "$file.$PID.tmp"
        [IO.File]::WriteAllText($tmp,$data)
        [IO.File]::Move($tmp,$file,$true)
    } catch {}
    return $ids
}

function Find-DSH($groups,$ids) {
    $map = @{'WorkBuddy'='workbuddy';'Trae'='trae';'Qoder 连接器'='qoder';'Qoder 连接器国际版'='qoder-global';'豆包'='doubao'}
    $options = foreach ($g in $groups) {
        $provider = $map[$g.name]
        if (!$provider -or $provider -in $SkipProvider -or $g.limitedAll) { continue }
        $multiple = @($g.accounts | Where-Object current).Count -gt 1
        $index = 0
        foreach ($a in $g.accounts) {
            $index++
            if (!$a.current -or $a.limit) { continue }
            $model = "$provider/deepseek-v4.1-flash"
            if ($a.expiringSoon -gt 0 -and $model -cin $ids) {
                @{tier=1;agent='dsh';multipleCurrent=$multiple;model=$model;row=$index;expiring=[math]::Round([double]$a.expiringSoon,2)}
            }
            if ($provider -eq 'workbuddy' -and 'workbuddy/hy4flash-free' -cin $ids) {
                @{tier=2;agent='dsh';model='workbuddy/hy4flash-free';multipleCurrent=$multiple}
            }
        }
    }
    $options | Sort-Object { $_.tier },{ $_.model },{ $_.row } -Stable -Unique
}

$out = [ordered]@{week=@{mode='unknown'};candidates=@();notes=@()}
if (!$SkipQuota) {
    try { $week = Read-Week; if ($week) { $out.week = $week } } catch {}
}
if ($External -or $out.week.mode -ne 'internal') {
    try {
        $s = Get-Content (Join-Path $HOME '.dsh/dsh-connect-credits/snapshot.json') -Raw | ConvertFrom-Json
        $age = $now-[math]::Floor($s.at/1000)
        if ($s.status -ne 'ready' -or $age -lt -5 -or $age -gt 1800) { throw 'stale' }
        $out.snapshotAgeSec = $age
        $out.candidates = @(Find-DSH $s.groups @(Read-Models dsh))
        $other = @($s.groups.accounts | Where-Object { $_.expiringSoon -gt 0 -and !$_.current -and !$_.limit })
        if ($other.Count) { $out.notes += '另有非当前账号临期，未自动切换' }
        if ($out.candidates) { $out.notes += 'row 为组内行号。核对地区、实际账号、到期顺序与扣费后再派工。' }
    } catch { $out.notes += 'DSH 快照过期、不可读或目录不可用' }
    if (!$out.candidates) {
        try {
            $ids = @(Read-Models opencode)
            foreach ($id in 'opencode/deepseek-v4.1-flash-free','opencode-go/deepseek-v4.1-flash') {
                $provider = $id.Split('/')[0]
                if ($id -cin $ids -and $provider -notin $SkipProvider) {
                    $tier = if ($provider -eq 'opencode') {3} else {4}
                    $out.candidates += @{tier=$tier;agent='opencode';model=$id}
                }
            }
        } catch { $out.notes += 'OpenCode 目录不可用' }
    }
}
$out | ConvertTo-Json -Compress -Depth 5
