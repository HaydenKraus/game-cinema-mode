#requires -Version 5.1
<#
    Game Cinema — универсальный обратимый режим «кино на втором мониторе» для любой игры.
    Игра выбирается в графическом окне (запущенный процесс или .exe), профиль подстраивается под железо.
    Действия: Launch, Toggle, Restore, Status, TestDisplay, PlanJson.
#>
[CmdletBinding()]
param(
    [ValidateSet('Launch', 'Toggle', 'Restore', 'Status', 'TestDisplay', 'RecordersJson', 'PlanJson')]
    [string]$Action = 'Status',
    [string]$MovieUrl = '',
    [int]$TimeoutSec = 0,
    [string]$ConfigPath = '',
    [switch]$NoWait
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$ProjectRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ConfigPath)) { $ConfigPath = Join-Path $ProjectRoot 'config.json' }
$StateDir   = Join-Path $ProjectRoot 'state'
$BackupsDir = Join-Path $StateDir 'backups'
$LogsDir    = Join-Path $ProjectRoot 'logs'
$StateFile  = Join-Path $StateDir 'state.json'
$LogFile    = Join-Path $LogsDir 'cinema.log'

foreach ($d in @($StateDir, $BackupsDir, $LogsDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
    Write-Host $line
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Не найден конфиг: $ConfigPath"
}
$cfg = [System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json

# ---------------------------------------------------------------------------
# Автоопределение железа и расчёт профиля под компьютер
# ---------------------------------------------------------------------------
$script:SystemHardwareCache = $null
$HighPerfPlanGuid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$GpuPrefsPath = 'HKCU:\SOFTWARE\Microsoft\DirectX\UserGpuPreferences'

function Get-VideoControllersInfo {
    $list = @()
    $reg = @()
    $regRoot = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    try {
        foreach ($k in @(Get-ChildItem -LiteralPath $regRoot -ErrorAction SilentlyContinue)) {
            try {
                $pr = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
                if ($pr -and $pr.DriverDesc) {
                    $v = [int64]0
                    try { if ($null -ne $pr.'HardwareInformation.qwMemorySize') { $v = [int64]$pr.'HardwareInformation.qwMemorySize' } } catch { }
                    $reg += @{ Desc = [string]$pr.DriverDesc; Vram = $v }
                }
            } catch { }
        }
    } catch { }
    try {
        foreach ($g in @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)) {
            $name = [string]$g.Name
            $v = [int64]0
            foreach ($r in $reg) {
                if ($r.Desc -eq $name -and $r.Vram -gt $v) { $v = [int64]$r.Vram }
            }
            if ($v -le 0 -and $g.AdapterRAM) { try { $v = [int64]$g.AdapterRAM } catch { } }
            $vramMb = [int][Math]::Round($v / 1MB)
            if ($name) { $list += [pscustomobject]@{ Name = $name; VramMb = $vramMb } }
        }
    } catch { }
    return @($list)
}

function Get-SystemHardwareInfo {
    if ($null -ne $script:SystemHardwareCache) { return $script:SystemHardwareCache }

    $cpuName = ''; $cores = 0; $threads = 0
    try {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cpu) {
            $cpuName = ([string]$cpu.Name -replace '\s+', ' ').Trim()
            $cores = [int]$cpu.NumberOfCores; $threads = [int]$cpu.NumberOfLogicalProcessors
        }
    } catch { }
    $ramGb = 0.0
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs) { $ramGb = [Math]::Round([double]$cs.TotalPhysicalMemory / 1GB, 1) }
    } catch { }

    $gpus = @(Get-VideoControllersInfo)
    $mainGpu = $gpus | Sort-Object VramMb -Descending | Select-Object -First 1
    $gpuName = if ($mainGpu) { [string]$mainGpu.Name } else { 'Видеокарта не определена' }
    $vramMb = if ($mainGpu) { [int]$mainGpu.VramMb } else { 0 }

    $primary = $null
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $primScreen = [System.Windows.Forms.Screen]::PrimaryScreen
        $pm = [CinemaDisplayNative]::GetMode($primScreen.DeviceName)
        if ($pm) { $primary = @{ Device = $primScreen.DeviceName; Width = $pm.Width; Height = $pm.Height; Hz = $pm.Frequency } }
    } catch { }

    $secondDev = Get-SecondDisplayDevice
    $second = $null; $freqs = @()
    if ($secondDev) {
        try {
            $sm = [CinemaDisplayNative]::GetMode($secondDev)
            if ($sm) {
                $second = @{ Device = $secondDev; Width = $sm.Width; Height = $sm.Height; Hz = $sm.Frequency }
                $freqs = @([CinemaDisplayNative]::GetFrequencies($secondDev, $sm.Width, $sm.Height) | Sort-Object)
            }
        } catch { }
    }

    $info = @{
        CpuName = $cpuName; CpuCores = $cores; CpuThreads = $threads; RamGb = $ramGb;
        GpuName = $gpuName; VramMb = $vramMb; Gpus = @($gpus | ForEach-Object { @{ Name = $_.Name; VramMb = $_.VramMb } });
        Primary = $primary; Second = $second; SecondFrequencies = $freqs
    }
    $script:SystemHardwareCache = $info
    return $info
}

function Get-AutoPlan {
    $hw = Get-SystemHardwareInfo
    # Целевая частота второго монитора: 60 Гц, иначе ближайшая поддерживаемая
    $targetHz = 60
    if ($hw.Second -and $hw.SecondFrequencies) {
        $sorted = @($hw.SecondFrequencies | Sort-Object @{ Expression = { [Math]::Abs([int]$_ - 60) } }, @{ Expression = { [int]$_ } })
        if ($sorted.Count -gt 0) { $targetHz = [int]$sorted[0] }
    }
    # Целевой лимит FPS:
    # - 60–75 Гц основной монитор: 60 FPS (половина дала бы 30);
    # - иначе половина частоты, в пределах 60..180;
    # - для 4K-монитора и для слабой VRAM (<= 4 ГБ) — не выше 120 FPS.
    $primaryHz = 60
    if ($hw.Primary -and [int]$hw.Primary.Hz -gt 0) { $primaryHz = [int]$hw.Primary.Hz }
    if ($primaryHz -le 75) { $targetFps = 60 }
    else { $targetFps = [Math]::Max(60, [Math]::Min(180, [int][Math]::Round($primaryHz / 2.0, [MidpointRounding]::AwayFromZero))) }
    $vram = [int]$hw.VramMb
    if ($vram -gt 0 -and $vram -le 4096) { $targetFps = [Math]::Min($targetFps, 120) }
    if ($hw.Primary -and [int]$hw.Primary.Width -ge 3840) { $targetFps = [Math]::Min($targetFps, 120) }

    # Бюджет VRAM игры: ~68% дискретной памяти, буфер свободной VRAM: ~9%.
    # Для слабых GPU / iGPU (< 3072 МБ) лимиты VRAM не рекомендуются (0 = не задавать).
    $maxVram = 0; $freeVram = 0
    if ($vram -ge 3072) {
        $maxVram = [int]([Math]::Round(($vram * 0.68) / 100.0, [MidpointRounding]::AwayFromZero) * 100)
        $freeVram = [int]([Math]::Round(($vram * 0.09) / 50.0, [MidpointRounding]::AwayFromZero) * 50)
        if ($freeVram -lt 256) { $freeVram = 256 }
    }
    return @{
        SecondMonitorHz = $targetHz; FpsLimit = [double]$targetFps;
        MaxUsedVideoMemoryMb = $maxVram; TargetFreeVideoMemoryMb = $freeVram;
        PrimaryHz = $primaryHz; VramMb = $vram
    }
}

