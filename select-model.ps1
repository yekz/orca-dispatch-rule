#Requires -Version 7.0
[CmdletBinding()]
param([switch]$Details, [switch]$External, [switch]$Refresh, [switch]$SkipQuota,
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

function Resolve-WorkBuddyRegion($name) {
    if (!$name) { return }
    try {
        $regions = foreach ($region in 'cn','global') {
            $pool = Get-Content (Join-Path $HOME ".dsh/.workbuddy-pool.$region.json") -Raw | ConvertFrom-Json -AsHashtable
            if ($pool.probes.Values.accountName -ccontains $name) { $region }
        }
        if (@($regions).Count -eq 1) { return $regions }
    } catch { return }
}

function Find-DSH($groups,$ids) {
    $map = @{'WorkBuddy'='workbuddy';'Trae'='trae';'Qoder 连接器'='qoder';'Qoder 连接器国际版'='qoder-global';'豆包'='doubao'}
    $options = foreach ($g in $groups) {
        $base = $map[$g.name]
        if (!$base -or $g.limitedAll) { continue }
        $multiple = @($g.accounts | Where-Object current).Count -gt 1
        $index = 0
        foreach ($a in $g.accounts) {
            $index++
            if (!$a.current -or $a.limit) { continue }
            $provider = $base
            $region = $null
            if ($base -eq 'workbuddy') {
                $region = Resolve-WorkBuddyRegion $a.name
                if ($region -eq 'global') { $provider = 'workbuddy-global' }
            }
            if ($provider -in $SkipProvider) { continue }
            $check = if ($region) { "地区推断=$region，需确认扣费账号" }
                     elseif ($multiple -or $base -eq 'workbuddy') { '地区或账号未确定，核实后使用' }
                     else { '核实扣费账号' }
            $model = "$provider/deepseek-v4.1-flash"
            if ($a.expiringSoon -gt 0 -and $model -cin $ids) {
                @{tier=1;agent='dsh';check=$check;multipleCurrent=$multiple;model=$model;row=$index;expiring=[math]::Round([double]$a.expiringSoon,2)}
            }
            if ($base -eq 'workbuddy' -and "$provider/hy4flash-free" -cin $ids) {
                @{tier=2;agent='dsh';model="$provider/hy4flash-free";check=$check;row=$index;multipleCurrent=$multiple}
            }
        }
    }
    $options | Sort-Object { $_.tier },{ $_.row },{ $_.model } -Stable -Unique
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
        if ($out.candidates) { $out.notes += '同档优先用最早到期的积分，地区匹配仅供参考。' }
    } catch { $out.notes += 'DSH 快照过期、不可读或目录不可用' }
    if (!$out.candidates -or ($out.candidates | Where-Object { $_.multipleCurrent -or $_.check -match '未确定' })) {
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
$labels = @('','临期积分','WorkBuddy 免费候选','OpenCode 免费候选','Go 付费')
$mode = switch ($out.week.mode) {
    'internal' { '充裕，优先 Codex 自行或内部编排' }
    'external' { '偏紧，优先外派' }
    'balanced' { '正常，按任务选择' }
    default { if ($SkipQuota) { '已跳过周额度' } else { '周额度未知，按任务选择' } }
}
if ($null -ne $out.week.left) {
    $mode += " | 剩 $($out.week.left)% / $($out.week.days) 天，日均 $($out.week.daily) 个百分点"
}
if ($Details) { $out | ConvertTo-Json -Compress -Depth 5; return }
"预算：$mode"
if ($null -ne $out.snapshotAgeSec) { "快照：$($out.snapshotAgeSec) 秒前" }
$i = 0
foreach ($item in $out.candidates) {
    $i++
    $rank = if ($i -eq 1) { '外派首选' } else { "备选$($i-1)" }
    $info = $labels[$item.tier]
    if ($item.row) { $info += "，组内第$($item.row)行" }
    if ($item.expiring) { $info += "，临期 $($item.expiring)" }
    if ($item.check) { $info += "，$($item.check)" }
    "$rank | --agent $($item.agent) --model $($item.model) | $info"
}
if ($i) { '按序使用符合条件的候选，账号、计费或额度不符就跳到下一项。仅预选，未派工。' }
elseif ($External -or $out.week.mode -ne 'internal') { '无已核实的可用目录候选，按任务约束兜底。' }
$out.notes
