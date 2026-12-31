#requires -Version 5.1
<#
    Сэмплер метрик для A/B-замеров «игра + фильм на втором мониторе».
    Игра определяется из config.json (поле GameProcess) или параметра -GameProcess.
    Пример: powershell -NoProfile -ExecutionPolicy Bypass -File tools\Measure-Cinema.ps1 -DurationSec 120
    Пишет CSV в logs\measure-*.csv; ничего в системе не меняет.
#>
[CmdletBinding()]
param(
    [int]$DurationSec = 60,
    [int]$IntervalMs = 1000,
    [string]$OutFile = '',
    [string]$GameProcess = ''
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$LogsDir = Join-Path $ProjectRoot 'logs'
if (-not (Test-Path -LiteralPath $LogsDir)) { New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null }
if ([string]::IsNullOrWhiteSpace($OutFile)) {
    $OutFile = Join-Path $LogsDir ('measure-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv')
} elseif (-not [System.IO.Path]::IsPathRooted($OutFile)) {
    $OutFile = Join-Path $ProjectRoot $OutFile
}

$cfgGameProcess = ''
try {
    $cfgFile = Join-Path $ProjectRoot 'config.json'
    if (Test-Path -LiteralPath $cfgFile) {
        $cfgObject = [System.IO.File]::ReadAllText($cfgFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($cfgObject -and -not [string]::IsNullOrWhiteSpace([string]$cfgObject.GameProcess)) { $cfgGameProcess = [string]$cfgObject.GameProcess }
    }
} catch { }
if (-not [string]::IsNullOrWhiteSpace($GameProcess)) { $gameProc = $GameProcess.Trim() }
elseif (-not [string]::IsNullOrWhiteSpace($cfgGameProcess)) { $gameProc = $cfgGameProcess.Trim() }
else { $gameProc = 'game' }
$gameProc = [System.IO.Path]::GetFileNameWithoutExtension($gameProc)
if ([string]::IsNullOrWhiteSpace($gameProc)) { $gameProc = 'game' }
$targetNames = @($gameProc, 'dwm') | Select-Object -Unique
if ($DurationSec -lt 1) { $DurationSec = 1 }
if ($IntervalMs -lt 250) { $IntervalMs = 250 }

function Get-CounterSamplesSafe {
    param([string]$Path)
    try { return @((Get-Counter -Counter $Path -ErrorAction Stop).CounterSamples) } catch { return @() }
}

function Get-EngineUsage {
    param([hashtable]$PidToName)
    $result = @{}
    $samples = Get-CounterSamplesSafe '\GPU Engine(*)\Utilization Percentage'
    foreach ($c in $samples) {
        $v = [double]$c.CookedValue
        if ($v -le 0.05) { continue }
        if ($c.InstanceName -match '^pid_(\d+)_.*engtype_([A-Za-z0-9]+)') {
            $pidValue = [int]$Matches[1]
            $engine = $Matches[2].ToLowerInvariant()
            $allKey = "all|$engine"
            if (-not $result.ContainsKey($allKey)) { $result[$allKey] = 0.0 }
            $result[$allKey] = [double]$result[$allKey] + $v
            if ($PidToName.ContainsKey($pidValue)) {
                $name = $PidToName[$pidValue]
                $key = "$name|$engine"
                if (-not $result.ContainsKey($key)) { $result[$key] = 0.0 }
                $result[$key] = [double]$result[$key] + $v
            }
        }
    }
    return $result
}

$samples = New-Object System.Collections.ArrayList
$started = Get-Date
$deadline = $started.AddSeconds($DurationSec)
$tick = 0

Write-Host ("Замер метрик запущен: {0} с, интервал {1} мс, игра: {2}. Файл: {3}" -f $DurationSec, $IntervalMs, $gameProc, $OutFile)
Write-Host 'Во время замера играйте и смотрите фильм как обычно; окно можно свернуть.'

while ((Get-Date) -lt $deadline) {
    $loopStart = Get-Date
    $tick++
    $procs = @(Get-Process -Name $targetNames -ErrorAction SilentlyContinue)
    $pidToName = @{}
    foreach ($p in $procs) { $pidToName[$p.Id] = $p.ProcessName }

    $eng = Get-EngineUsage -PidToName $pidToName
    $ded = (Get-CounterSamplesSafe '\GPU Adapter Memory(*)\Dedicated Usage' | Measure-Object -Property CookedValue -Sum).Sum
    $sha = (Get-CounterSamplesSafe '\GPU Adapter Memory(*)\Shared Usage' | Measure-Object -Property CookedValue -Sum).Sum
    if ($null -eq $ded) { $ded = 0 }
    if ($null -eq $sha) { $sha = 0 }

    $freeRamMb = $null
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $freeRamMb = [math]::Round([double]$os.FreePhysicalMemory / 1024, 0)
    } catch { }

    $game = @($procs | Where-Object { $_.ProcessName -eq $gameProc })
    $gameWs = if ($game.Count -gt 0) { [math]::Round(($game | Measure-Object -Property WorkingSet64 -Sum).Sum / 1MB, 0) } else { 0 }

    function Get-Eng {
        param([string]$Key)
        if ($eng.ContainsKey($Key)) { return [math]::Round([double]$eng[$Key], 2) }
        return 0
    }

    $row = [pscustomobject]@{
        time                    = (Get-Date).ToString('HH:mm:ss')
        dedicated_mb            = [math]::Round($ded / 1MB, 0)
        shared_gpu_mb           = [math]::Round($sha / 1MB, 0)
        free_ram_mb             = $freeRamMb
        game_ws_mb              = $gameWs
        game_3d_pct             = (Get-Eng "$gameProc|3d")
        game_videodecode_pct    = (Get-Eng "$gameProc|videodecode")
        game_videoprocessing_pct= (Get-Eng "$gameProc|videoprocessing")
        game_videoencode_pct    = (Get-Eng "$gameProc|videoencode")
        all_3d_pct              = (Get-Eng 'all|3d')
        all_videodecode_pct     = (Get-Eng 'all|videodecode')
        all_videoprocessing_pct = (Get-Eng 'all|videoprocessing')
        all_videoencode_pct     = (Get-Eng 'all|videoencode')
    }
    [void]$samples.Add($row)

    $remain = $IntervalMs - [int]((Get-Date) - $loopStart).TotalMilliseconds
    if ($remain -gt 0) { Start-Sleep -Milliseconds $remain }
}

$samples | Export-Csv -LiteralPath $OutFile -NoTypeInformation -Encoding UTF8

function Get-SummaryLine {
    param([string]$Column)
    $vals = @($samples | ForEach-Object { [double]$_.$Column })
    $m = $vals | Measure-Object -Minimum -Maximum -Average
    return ("{0}: avg={1:N1}, max={2:N1}, min={3:N1}" -f $Column, $m.Average, $m.Maximum, $m.Minimum)
}

Write-Host ''
Write-Host ("Замер завершён: {0} точек, CSV: {1}" -f $samples.Count, $OutFile)
foreach ($col in @('dedicated_mb', 'shared_gpu_mb', 'free_ram_mb', 'game_ws_mb', 'game_3d_pct', 'game_videodecode_pct', 'game_videoprocessing_pct', 'game_videoencode_pct', 'all_3d_pct', 'all_videodecode_pct', 'all_videoprocessing_pct', 'all_videoencode_pct')) {
    Write-Host (Get-SummaryLine $col)
}