function Get-EffectiveSettings {
    $plan = Get-AutoPlan
    if ([bool]$cfg.AutoTune) {
        return @{
            SecondMonitorHz = [int]$plan.SecondMonitorHz; FpsLimit = [double]$plan.FpsLimit;
            MaxUsedVideoMemoryMb = [int]$plan.MaxUsedVideoMemoryMb; TargetFreeVideoMemoryMb = [int]$plan.TargetFreeVideoMemoryMb
        }
    }
    return @{
        SecondMonitorHz = [int]$cfg.SecondMonitorHz; FpsLimit = [double]$cfg.FpsLimit;
        MaxUsedVideoMemoryMb = [int]$cfg.MaxUsedVideoMemoryMb; TargetFreeVideoMemoryMb = [int]$cfg.TargetFreeVideoMemoryMb
    }
}

# ---------------------------------------------------------------------------
# Состояние (state.json)
# ---------------------------------------------------------------------------
function ConvertTo-HashtableDeep {
    param($Object)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $Object.PSObject.Properties) { $h[$p.Name] = ConvertTo-HashtableDeep $p.Value }
        return $h
    }
    if ($Object -is [System.Collections.IDictionary]) {
        $h = @{}
        foreach ($k in $Object.Keys) { $h[$k] = ConvertTo-HashtableDeep $Object[$k] }
        return $h
    }
    if (($Object -is [System.Collections.IEnumerable]) -and -not ($Object -is [string])) {
        $arr = @()
        foreach ($item in $Object) { $arr += ,(ConvertTo-HashtableDeep $item) }
        return ,$arr
    }
    return $Object
}

function Load-State {
    if (Test-Path -LiteralPath $StateFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $h = ConvertTo-HashtableDeep ($raw | ConvertFrom-Json)
                if (-not $h.ContainsKey('Launch')) { $h['Launch'] = $null }
                if (-not $h.ContainsKey('Toggle')) { $h['Toggle'] = $null }
                return $h
            }
        } catch {
            Write-Log "Не удалось прочитать state.json: $($_.Exception.Message)" 'WARN'
        }
    }
    return @{ Launch = $null; Toggle = $null }
}

function Save-State {
    param($StateObject)
    $json = $StateObject | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($StateFile, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# ---------------------------------------------------------------------------
# WinAPI: частота второго монитора (ChangeDisplaySettingsEx, без правки реестра)
# ---------------------------------------------------------------------------
if (-not ('CinemaDisplayNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Linq;

public class DisplayModeInfo {
    public int Width;
    public int Height;
    public int Frequency;
    public int BitsPerPel;
}

public static class CinemaDisplayNative {
    private const int ENUM_CURRENT_SETTINGS = -1;
    private const uint CDS_TEST = 0x00000002;
    private const uint DM_PELSWIDTH = 0x00080000;
    private const uint DM_PELSHEIGHT = 0x00100000;
    private const uint DM_DISPLAYFREQUENCY = 0x00400000;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public uint dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public uint dmDisplayOrientation;
        public uint dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public uint dmBitsPerPel;
        public uint dmPelsWidth;
        public uint dmPelsHeight;
        public uint dmDisplayFlags;
        public uint dmDisplayFrequency;
        public uint dmICMMethod;
        public uint dmICMIntent;
        public uint dmMediaType;
        public uint dmDitherType;
        public uint dmReserved1;
        public uint dmReserved2;
        public uint dmPanningWidth;
        public uint dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int ChangeDisplaySettingsEx(string deviceName, ref DEVMODE devMode, IntPtr hwnd, uint flags, IntPtr lParam);

    public static DisplayModeInfo GetMode(string device) {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, ENUM_CURRENT_SETTINGS, ref dm)) { return null; }
        DisplayModeInfo info = new DisplayModeInfo();
        info.Width = (int)dm.dmPelsWidth;
        info.Height = (int)dm.dmPelsHeight;
        info.Frequency = (int)dm.dmDisplayFrequency;
        info.BitsPerPel = (int)dm.dmBitsPerPel;
        return info;
    }

    public static int[] GetFrequencies(string device, int width, int height) {
        List<int> result = new List<int>();
        for (int i = 0; i < 4000; i++) {
            DEVMODE dm = new DEVMODE();
            dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            if (!EnumDisplaySettings(device, i, ref dm)) { break; }
            if ((int)dm.dmPelsWidth == width && (int)dm.dmPelsHeight == height) {
                int f = (int)dm.dmDisplayFrequency;
                if (f > 0 && !result.Contains(f)) { result.Add(f); }
            }
        }
        result.Sort();
        return result.ToArray();
    }

    public static bool IsKnownFrequency(string device, int width, int height, int hz) {
        int[] list = GetFrequencies(device, width, height);
        return list.Contains(hz);
    }

    public static bool Supports(string device, int width, int height, int hz) {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, ENUM_CURRENT_SETTINGS, ref dm)) { return false; }
        dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
        dm.dmPelsWidth = (uint)width;
        dm.dmPelsHeight = (uint)height;
        dm.dmDisplayFrequency = (uint)hz;
        int rc = ChangeDisplaySettingsEx(device, ref dm, IntPtr.Zero, CDS_TEST, IntPtr.Zero);
        return rc == 0;
    }

    public static int SetMode(string device, int width, int height, int hz) {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, ENUM_CURRENT_SETTINGS, ref dm)) { return -99; }
        dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
        dm.dmPelsWidth = (uint)width;
        dm.dmPelsHeight = (uint)height;
        dm.dmDisplayFrequency = (uint)hz;
        int test = ChangeDisplaySettingsEx(device, ref dm, IntPtr.Zero, CDS_TEST, IntPtr.Zero);
        if (test != 0) { return test; }
        return ChangeDisplaySettingsEx(device, ref dm, IntPtr.Zero, 0, IntPtr.Zero);
    }
}
'@
}

