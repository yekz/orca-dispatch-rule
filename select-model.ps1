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
    $file = Join-Path $dir "$agent-v2.json"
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
        if ($id -cmatch '^[a-z0-9_-]+/(deepseek-v4\.1-flash(-sg)?(-free)?|hy4flash-free)$') { $id }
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
    $map = @{'WorkBuddy'='workbuddy';'Trae'='trae';'Trae 国际版'='trae-global';'WorkBuddy 国际版'='workbuddy-global';'Qoder 连接器'='qoder';'Qoder 连接器国际版'='qoder-global';'豆包'='doubao'}
    $totals = @{}
    $globalBalance = 0.0
    $regions = @{}
    foreach ($g in $groups) {
        $base = $map[$g.name]
        if (!$base) { continue }
        foreach ($a in $g.accounts) {
            if ($a.member -eq $false -or ($a.expiringSoon -le 0 -and $base -notlike 'workbuddy*')) { continue }
            $provider = $base
            if ($base -in 'workbuddy','trae') {
                $region = $a.region
                if (!$region -and $base -eq 'workbuddy') {
                    if (!$regions.Count) {
                        foreach ($key in 'cn','global') {
                            try {
                                $pool = Get-Content (Join-Path $HOME ".dsh/.workbuddy-pool.$key.json") -Raw | ConvertFrom-Json -AsHashtable
                                $regions[$key] = @($pool.probes.Values.accountName)
                            } catch { $regions[$key] = @() }
                        }
                    }
                    $matchesByRegion = @($regions.Keys | Where-Object { $a.name -and $regions[$_] -ccontains $a.name })
                    if ($matchesByRegion.Count -eq 1 -and $regions.cn.Count -and $regions.global.Count) { $region = $matchesByRegion[0] }
                }
                if ($region -in 'global','intl','ai') { $provider += '-global' }
                elseif ($region -ne 'cn') {
                    $out.notes += "$base 有积分未能分区，不计入任一区"; continue
                }
            }
            if ($provider -eq 'workbuddy-global' -and $a.credits -gt 0) { $globalBalance += [double]$a.credits }
            if ($a.expiringSoon -le 0) { continue }
            $totals[$provider] += [double]$a.expiringSoon
        }
    }
    $sg = 'workbuddy-global/deepseek-v4.1-flash-sg'
    $useSG = $globalBalance -gt 0 -and 'workbuddy-global' -notin $SkipProvider -and $sg -cin $ids
    foreach ($provider in ($totals.Keys | Sort-Object)) {
        if ($provider -eq 'workbuddy-global' -and $useSG) { continue }
        $model = "$provider/deepseek-v4.1-flash"
        if ($provider -notin $SkipProvider -and $model -cin $ids) {
            @{tier=1;agent='dsh';model=$model;expiring=[math]::Round($totals[$provider],2);pool=$true}
        } elseif ($provider -notin $SkipProvider) { $out.notes += "$provider 有临期积分，但未列出目标模型" }
    }
    if ($useSG) {
        $exp = [double]$totals['workbuddy-global']
        $tier = if ($exp -gt 0) {1} else {2}
        @{tier=$tier;agent='dsh';model=$sg;pool=$true;balance=[math]::Round($globalBalance,2);expiring=[math]::Round($exp,2)}
    }
}

function Find-FreePool($ids) {
    if ('workbuddy-global' -notin $SkipProvider) {
        $id = 'workbuddy-global/deepseek-v4.1-flash'
        $until = 0L
        if ($id -cin $ids) {
            try { $until = [long](& node (Join-Path $PSScriptRoot 'workbuddy-promo.cjs') 2>$null) } catch {}
        }
        if ($until -gt $now*1000) {
            @{tier=3;agent='dsh';model=$id;pool=$true;promoUntil=$until}
        } elseif ("$id-free" -cin $ids) {
            @{tier=3;agent='dsh';model="$id-free";pool=$true}
        } else { $out.notes += 'WorkBuddy 国际 DeepSeek-V4.1 Flash 未确认免费入口或有效活动，跳过免费档' }
    }
    foreach ($provider in 'workbuddy','workbuddy-global') {
        $model = "$provider/hy4flash-free"
        if ($provider -notin $SkipProvider -and $model -cin $ids) {
            @{tier=4;agent='dsh';model=$model;pool=$true}
        }
    }
}

