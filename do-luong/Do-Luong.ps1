# Do luong tai (benchmark) cho PSO: quet nhieu muc concurrency, ghi CSV theo tung vong.
# So lieu lay tu /metrics (prometheus-net) + do tre tung request tai client.
#
# Cach dung:
#   pwsh -File do-luong/Do-Luong.ps1 -Url http://localhost:5045/ -Levels 1,5,10,20,50 -Rounds 30
#   pwsh -File do-luong/Do-Luong.ps1 -Url http://localhost:5045/Phong -Levels 10 -Rounds 60 -OutFile ket-qua.csv
#
# Cot CSV: level,round,elapsed_s,rps,requests,errors,avg_ms,p50_ms,p95_ms,max_ms,
#          cpu_seconds,cpu_pct,mem_mb,threads,in_progress,total_requests
#   cpu_pct = % CPU cua 1 core (co the > 100 neu app dung nhieu luong).
#   Moi round ~ 1 giay => Rounds = so giay do moi muc concurrency.
param(
    [string]$Url = 'http://localhost:5045/',
    [string]$Levels = '1,5,10,20,50',
    [int]$Rounds = 30,
    [int]$WarmupRounds = 3,
    [string]$OutFile = ''
)

$ErrorActionPreference = 'Stop'
# CSV dung dau '.' thap phan de Python/pandas doc truc tiep.
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
$levelsArr = @($Levels -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { [int]$_ })
if (-not $OutFile) {
    $OutFile = Join-Path $PSScriptRoot ("ket-qua-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}

$metricsUrl = ([Uri]$Url).GetLeftPart([UriPartial]::Authority) + '/metrics'
$handler = [Net.Http.SocketsHttpHandler]::new()
$handler.MaxConnectionsPerServer = 200
$client = [Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds(60)

function Get-SoDo {
    param([string]$Ten)
    $tong = 0.0
    foreach ($dong in $script:metricsText -split "`n") {
        if ($dong.StartsWith($Ten)) {
            $p = $dong.Split(' ')
            if ($p.Length -ge 2) { $tong += [double]::Parse($p[-1], [Globalization.CultureInfo]::InvariantCulture) }
        }
    }
    $tong
}

function Get-ChiSo {
    $script:metricsText = $client.GetStringAsync($metricsUrl).GetAwaiter().GetResult()
    [pscustomobject]@{
        CpuSeconds    = Get-SoDo 'process_cpu_seconds_total'
        MemMb         = [math]::Round((Get-SoDo 'process_working_set_bytes') / 1MB, 1)
        Threads       = [int](Get-SoDo 'process_num_threads')
        InProgress    = [int](Get-SoDo 'http_requests_in_progress')
        TotalRequests = [int64](Get-SoDo 'http_requests_received_total')
    }
}

# Ban $level request dong thoi, lap lai cho du 1 giay => moi vong la 1 giay so lieu.
function Invoke-Vong {
    param([int]$Level)
    $ketQua = [Collections.Generic.List[object]]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do {
        $dangCho = [Collections.Generic.List[object]]::new()
        for ($i = 0; $i -lt $Level; $i++) {
            try {
                $dangCho.Add([pscustomobject]@{ Task = $client.GetAsync($Url); BatDau = $sw.Elapsed.TotalMilliseconds })
            } catch {
                $ketQua.Add([pscustomobject]@{ Ms = $sw.Elapsed.TotalMilliseconds; Code = 0 })
            }
        }
        while ($dangCho.Count -gt 0) {
            for ($j = $dangCho.Count - 1; $j -ge 0; $j--) {
                $m = $dangCho[$j]
                if ($m.Task.IsCompleted) {
                    $code = 0
                    try {
                        if ($m.Task.IsCompletedSuccessfully) { $code = [int]$m.Task.Result.StatusCode; $m.Task.Result.Dispose() }
                    } catch { $code = 0 }
                    $ketQua.Add([pscustomobject]@{ Ms = $sw.Elapsed.TotalMilliseconds - $m.BatDau; Code = $code })
                    $dangCho.RemoveAt($j)
                }
            }
            if ($dangCho.Count -gt 0) { Start-Sleep -Milliseconds 1 }
        }
    } while ($sw.Elapsed.TotalMilliseconds -lt 1000)
    [pscustomobject]@{ Latencies = $ketQua; Elapsed = $sw.Elapsed.TotalSeconds }
}

function Get-PhanVi {
    param([double[]]$Mang, [double]$P)
    if ($Mang.Count -eq 0) { return 0 }
    $s = $Mang | Sort-Object
    $idx = [math]::Min($s.Count - 1, [math]::Max(0, [int][math]::Ceiling($P * $s.Count) - 1))
    [math]::Round($s[$idx], 2)
}

"URL      : $Url"
"Metrics  : $metricsUrl"
"Levels   : $($levelsArr -join ', ')"
"Rounds   : $Rounds (+$WarmupRounds warmup)"
"Xuat CSV : $OutFile"
""

$tatCa = [Collections.Generic.List[object]]::new()
foreach ($level in $levelsArr) {
    Write-Host ("[level {0}] warmup..." -f $level)
    for ($w = 0; $w -lt $WarmupRounds; $w++) { Invoke-Vong -Level $level | Out-Null }

    for ($r = 1; $r -le $Rounds; $r++) {
        $chiSoTruoc = Get-ChiSo
        $kq = Invoke-Vong -Level $level
        $chiSoSau = Get-ChiSo

        $ms = @($kq.Latencies | ForEach-Object { $_.Ms })
        $loi = @($kq.Latencies | Where-Object { $_.Code -lt 200 -or $_.Code -ge 400 }).Count
        $dong = [pscustomobject]@{
            level          = $level
            round          = $r
            elapsed_s      = [math]::Round($kq.Elapsed, 3)
            rps            = [math]::Round($kq.Latencies.Count / [math]::Max($kq.Elapsed, 0.001), 1)
            requests       = $kq.Latencies.Count
            errors         = $loi
            avg_ms         = if ($ms.Count) { [math]::Round(($ms | Measure-Object -Average).Average, 2) } else { 0 }
            p50_ms         = Get-PhanVi -Mang $ms -P 0.50
            p95_ms         = Get-PhanVi -Mang $ms -P 0.95
            max_ms         = if ($ms.Count) { [math]::Round(($ms | Measure-Object -Maximum).Maximum, 2) } else { 0 }
            cpu_seconds    = [math]::Round($chiSoSau.CpuSeconds - $chiSoTruoc.CpuSeconds, 4)
            cpu_pct        = [math]::Round((($chiSoSau.CpuSeconds - $chiSoTruoc.CpuSeconds) / [math]::Max($kq.Elapsed, 0.001)) * 100, 1)
            mem_mb         = $chiSoSau.MemMb
            threads        = $chiSoSau.Threads
            in_progress    = $chiSoSau.InProgress
            total_requests = $chiSoSau.TotalRequests
        }
        $tatCa.Add($dong)
        Write-Host ("  round {0,3}: rps={1,7} avg={2,7}ms p95={3,8}ms err={4} cpu={5,5}s mem={6,7}MB" -f `
                $r, $dong.rps, $dong.avg_ms, $dong.p95_ms, $dong.errors, $dong.cpu_seconds, $dong.mem_mb)
    }
}

$tatCa | Export-Csv -Path $OutFile -NoTypeInformation -Encoding UTF8
$client.Dispose()
""
"Da ghi {0} dong vao {1}" -f $tatCa.Count, $OutFile