function Get-SecondDisplayDevice {
    if (-not [string]::IsNullOrWhiteSpace([string]$cfg.SecondMonitorDevice)) { return [string]$cfg.SecondMonitorDevice }
    Add-Type -AssemblyName System.Windows.Forms
    $primary = [System.Windows.Forms.Screen]::PrimaryScreen
    $others = @([System.Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary })
    if ($others.Count -eq 0) { return $null }
    $pick = $others | Where-Object { $_.Bounds.X -ge $primary.Bounds.Right } | Select-Object -First 1
    if (-not $pick) { $pick = $others | Select-Object -First 1 }
    return $pick.DeviceName
}

function Enable-CinemaDisplay {
    param($StateObject, [string]$Phase)
    $dev = Get-SecondDisplayDevice
    if (-not $dev) { Write-Log 'Второй монитор не найден — частота не меняется.' 'WARN'; return }
    $mode = [CinemaDisplayNative]::GetMode($dev)
    if (-not $mode) { Write-Log "Не удалось прочитать текущий режим $dev." 'WARN'; return }
    $targetHz = [int](Get-EffectiveSettings).SecondMonitorHz
    $info = @{
        Device = $dev; OriginalWidth = $mode.Width; OriginalHeight = $mode.Height;
        OriginalHz = $mode.Frequency; AppliedHz = $mode.Frequency; Changed = $false
    }
    if ($mode.Frequency -eq $targetHz) {
        Write-Log "Второй монитор ($dev) уже в режиме $($mode.Width)x$($mode.Height) @ $targetHz Гц — менять не нужно."
        $StateObject[$Phase] = $info
        return
    }
    $freqs = [CinemaDisplayNative]::GetFrequencies($dev, $mode.Width, $mode.Height)
    if (-not [CinemaDisplayNative]::Supports($dev, $mode.Width, $mode.Height, $targetHz)) {
        Write-Log ("Режим {0}x{1} @ {2} Гц не поддерживается для {3}. Доступно: {4}. Оставляю {5} Гц." -f $mode.Width, $mode.Height, $targetHz, $dev, ($freqs -join ', '), $mode.Frequency) 'WARN'
        $StateObject[$Phase] = $info
        return
    }
    $rc = [CinemaDisplayNative]::SetMode($dev, $mode.Width, $mode.Height, $targetHz)
    if ($rc -eq 0) {
        Start-Sleep -Milliseconds 900
        $now = [CinemaDisplayNative]::GetMode($dev)
        if ($now -and $now.Frequency -eq $targetHz) {
            $info.AppliedHz = $now.Frequency
            $info.Changed = $true
            Write-Log "Второй монитор ($dev): частота $($mode.Frequency) -> $targetHz Гц ($($mode.Width)x$($mode.Height), временно, без записи в реестр)."
        } else {
            Write-Log "Команда смены частоты выполнена, но текущая частота сейчас: $($now.Frequency) Гц." 'WARN'
        }
    } else {
        Write-Log "Смена частоты второго монитора не удалась (код $rc)." 'WARN'
    }
    $StateObject[$Phase] = $info
}

function Restore-CinemaDisplay {
    param($Info)
    if (-not $Info -or -not $Info.Changed) { return }
    $now = [CinemaDisplayNative]::GetMode([string]$Info.Device)
    if ($now -and $now.Width -eq [int]$Info.OriginalWidth -and $now.Height -eq [int]$Info.OriginalHeight -and $now.Frequency -eq [int]$Info.OriginalHz) {
        Write-Log "Второй монитор уже в исходном режиме $($now.Width)x$($now.Height) @ $($now.Frequency) Гц."
        return
    }
    $rc = [CinemaDisplayNative]::SetMode([string]$Info.Device, [int]$Info.OriginalWidth, [int]$Info.OriginalHeight, [int]$Info.OriginalHz)
    if ($rc -eq 0) {
        Start-Sleep -Milliseconds 900
        $now = [CinemaDisplayNative]::GetMode([string]$Info.Device)
        Write-Log "Второй монитор восстановлен: $($now.Width)x$($now.Height) @ $($now.Frequency) Гц (цель $($Info.OriginalHz) Гц)."
    } else {
        Write-Log "Не удалось восстановить частоту второго монитора (код $rc). Верните вручную: $($Info.OriginalHz) Гц." 'ERROR'
    }
}

# ---------------------------------------------------------------------------
# Windows Game Mode (HKCU, опционально)
# ---------------------------------------------------------------------------
$GameBarPath = 'HKCU:\SOFTWARE\Microsoft\GameBar'

function Get-RegValueInfo {
    param([string]$Path, [string]$Name)
    $item = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $item) { return @{ Exists = $false; Value = $null } }
    return @{ Exists = $true; Value = $item.$Name }
}

function Set-RegValue {
    param([string]$Path, [string]$Name, $Info)
    if ($Info.Exists) {
        Set-ItemProperty -LiteralPath $Path -Name $Name -Value $Info.Value -Type DWord
    } else {
        Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    }
}

function Enable-CinemaGameMode {
    param($StateObject, [string]$Phase)
    if (-not [bool]$cfg.EnableGameMode) { return }
    if (-not (Test-Path -LiteralPath $GameBarPath)) { New-Item -Path $GameBarPath -Force | Out-Null }
    $auto  = Get-RegValueInfo $GameBarPath 'AutoGameModeEnabled'
    $allow = Get-RegValueInfo $GameBarPath 'AllowAutoGameMode'
    $info = @{ Changed = $true; AutoExists = $auto.Exists; AutoValue = $auto.Value; AllowExists = $allow.Exists; AllowValue = $allow.Value }
    Set-ItemProperty -LiteralPath $GameBarPath -Name 'AutoGameModeEnabled' -Value 1 -Type DWord
    Set-ItemProperty -LiteralPath $GameBarPath -Name 'AllowAutoGameMode' -Value 1 -Type DWord
    $StateObject[$Phase] = $info
    Write-Log 'Windows Game Mode включён (AutoGameModeEnabled=1, AllowAutoGameMode=1).'
}