$out = [ordered]@{week=@{mode='unknown'};candidates=@();notes=@()}
if (!$SkipQuota) {
    try { $week = Read-Week; if ($week) { $out.week = $week } } catch {}
}
if ($External -or $out.week.mode -ne 'internal') {
    $ids = @()
    try { $ids = @(Read-Models dsh) } catch { $out.notes += 'DSH 目录不可用' }
    try {
        $s = Get-Content (Join-Path $HOME '.dsh/dsh-connect-credits/snapshot.json') -Raw | ConvertFrom-Json
        $age = $now-[math]::Floor($s.at/1000)
        if ($s.status -ne 'ready' -or $age -lt -5 -or $age -gt 1800) { throw 'stale' }
        $out.snapshotAgeSec = $age
        $out.candidates = @(Find-DSH $s.groups $ids)
    } catch { $out.notes += '快照过期或不可读，临期未知' }
    $free = @(Find-FreePool $ids)
    $out.candidates = @($out.candidates | Where-Object { $_.model -notin $free.model })
    $out.candidates += $free
    if ($out.candidates | Where-Object pool) {
        $out.notes += '临期和免费均由 DSH 池内自动选账号，单号耗尽不切换。国内与国际独立。'
    }
    try {
        $ids = @(Read-Models opencode)
        foreach ($id in 'opencode/deepseek-v4.1-flash-free','opencode-go/deepseek-v4.1-flash') {
            $provider = $id.Split('/')[0]
            if ($id -cin $ids -and $provider -notin $SkipProvider) {
                $tier = if ($provider -eq 'opencode') {5} else {6}
                $out.candidates += @{tier=$tier;agent='opencode';model=$id}
            }
        }
    } catch { $out.notes += 'OpenCode 目录不可用' }
}
$labels = @('','临期积分','SG 消耗积分','DeepSeek-V4.1 Flash 每日免费','HY4 Flash 免费池','OpenCode 免费候选','Go 付费')
$mode = switch ($out.week.mode) {
    'internal' { '充裕，优先 Codex 自行或内部编排' }
    'external' { '偏紧，优先外派' }
    'balanced' { '正常，按任务选择' }
    default { if ($SkipQuota) { '已跳过周额度' } else { '周额度未知，按任务选择' } }
}
if ($null -ne $out.week.left) {
    $mode += " | 剩 $($out.week.left)% / $($out.week.days) 天，日均 $($out.week.daily) 个百分点"
}
$out.notes = @($out.notes | Select-Object -Unique)
if ($Details) { $out | ConvertTo-Json -Compress -Depth 5; return }
"预算：$mode"
if ($null -ne $out.snapshotAgeSec) { "快照：$($out.snapshotAgeSec) 秒前" }
$i = 0
foreach ($item in $out.candidates) {
    $i++
    $rank = if ($i -eq 1) { '外派首选' } else { "备选$($i-1)" }
    $info = $labels[$item.tier]
    if ($item.pool) {
        $info += if ($item.model -match '-global/') { '，国际池' } else { '，国内池' }
    }
    if ($item.promoUntil) { $info = '国际池限时免费，活动结束 ' + [DateTimeOffset]::FromUnixTimeMilliseconds($item.promoUntil).ToLocalTime().ToString('yyyy-MM-dd HH:mm zzz') }
    if ($item.balance) { $info += "，余额 $($item.balance)" }
    if ($item.expiring) { $info += "，临期 $($item.expiring)" }

    "$rank | --agent $($item.agent) --model $($item.model) | $info"
}
if ($i) { '按序使用符合条件的候选，仅该区域模型池不可用时顺延。仅预选，未派工。' }
elseif ($External -or $out.week.mode -ne 'internal') { '无已核实的可用目录候选，按任务约束兜底。' }
$out.notes