function Restore-CinemaGameMode {
    param($Info)
    if (-not $Info -or -not $Info.Changed) { return }
    if (-not (Test-Path -LiteralPath $GameBarPath)) { return }
    Set-RegValue $GameBarPath 'AutoGameModeEnabled' @{ Exists = [bool]$Info.AutoExists; Value = $Info.AutoValue }
    Set-RegValue $GameBarPath 'AllowAutoGameMode' @{ Exists = [bool]$Info.AllowExists; Value = $Info.AllowValue }
    Write-Log 'Windows Game Mode возвращён в исходное состояние.'
}

# ---------------------------------------------------------------------------
function Get-ActivePowerPlanGuid {
    try {
        $out = & powercfg.exe /getactivescheme 2>$null | Out-String
        $m = [regex]::Match($out, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
        if ($m.Success) { return $m.Value.ToLowerInvariant() }
    } catch { }
    return $null
}

function Enable-CinemaPowerPlan {
    param($StateObject, [string]$Phase)
    if (-not [bool]$cfg.EnableHighPerformancePowerPlan) { return }
    $orig = Get-ActivePowerPlanGuid
    if (-not $orig) { Write-Log 'Не удалось определить активную схему питания — пропускаю.' 'WARN'; return }
    $info = @{ Changed = $false; Original = $orig; Applied = $orig }
    if ($orig -eq $HighPerfPlanGuid) {
        Write-Log 'Схема питания «Высокая производительность» уже активна.'
        $StateObject[$Phase] = $info
        return
    }
    & powercfg.exe /setactive $HighPerfPlanGuid 2>$null | Out-Null
    $now = Get-ActivePowerPlanGuid
    if ($now -eq $HighPerfPlanGuid) {
        $info.Changed = $true; $info.Applied = $now
        Write-Log "Схема питания переключена на «Высокая производительность» (исходная: $orig)."
    } else {
        Write-Log 'Не удалось переключить схему питания — продолжаю без изменений.' 'WARN'
    }
    $StateObject[$Phase] = $info
}

function Restore-CinemaPowerPlan {
    param($Info)
    if (-not $Info -or -not $Info.Changed) { return }
    try {
        & powercfg.exe /setactive ([string]$Info.Original) 2>$null | Out-Null
        Write-Log "Схема питания восстановлена: $($Info.Original)."
    } catch {
        Write-Log "Не удалось восстановить схему питания: $($_.Exception.Message)" 'WARN'
    }
}

# ---------------------------------------------------------------------------
# Предпочтение дискретной GPU для игры (HKCU DirectX UserGpuPreferences, обратимо)
# ---------------------------------------------------------------------------
function Enable-CinemaGpuPref {
    param($StateObject, [string]$Phase)
    if (-not [bool]$cfg.PreferHighPerformanceGpu) { return }
    $exe = [string]$cfg.GameExe
    if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe)) { return }
    if (-not (Test-Path -LiteralPath $GpuPrefsPath)) { New-Item -Path $GpuPrefsPath -Force | Out-Null }
    $orig = Get-RegValueInfo $GpuPrefsPath $exe
    $info = @{ Changed = $true; Name = $exe; Exists = [bool]$orig.Exists; Value = $orig.Value }
    Set-ItemProperty -LiteralPath $GpuPrefsPath -Name $exe -Value 'GpuPreference=2;' -Type String
    $StateObject[$Phase] = $info
    Write-Log "Для $exe выбрана дискретная видеокарта (GpuPreference=2; обратимо)."
}

function Restore-CinemaGpuPref {
    param($Info)
    if (-not $Info -or -not [bool]$Info.Changed) { return }
    if (-not (Test-Path -LiteralPath $GpuPrefsPath)) { return }
    if ([bool]$Info.Exists) {
        Set-ItemProperty -LiteralPath $GpuPrefsPath -Name ([string]$Info.Name) -Value ([string]$Info.Value) -Type String
    } else {
        Remove-ItemProperty -LiteralPath $GpuPrefsPath -Name ([string]$Info.Name) -ErrorAction SilentlyContinue
    }
    Write-Log 'Предпочтение GPU для игры возвращено в исходное состояние.'
}

function Get-GameProcessList {
    $name = [string]$cfg.GameProcess
    if (-not [string]::IsNullOrWhiteSpace($name)) {
        if ($name -match '\.exe$') { $name = [System.IO.Path]::GetFileNameWithoutExtension($name) }
        return @($name.Trim())
    }
    return @()
}

function Get-GameProcesses {
    $names = Get-GameProcessList
    if ($names.Count -eq 0) { return @() }
    return @(Get-Process -Name $names -ErrorAction SilentlyContinue)
}

# ---------------------------------------------------------------------------
# Универсальное отключение фоновых процессов, нагружающих видеокодировщик
# (определяются по счётчику GPU Engine videoencode, без списков названий)
# ---------------------------------------------------------------------------
$script:CriticalProcessNames = @(
    'system', 'idle', 'registry', 'memory compression', 'smss', 'csrss', 'wininit', 'services',
    'lsass', 'winlogon', 'dwm', 'explorer', 'sihost', 'taskhostw', 'fontdrvhost', 'audiodg',
    'svchost', 'spoolsv', 'searchindexer', 'securityhealthservice', 'msmpeng', 'nissrv',
    'applicationframehost', 'startmenuexperiencehost', 'searchhost', 'shellexperiencehost',
    'textinputhost', 'runtimebroker', 'ctfmon', 'lockapp', 'powershell', 'pwsh', 'conhost',
    'cmd', 'windowsterminal', 'openconsole', 'gamecinema'
)

function Get-GpuEncodeSample {
    $result = @()
    try {
        $sample = Get-Counter -Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop
        foreach ($c in @($sample.CounterSamples)) {
            $inst = [string]$c.InstanceName
            if ($inst -match '^pid_(\d+)_.*engtype_VideoEncode$') {
                $result += @{ Pid = [int]$Matches[1]; Value = [double]$c.CookedValue }
            }
        }
    } catch { }
    return @($result)
}

function Get-ProcessMeta {
    param([int]$ProcessId)
    try {
        return Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $ProcessId) -ErrorAction SilentlyContinue | Select-Object -First 1
    } catch { return $null }
}

function Get-ServiceExecutableNames {
    $names = @()
    try {
        foreach ($s in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)) {
            $pn = [string]$s.PathName
            if ($pn -match '^\s*"([^"]+)"') { $names += ([System.IO.Path]::GetFileNameWithoutExtension($Matches[1])).ToLowerInvariant() }
            elseif ($pn -match '^\s*(\S+\.exe)') { $names += ([System.IO.Path]::GetFileNameWithoutExtension($Matches[1])).ToLowerInvariant() }
        }
    } catch { }
    return @($names | Select-Object -Unique)
}

function Get-OwnProcessIds {
    $ids = @($PID)
    try {
        $cur = [int]$PID
        for ($i = 0; $i -lt 6; $i++) {
            $m = Get-ProcessMeta $cur
            if (-not $m) { break }
            $parent = [int]$m.ParentProcessId
            if ($parent -le 4 -or ($ids -contains $parent)) { break }
            $ids += $parent; $cur = $parent
        }
    } catch { }
    return @($ids)
}

function Resolve-RecorderOwner {
    param([int]$ProcessId, [hashtable]$MetaCache, [string[]]$ServiceExeNames, [int[]]$ExcludedIds)
    $meta = $MetaCache[$ProcessId]
    if (-not $meta) { return $null }
    $curId = $ProcessId
    $curMeta = $meta
    for ($level = 0; $level -lt 6; $level++) {
        $curExe = [string]$curMeta.ExecutablePath
        if ([string]::IsNullOrWhiteSpace($curExe)) { break }
        if ($curExe.StartsWith($env:SystemRoot, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        $parentId = [int]$curMeta.ParentProcessId
        if ($parentId -le 4) { break }
        if ($ExcludedIds -contains $parentId) { break }
        $pm = $MetaCache[$parentId]
        if (-not $pm) { break }
        $pname = ([string]$pm.Name).ToLowerInvariant()
        if ($script:CriticalProcessNames -contains $pname) { break }
        $pExe = [string]$pm.ExecutablePath
        if ([string]::IsNullOrWhiteSpace($pExe)) { break }
        if ($pExe.StartsWith($env:SystemRoot, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        $pBase = [System.IO.Path]::GetFileNameWithoutExtension($pExe).ToLowerInvariant()
        if ($ServiceExeNames -contains $pBase) { break }
        $curId = $parentId
        $curMeta = $pm
    }
    $exe = [string]$curMeta.ExecutablePath
    if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe)) { return $null }
    return @{
        Pid = $curId; Name = [System.IO.Path]::GetFileNameWithoutExtension($exe); ProcessName = [string]$curMeta.Name;
        ExePath = $exe; WorkingDirectory = (Split-Path -Parent $exe)
    }
}

function Get-EncoderProcessCandidates {
    $threshold = 1.0
    if ($null -ne $cfg.RecorderEncodeThresholdPercent) { $threshold = [double]$cfg.RecorderEncodeThresholdPercent }
    $samples = 2
    if ($null -ne $cfg.EncoderSampleCount -and [int]$cfg.EncoderSampleCount -gt 0) { $samples = [int]$cfg.EncoderSampleCount }
    $delayMs = 700
    if ($null -ne $cfg.EncoderSampleDelayMs -and [int]$cfg.EncoderSampleDelayMs -ge 0) { $delayMs = [int]$cfg.EncoderSampleDelayMs }

    $usage = @{}
    for ($i = 0; $i -lt $samples; $i++) {
        if ($i -gt 0 -and $delayMs -gt 0) { Start-Sleep -Milliseconds $delayMs }
        foreach ($row in @(Get-GpuEncodeSample)) {
            $pid0 = [int]$row.Pid
            if (-not $usage.ContainsKey($pid0)) { $usage[$pid0] = @() }
            $usage[$pid0] += [double]$row.Value
        }
    }
    if ($usage.Count -eq 0) { return @() }

    $active = @()
    foreach ($pid0 in $usage.Keys) {
        $values = @($usage[$pid0])
        $avg = ($values | Measure-Object -Average).Average
        if ([double]$avg -ge $threshold) { $active += @{ Pid = [int]$pid0; Avg = [double]$avg } }
    }
    if ($active.Count -eq 0) { return @() }

    $ownIds = @(Get-OwnProcessIds)
    $gameIds = @(Get-GameProcesses | ForEach-Object { [int]$_.Id })
    $excludedIds = @($ownIds + $gameIds)
    $serviceExes = @(Get-ServiceExecutableNames)
    $metaCache = @{}
    foreach ($a in $active) {
        if (-not $metaCache.ContainsKey([int]$a.Pid)) { $metaCache[[int]$a.Pid] = Get-ProcessMeta ([int]$a.Pid) }
        $m = $metaCache[[int]$a.Pid]
        if ($m) {
            $parentId = [int]$m.ParentProcessId
            if ($parentId -gt 4 -and -not $metaCache.ContainsKey($parentId)) { $metaCache[$parentId] = Get-ProcessMeta $parentId }
        }
    }

    $excludedNames = @()
    if ($null -ne $cfg.RecorderExclusions) { $excludedNames = @($cfg.RecorderExclusions | ForEach-Object { ([string]$_).ToLowerInvariant() }) }

    $owners = @()
    $seenIds = @{}
    foreach ($a in $active) {
        $pid0 = [int]$a.Pid
        $m = $metaCache[$pid0]
        if (-not $m) { continue }
        $name = ([string]$m.Name).ToLowerInvariant()
        if ($script:CriticalProcessNames -contains $name) { continue }
        if ($excludedIds -contains $pid0) { continue }
        $exe = [string]$m.ExecutablePath
        if ([string]::IsNullOrWhiteSpace($exe)) { continue }
        if ($exe.StartsWith($env:SystemRoot, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $base = [System.IO.Path]::GetFileNameWithoutExtension($exe).ToLowerInvariant()
        if ($excludedNames -contains $base -or $excludedNames -contains $name) { continue }
        $owner = Resolve-RecorderOwner -ProcessId $pid0 -MetaCache $metaCache -ServiceExeNames $serviceExes -ExcludedIds $excludedIds
        if (-not $owner) { continue }
        $ownerName = ([string]$owner.ProcessName).ToLowerInvariant()
        if ($excludedNames -contains $ownerName.ToLowerInvariant() -or $excludedNames -contains $owner.Name.ToLowerInvariant()) { continue }
        if ($seenIds.ContainsKey([int]$owner.Pid)) { continue }
        $seenIds[[int]$owner.Pid] = $true
        $owner['EncodePid'] = $pid0
        $owner['EncodePercent'] = [Math]::Round([double]$a.Avg, 1)
        $owners += $owner
    }
    return @($owners)
}

function Enable-CinemaRecorders {
    param($StateObject, [string]$Phase)
    $info = @{ Enabled = [bool]$cfg.CloseRecorders; WasRunning = $false; Count = 0; Items = @() }
    if (-not [bool]$cfg.CloseRecorders) {
        Write-Log 'Отключение фоновых рекордеров выключено в настройках.'
        $StateObject[$Phase] = $info
        return
    }
    $owners = @(Get-EncoderProcessCandidates)
    $items = @()
    foreach ($o in $owners) {
        $items += @{
            Id = [string]$o.ExePath; Name = [string]$o.Name; ProcessName = [string]$o.ProcessName;
            ExePath = [string]$o.ExePath; WorkingDirectory = [string]$o.WorkingDirectory;
            EncodePercent = [double]$o.EncodePercent; WasRunning = $true
        }
    }
    $info.WasRunning = ($items.Count -gt 0)
    $info.Count = $items.Count
    if ($items.Count -eq 0) {
        Write-Log 'Фоновых процессов с нагрузкой видеокодировщика не найдено.'
        $StateObject[$Phase] = $info
        return
    }
    Write-Log ("Обнаружены фоновые процессы, нагружающие видеокодировщик: {0}. Закрываю их на время режима." -f (($items | ForEach-Object { "$($_.Name) ($($_.EncodePercent)%)" }) -join ', '))
    foreach ($o in $owners) {
        try {
            $p = Get-Process -Id ([int]$o.Pid) -ErrorAction SilentlyContinue
            if ($p) { try { [void]$p.CloseMainWindow() } catch { } }
        } catch { }
    }
    Start-Sleep -Milliseconds 900
    $toKill = @()
    foreach ($o in $owners) { $toKill += [int]$o.Pid; if ($o.EncodePid) { $toKill += [int]$o.EncodePid } }
    foreach ($k in @($toKill | Select-Object -Unique)) {
        try {
            $p = Get-Process -Id $k -ErrorAction SilentlyContinue
            if ($p) { Stop-Process -Id $k -Force -ErrorAction Stop }
        } catch {
            Write-Log ("Не удалось закрыть процесс PID {0}: {1}" -f $k, $_.Exception.Message) 'WARN'
        }
    }
    Start-Sleep -Milliseconds 600
    Write-Log "Фоновые рекордеры закрыты: $($items.Count). При откате будут перезапущены только те, что были активны."
    $StateObject[$Phase] = $info
}

function Restore-CinemaRecorders {
    param($Info)
    if (-not $Info -or -not $Info.WasRunning) { return }
    $items = @($Info.Items)
    if ($items.Count -eq 0) { return }
    foreach ($item in $items) {
        $exe = [string]$item.ExePath
        if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe)) { continue }
        $already = @(Get-Process -Name ([string]$item.ProcessName) -ErrorAction SilentlyContinue)
        if ($already.Count -gt 0) { Write-Log ("Процесс {0} уже запущен — повторно не запускаю." -f $item.Name); continue }
        try {
            $wd = [string]$item.WorkingDirectory
            if (-not [string]::IsNullOrWhiteSpace($wd) -and (Test-Path -LiteralPath $wd)) {
                Start-Process -FilePath $exe -WorkingDirectory $wd | Out-Null
            } else {
                Start-Process -FilePath $exe | Out-Null
            }
            Write-Log ("Перезапущен фоновый процесс: {0}" -f $exe)
        } catch {
            Write-Log ("Не удалось перезапустить {0}: {1}" -f $exe, $_.Exception.Message) 'WARN'
        }
    }
}

function Test-CinemaDisplay {
    $dev = Get-SecondDisplayDevice
    if (-not $dev) { Write-Host 'Второй монитор не найден.'; return }
    $m = [CinemaDisplayNative]::GetMode($dev)
    if (-not $m) { Write-Host "Не удалось прочитать режим $dev."; return }
    $hz = [int](Get-EffectiveSettings).SecondMonitorHz
    $freqs = [CinemaDisplayNative]::GetFrequencies($dev, $m.Width, $m.Height)
    $supports = [CinemaDisplayNative]::Supports($dev, $m.Width, $m.Height, $hz)
    Write-Host ("Устройство: {0}; текущий режим: {1}x{2} @ {3} Гц; целевой {4} Гц поддерживается: {5}; доступные частоты для этого разрешения: {6}." -f $dev, $m.Width, $m.Height, $m.Frequency, $hz, $supports, ($freqs -join ', '))
}

function Show-CinemaStatus {
    $st = Load-State
    $la = ($st.Launch -and [bool]$st.Launch.Active)
    $to = ($st.Toggle -and [bool]$st.Toggle.Active)
    $eff = Get-EffectiveSettings
    $dev = Get-SecondDisplayDevice
    $m = if ($dev) { [CinemaDisplayNative]::GetMode($dev) } else { $null }
    $game = @(Get-GameProcesses)
    $auto = Get-RegValueInfo $GameBarPath 'AutoGameModeEnabled'
    $allow = Get-RegValueInfo $GameBarPath 'AllowAutoGameMode'
    Write-Host '=== Game Cinema: статус ==='
    Write-Host ("Игра: {0}; процесс: {1}; .exe: {2}" -f $cfg.GameName, $cfg.GameProcess, $cfg.GameExe)
    Write-Host ("Режим запуска активен: {0}; режим на лету активен: {1}" -f $la, $to)
    Write-Host ("Игра запущена: {0}" -f ($game.Count -gt 0))
    if ($dev -and $m) { Write-Host ("Второй монитор: {0} — {1}x{2} @ {3} Гц (цель режима: {4} Гц)" -f $dev, $m.Width, $m.Height, $m.Frequency, [int]$eff.SecondMonitorHz) }
    else { Write-Host 'Второй монитор: не найден' }
    Write-Host ("Game Mode: AutoGameModeEnabled={0}; AllowAutoGameMode={1} (включать в режиме: {2})" -f $auto.Value, $allow.Value, [bool]$cfg.EnableGameMode)
    Write-Host ("Активная схема питания: {0}" -f (Get-ActivePowerPlanGuid))
    $vramTargetText = if ([int]$eff.MaxUsedVideoMemoryMb -gt 0) { [string][int]$eff.MaxUsedVideoMemoryMb } else { 'не задаётся (мало VRAM)' }
    $freeTargetText = if ([int]$eff.TargetFreeVideoMemoryMb -gt 0) { [string][int]$eff.TargetFreeVideoMemoryMb } else { 'не задаётся' }
    Write-Host ("Рекомендация для настроек игры: FPS={0}; VRAM={1} МБ; свободный остаток={2} МБ; второй монитор={3} Гц" -f $eff.FpsLimit, $vramTargetText, $freeTargetText, [int]$eff.SecondMonitorHz)
    Write-Host ("Фоновые рекордеры: отключать={0}; порог видео кодировщика={1}%; файлы игры не изменяются." -f [bool]$cfg.CloseRecorders, [double]$cfg.RecorderEncodeThresholdPercent)
    if ($la -or $to) { Write-Host ("Лог: {0}" -f $LogFile) }
}

function Restore-CinemaLaunch {
    $st = Load-State
    if (-not $st.Launch) { return }
    if ([bool]$st.Launch.Active) {
        $game = @(Get-GameProcesses)
        if ($game.Count -gt 0) { throw 'Игра ещё запущена: откат режима запуска выполняется после выхода из игры.' }
        if ($st.Launch.Display) { Restore-CinemaDisplay $st.Launch.Display }
        if ($st.Launch.GameMode) { Restore-CinemaGameMode $st.Launch.GameMode }
        if ($st.Launch.PowerPlan) { Restore-CinemaPowerPlan $st.Launch.PowerPlan }
        if ($st.Launch.GpuPref) { Restore-CinemaGpuPref $st.Launch.GpuPref }
        if ($st.Launch.Recorders) { Restore-CinemaRecorders $st.Launch.Recorders }
        Write-Log 'Режим кино (запуск): состояние восстановлено.'
    }
    $st = Load-State
    $st.Launch = $null
    Save-State $st
}

function Start-CinemaLaunch {
    $st = Load-State
    $game = @(Get-GameProcesses)
    if ($game.Count -gt 0) { throw 'Игра уже запущена. Закройте игру (или используйте Toggle для режима на лету).' }
    if ([string]::IsNullOrWhiteSpace([string]$cfg.GameProcess)) { throw 'Не выбран процесс игры. Выберите игру в окне приложения или укажите GameProcess в настройках.' }
    if ($st.Launch -and [bool]$st.Launch.Active) {
        Write-Log 'Найден незавершённый режим запуска — сначала откатываю его.' 'WARN'
        Restore-CinemaLaunch
        $st = Load-State
    }
    if ($st.Toggle -and [bool]$st.Toggle.Active) {
        Write-Log 'Активен режим на лету — выключаю его перед полным запуском режима кино.' 'WARN'
        Disable-CinemaToggleState
        $st = Load-State
    }
    $st.Launch = @{
        Active = $true; StartedAt = (Get-Date).ToString('o'); Display = $null; GameMode = $null;
        PowerPlan = $null; GpuPref = $null; Recorders = $null; MovieUrl = $MovieUrl;
        GameName = [string]$cfg.GameName; GameProcess = [string]$cfg.GameProcess; GameExe = [string]$cfg.GameExe
    }
    Save-State $st
    $keepActive = $false
    try {
        Enable-CinemaDisplay $st.Launch 'Display'; Save-State $st
        Enable-CinemaGameMode $st.Launch 'GameMode'; Save-State $st
        Enable-CinemaPowerPlan $st.Launch 'PowerPlan'; Save-State $st
        Enable-CinemaGpuPref $st.Launch 'GpuPref'; Save-State $st
        Enable-CinemaRecorders $st.Launch 'Recorders'; Save-State $st

        $url = if (-not [string]::IsNullOrWhiteSpace($MovieUrl)) { $MovieUrl } else { [string]$cfg.MovieUrl }
        if ([bool]$cfg.StartBrowserWithMovie -and -not [string]::IsNullOrWhiteSpace($url)) {
            $browser = [string]$cfg.BrowserPath
            if (-not [string]::IsNullOrWhiteSpace($browser) -and (Test-Path -LiteralPath $browser)) {
                $pargs = [string]$cfg.BrowserArguments
                if ([string]::IsNullOrWhiteSpace($pargs)) { $pargs = '{url}' }
                if ($pargs -match '\{url\}') { $pargs = $pargs -replace '\{url\}', [regex]::Escape($url) } else { $pargs = ($pargs + ' ' + $url).Trim() }
                $pargs = $pargs -replace '\\', ''
                Start-Process -FilePath $browser -ArgumentList $pargs | Out-Null
                Write-Log "Браузер запущен с адресом: $url"
            } else {
                Start-Process $url | Out-Null
                Write-Log "Фильм открыт в браузере по умолчанию: $url"
            }
        } else {
            Write-Log 'Браузер не запускается автоматически. Откройте фильм вручную, лишние вкладки лучше закрыть.'
        }

        if ($NoWait) {
            $keepActive = $true
            Write-Log 'Изменения применены (режим -NoWait). Запустите игру вручную; после выхода из игры нажмите «Откат».'
            return
        }

        if (-not [string]::IsNullOrWhiteSpace([string]$cfg.GameUri)) {
            Write-Log "Запускаю игру через URI: $($cfg.GameUri)"
            Start-Process -FilePath ([string]$cfg.GameUri)
        } elseif (-not [string]::IsNullOrWhiteSpace([string]$cfg.GameExe) -and (Test-Path -LiteralPath ([string]$cfg.GameExe))) {
            $wd = Split-Path -Parent ([string]$cfg.GameExe)
            $gameArgs = [string]$cfg.GameArgs
            Write-Log "Запускаю игру: $($cfg.GameExe) $gameArgs"
            if ([string]::IsNullOrWhiteSpace($gameArgs)) {
                Start-Process -FilePath ([string]$cfg.GameExe) -WorkingDirectory $wd | Out-Null
            } else {
                Start-Process -FilePath ([string]$cfg.GameExe) -ArgumentList $gameArgs -WorkingDirectory $wd | Out-Null
            }
        } else {
            throw 'Не указан способ запуска игры: выберите .exe или укажите GameUri в настройках.'
        }

        $timeout = if ($TimeoutSec -gt 0) { $TimeoutSec } else { [int]$cfg.WaitGameTimeoutSec }
        $deadline = (Get-Date).AddSeconds($timeout)
        $seen = $false
        while ((Get-Date) -lt $deadline) {
            if (@(Get-GameProcesses).Count -gt 0) { $seen = $true; break }
            Start-Sleep -Milliseconds 1500
        }
        if (-not $seen) { throw "Процесс игры ($([string]$cfg.GameProcess)) не появился за $timeout с — откатываю изменения." }
        Write-Log "Игра «$($cfg.GameName)» запущена. Жду завершения игры (не закрывайте это окно; Ctrl+C тоже выполнит откат)..."
        $absentSince = $null
        while ($true) {
            $p = @(Get-GameProcesses)
            if ($p.Count -gt 0) { $absentSince = $null }
            else {
                if (-not $absentSince) { $absentSince = Get-Date; Write-Log 'Игра закрывается, жду полного выхода процессов...' }
                elseif (((Get-Date) - $absentSince).TotalSeconds -ge 15) { break }
            }
            Start-Sleep -Seconds 1
        }
        Write-Log 'Игра завершена.'
    } finally {
        if (-not $keepActive) {
            try { Restore-CinemaLaunch } catch { Write-Log "Ошибка отката режима запуска: $($_.Exception.Message)" 'ERROR' }
        }
    }
}

function Disable-CinemaToggleState {
    $st = Load-State
    if (-not $st.Toggle) { return }
    $t = $st.Toggle
    if ($t.Display) { Restore-CinemaDisplay $t.Display; $st = Load-State; $st.Toggle.Display = $t.Display; Save-State $st }
    if ($t.GameMode) { Restore-CinemaGameMode $t.GameMode; $st = Load-State; $st.Toggle.GameMode = $t.GameMode; Save-State $st }
    if ($t.PowerPlan) { Restore-CinemaPowerPlan $t.PowerPlan; $st = Load-State; $st.Toggle.PowerPlan = $t.PowerPlan; Save-State $st }
    if ($t.Recorders) { Restore-CinemaRecorders $t.Recorders; $st = Load-State; $st.Toggle.Recorders = $t.Recorders; Save-State $st }
    $st = Load-State
    $st.Toggle = $null
    Save-State $st
    Write-Log 'Режим кино (на лету) ВЫКЛЮЧЕН: частота, Game Mode, схема питания и фоновые рекордеры возвращены.'
}

function Enable-CinemaToggle {
    $st = Load-State
    if ($st.Launch -and [bool]$st.Launch.Active) { throw 'Активен режим запуска: переключение на лету в этой сессии недоступно. Закройте игру — откат выполнится автоматически.' }
    if ([string]::IsNullOrWhiteSpace([string]$cfg.GameProcess)) { throw 'Не выбран процесс игры. Выберите игру в окне приложения или укажите GameProcess в настройках.' }
    $st.Toggle = @{ Active = $true; StartedAt = (Get-Date).ToString('o'); Display = $null; GameMode = $null; PowerPlan = $null; Recorders = $null }
    Save-State $st
    try {
        Enable-CinemaDisplay $st.Toggle 'Display'; Save-State $st
        Enable-CinemaGameMode $st.Toggle 'GameMode'; Save-State $st
        Enable-CinemaPowerPlan $st.Toggle 'PowerPlan'; Save-State $st
        Enable-CinemaRecorders $st.Toggle 'Recorders'; Save-State $st
        Write-Log 'Режим кино (на лету) ВКЛЮЧЁН: окружение обновлено; файлы и процессы игры не изменяются. Закройте лишние вкладки браузера вручную.'
    } catch {
        Write-Log "Ошибка включения режима на лету: $($_.Exception.Message). Откатываю применённое." 'ERROR'
        try { Disable-CinemaToggleState } catch { Write-Log "Ошибка отката: $($_.Exception.Message)" 'ERROR' }
        throw
    }
}

function Invoke-CinemaToggle {
    $st = Load-State
    if ($st.Toggle -and [bool]$st.Toggle.Active) { Disable-CinemaToggleState; return }
    Enable-CinemaToggle
}

function Invoke-CinemaRestore {
    $st = Load-State
    if ($st.Launch) { Restore-CinemaLaunch }
    $st = Load-State
    if ($st.Toggle -and [bool]$st.Toggle.Active) { Disable-CinemaToggleState }
    Write-Log 'Команда отката выполнена.'
}

try {
    switch ($Action) {
        'Launch'      { Start-CinemaLaunch }
        'Toggle'      { Invoke-CinemaToggle }
        'Restore'     { Invoke-CinemaRestore }
        'Status'      { Show-CinemaStatus }
        'TestDisplay' { Test-CinemaDisplay }
        'RecordersJson' {
            $items = @(Get-EncoderProcessCandidates | ForEach-Object { @{ Name = [string]$_.Name; ProcessName = [string]$_.ProcessName; ExePath = [string]$_.ExePath; EncodePercent = [double]$_.EncodePercent } })
            [Console]::Out.WriteLine((@{ Enabled = [bool]$cfg.CloseRecorders; Threshold = [double]$cfg.RecorderEncodeThresholdPercent; Items = $items } | ConvertTo-Json -Depth 6 -Compress))
        }
        'PlanJson' {
            $hw = Get-SystemHardwareInfo
            $plan = Get-AutoPlan
            $eff = Get-EffectiveSettings
            $canLaunch = (-not [string]::IsNullOrWhiteSpace([string]$cfg.GameUri)) -or ((-not [string]::IsNullOrWhiteSpace([string]$cfg.GameExe)) -and (Test-Path -LiteralPath ([string]$cfg.GameExe)))
            $out = @{
                Config = @{
                    AutoTune = [bool]$cfg.AutoTune; GameName = [string]$cfg.GameName; GameProcess = [string]$cfg.GameProcess;
                    GameExe = [string]$cfg.GameExe; GameUri = [string]$cfg.GameUri;
                    CloseRecorders = [bool]$cfg.CloseRecorders; EnableGameMode = [bool]$cfg.EnableGameMode;
                    EnableHighPerformancePowerPlan = [bool]$cfg.EnableHighPerformancePowerPlan; PreferHighPerformanceGpu = [bool]$cfg.PreferHighPerformanceGpu;
                    StartBrowserWithMovie = [bool]$cfg.StartBrowserWithMovie; SecondMonitorHz = [int]$cfg.SecondMonitorHz;
                    FpsLimit = [double]$cfg.FpsLimit; MaxUsedVideoMemoryMb = [int]$cfg.MaxUsedVideoMemoryMb; TargetFreeVideoMemoryMb = [int]$cfg.TargetFreeVideoMemoryMb
                };
                GameFilesModified = $false;
                CanLaunch = [bool]$canLaunch;
                Hardware = $hw; AutoPlan = $plan; Effective = $eff;
                GameProcesses = @(Get-GameProcessList); GameRunning = (@(Get-GameProcesses).Count -gt 0);
                SecondDisplayDevice = [string]$cfg.SecondMonitorDevice
            }
            [Console]::Out.WriteLine(($out | ConvertTo-Json -Depth 8 -Compress))
        }
    }
    exit 0
} catch {
    Write-Log $_.Exception.Message 'ERROR'
    exit 1
}
