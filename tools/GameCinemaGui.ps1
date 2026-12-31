#requires -Version 5.1
<#
    Game Cinema — универсальное графическое окно управления.
    Запуск: GameCinema.exe (или GAME-CINEMA.cmd).
    Выбор игры, автоподбор профиля под железо, запуск в режиме кино и переключение на лету.
    Параметр -SelfTest: собрать интерфейс, обновить статусы и выйти без показа окна.
#>
param(
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$ConfigPath  = Join-Path $ProjectRoot 'config.json'
$StateFile   = Join-Path (Join-Path $ProjectRoot 'state') 'state.json'
$LogFile     = Join-Path (Join-Path $ProjectRoot 'logs') 'cinema.log'
$CoreScript  = Join-Path $PSScriptRoot 'GameCinema.ps1'
$MeasureCmd  = Join-Path $ProjectRoot 'MEASURE-CINEMA.cmd'
$PSExe       = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

Add-Type -ReferencedAssemblies @('System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll') -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class DisplayModeInfo {
    public int Width;
    public int Height;
    public int Frequency;
    public int BitsPerPel;
}

public static class CinemaGuiNative {
    private const int ENUM_CURRENT_SETTINGS = -1;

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
}

public static class GuiDraw {
    public static GraphicsPath RoundedRect(RectangleF r, float radius) {
        GraphicsPath path = new GraphicsPath();
        float d = radius * 2f;
        if (d > r.Width) d = r.Width;
        if (d > r.Height) d = r.Height;
        if (d < 1f) d = 1f;
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    public static void FillRounded(Graphics g, RectangleF r, float radius, Color fill, Color border) {
        using (GraphicsPath path = RoundedRect(r, radius)) {
            using (SolidBrush br = new SolidBrush(fill)) { g.FillPath(br, path); }
            if (border.A > 0) {
                using (Pen pen = new Pen(border, 1f)) { g.DrawPath(pen, path); }
            }
        }
    }
}

public class RoundedPanel : Panel {
    private Color fillColor = Color.FromArgb(25, 31, 44);
    private Color borderColor = Color.FromArgb(48, 58, 78);
    private int cornerRadius = 14;

    public Color FillColor {
        get { return fillColor; }
        set { fillColor = value; Invalidate(); }
    }
    public Color BorderColor {
        get { return borderColor; }
        set { borderColor = value; Invalidate(); }
    }
    public int CornerRadius {
        get { return cornerRadius; }
        set { cornerRadius = value; Invalidate(); }
    }

    public RoundedPanel() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        UpdateStyles();
    }

    public void SetColors(Color fill, Color border) {
        fillColor = fill;
        borderColor = border;
        Invalidate();
    }

    protected override void OnPaintBackground(PaintEventArgs e) { }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color parentBg = (this.Parent != null) ? this.Parent.BackColor : this.BackColor;
        using (SolidBrush b = new SolidBrush(parentBg)) { g.FillRectangle(b, ClientRectangle); }
        RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        GuiDraw.FillRounded(g, r, Math.Min((float)cornerRadius, Height / 2f), fillColor, borderColor);
    }
}

public class StatusBadge : Control {
    private Color fillColor = Color.FromArgb(32, 40, 56);
    private Color borderColor = Color.FromArgb(48, 58, 78);
    private Color textColor = Color.FromArgb(235, 240, 248);
    private int radius = 19;

    public Color FillColor { get { return fillColor; } set { fillColor = value; Invalidate(); } }
    public Color BorderColor { get { return borderColor; } set { borderColor = value; Invalidate(); } }
    public Color TextColor { get { return textColor; } set { textColor = value; Invalidate(); } }
    public int Radius { get { return radius; } set { radius = value; Invalidate(); } }

    public StatusBadge() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        UpdateStyles();
    }

    public void SetStyle(Color fill, Color border, Color text) {
        fillColor = fill; borderColor = border; textColor = text;
        Invalidate();
    }

    protected override void OnPaintBackground(PaintEventArgs e) { }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color parentBg = (this.Parent != null) ? this.Parent.BackColor : Color.FromArgb(15, 18, 26);
        using (SolidBrush b = new SolidBrush(parentBg)) { g.FillRectangle(b, ClientRectangle); }
        RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        GuiDraw.FillRounded(g, r, Math.Min((float)radius, Height / 2f), fillColor, borderColor);
        Rectangle tr = new Rectangle(0, 0, Width, Height);
        TextRenderer.DrawText(g, Text, Font, tr, textColor,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }
}

public class RoundButton : Button {
    private Color normalColor = Color.FromArgb(31, 111, 235);
    private Color hoverColor = Color.FromArgb(56, 134, 245);
    private Color pressedColor = Color.FromArgb(24, 88, 190);
    private Color disabledColor = Color.FromArgb(32, 40, 56);
    private Color borderColor = Color.FromArgb(0, 0, 0, 0);
    private int cornerRadius = 12;
    private bool hovering = false;
    private bool pressing = false;

    public Color NormalColor { get { return normalColor; } set { normalColor = value; Invalidate(); } }
    public Color HoverColor { get { return hoverColor; } set { hoverColor = value; Invalidate(); } }
    public Color PressedColor { get { return pressedColor; } set { pressedColor = value; Invalidate(); } }
    public Color DisabledColor { get { return disabledColor; } set { disabledColor = value; Invalidate(); } }
    public Color BorderColor { get { return borderColor; } set { borderColor = value; Invalidate(); } }
    public int CornerRadius { get { return cornerRadius; } set { cornerRadius = value; Invalidate(); } }

    public RoundButton() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        UseVisualStyleBackColor = false;
        Cursor = Cursors.Hand;
        Font = new Font("Segoe UI Semibold", 11f);
        ForeColor = Color.White;
        UpdateStyles();
    }

    protected override void OnPaintBackground(PaintEventArgs e) { }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color parentBg = (this.Parent != null) ? this.Parent.BackColor : Color.FromArgb(15, 18, 26);
        using (SolidBrush b = new SolidBrush(parentBg)) { g.FillRectangle(b, ClientRectangle); }
        Color fill;
        if (!Enabled) fill = disabledColor;
        else if (pressing) fill = pressedColor;
        else if (hovering) fill = hoverColor;
        else fill = normalColor;
        RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        GuiDraw.FillRounded(g, r, cornerRadius, fill, borderColor);
        Color tc = Enabled ? ForeColor : Color.FromArgb(112, 126, 148);
        Rectangle tr = new Rectangle(10, 0, Width - 20, Height);
        TextRenderer.DrawText(g, Text, Font, tr, tc,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
            TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
    }

    protected override void OnMouseEnter(EventArgs e) { hovering = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hovering = false; pressing = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs mevent) { pressing = true; Invalidate(); base.OnMouseDown(mevent); }
    protected override void OnMouseUp(MouseEventArgs mevent) { pressing = false; Invalidate(); base.OnMouseUp(mevent); }
    protected override void OnEnabledChanged(EventArgs e) { hovering = false; pressing = false; Invalidate(); base.OnEnabledChanged(e); }
}

public class StatusCard : Control {
    private string caption = "";
    private string value = "";
    private string detail = "";
    private Color accentColor = Color.FromArgb(76, 201, 240);
    private Color detailColor = Color.FromArgb(150, 166, 188);
    private Color fillColor = Color.FromArgb(25, 31, 44);
    private Color borderColor = Color.FromArgb(48, 58, 78);
    private Color valueColor = Color.FromArgb(235, 240, 248);
    private readonly Font fCaption = new Font("Segoe UI Semibold", 8.5f);
    private readonly Font fValue = new Font("Segoe UI Semibold", 14.5f);
    private readonly Font fDetail = new Font("Segoe UI", 8.8f);

    public string ValueText { get { return value; } }
    public string DetailText { get { return detail; } }
    public string CaptionText { get { return caption; } }
    public StatusCard() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        UpdateStyles();
    }

    public void SetCard(string cap, string val, string det, Color accent, Color detColor, Color fill, Color border) {
        caption = cap; value = val; detail = det;
        accentColor = accent; detailColor = detColor; fillColor = fill; borderColor = border;
        Invalidate();
    }

    protected override void OnPaintBackground(PaintEventArgs e) { }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color parentBg = (this.Parent != null) ? this.Parent.BackColor : Color.FromArgb(15, 18, 26);
        using (SolidBrush b = new SolidBrush(parentBg)) { g.FillRectangle(b, ClientRectangle); }
        RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        GuiDraw.FillRounded(g, r, 14f, fillColor, borderColor);
        using (GraphicsPath pill = GuiDraw.RoundedRect(new RectangleF(17f, 15f, 3.5f, 19f), 1.7f)) {
            using (SolidBrush ab = new SolidBrush(accentColor)) { g.FillPath(ab, pill); }
        }
        Rectangle capRect = new Rectangle(28, 12, Width - 44, 20);
        TextRenderer.DrawText(g, caption, fCaption, capRect, Color.FromArgb(150, 166, 188),
            TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        Rectangle valRect = new Rectangle(17, 34, Width - 34, 34);
        TextRenderer.DrawText(g, value, fValue, valRect, valueColor,
            TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        Rectangle detRect = new Rectangle(17, 73, Width - 34, Height - 78);
        TextRenderer.DrawText(g, detail, fDetail, detRect, detailColor,
            TextFormatFlags.Left | TextFormatFlags.Top | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
    }

    protected override void Dispose(bool disposing) {
        if (disposing) { fCaption.Dispose(); fValue.Dispose(); fDetail.Dispose(); }
        base.Dispose(disposing);
    }
}
'@
# ---------------------------------------------------------------------------
# Цвета и шрифты
# ---------------------------------------------------------------------------
$clrBg       = [System.Drawing.Color]::FromArgb(15, 18, 26)
$clrCard     = [System.Drawing.Color]::FromArgb(25, 31, 44)
$clrCard2    = [System.Drawing.Color]::FromArgb(32, 40, 56)
$clrBorder   = [System.Drawing.Color]::FromArgb(48, 58, 78)
$clrText     = [System.Drawing.Color]::FromArgb(235, 240, 248)
$clrMuted    = [System.Drawing.Color]::FromArgb(150, 166, 188)
$clrAccent   = [System.Drawing.Color]::FromArgb(76, 201, 240)
$clrGreen    = [System.Drawing.Color]::FromArgb(52, 199, 123)
$clrGreenBg  = [System.Drawing.Color]::FromArgb(22, 58, 46)
$clrGreenBrd = [System.Drawing.Color]::FromArgb(36, 128, 86)
$clrAmber    = [System.Drawing.Color]::FromArgb(245, 176, 65)
$clrAmberBg  = [System.Drawing.Color]::FromArgb(62, 45, 20)
$clrAmberBrd = [System.Drawing.Color]::FromArgb(145, 104, 36)
$clrBlue     = [System.Drawing.Color]::FromArgb(47, 111, 235)
$clrBlueHi   = [System.Drawing.Color]::FromArgb(70, 132, 248)
$clrBlueLow  = [System.Drawing.Color]::FromArgb(34, 86, 190)

function New-Font([string]$Family, [single]$Size, [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular) {
    return New-Object System.Drawing.Font($Family, $Size, $Style)
}

function New-ToolButton([string]$Text, [int]$Width) {
    $b = New-Object RoundButton
    $b.Text = $Text
    $b.Size = New-Object System.Drawing.Size($Width, 34)
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 3, 8, 0)
    $b.Font = New-Font 'Segoe UI Semibold' 9.5
    $b.NormalColor = $clrCard2
    $b.HoverColor = [System.Drawing.Color]::FromArgb(48, 60, 84)
    $b.PressedColor = [System.Drawing.Color]::FromArgb(24, 30, 44)
    $b.BorderColor = $clrBorder
    $b.ForeColor = $clrText
    $b.CornerRadius = 10
    return $b
}

# ---------------------------------------------------------------------------
# Чтение состояния системы
# ---------------------------------------------------------------------------
function Read-CinemaConfig {
    return ([System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
}

function Save-CinemaConfig($CfgObject) {
    $json = $CfgObject | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($ConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Set-CfgProp($CfgObject, [string]$Name, $Value) {
    if ($null -ne $CfgObject.PSObject.Properties[$Name]) { $CfgObject.$Name = $Value }
    else { $CfgObject | Add-Member -MemberType NoteProperty -Name $Name -Value $Value }
}

function Read-CinemaState {
    $result = @{ Launch = $null; Toggle = $null }
    if (Test-Path -LiteralPath $StateFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $j = $raw | ConvertFrom-Json
                if ($null -ne $j.PSObject.Properties['Launch']) { $result.Launch = $j.Launch }
                if ($null -ne $j.PSObject.Properties['Toggle']) { $result.Toggle = $j.Toggle }
            }
        } catch { }
    }
    return $result
}

function Test-StateActive($Object) {
    if ($null -eq $Object) { return $false }
    $p = $Object.PSObject.Properties['Active']
    if ($null -eq $p) { return $false }
    return [bool]$p.Value
}

function Get-GuiGameProcesses($Cfg) {
    $name = [string]$Cfg.GameProcess
    if ([string]::IsNullOrWhiteSpace($name)) { return @() }
    if ($name -match '\.exe$') { $name = [System.IO.Path]::GetFileNameWithoutExtension($name) }
    return @(Get-Process -Name $name.Trim() -ErrorAction SilentlyContinue)
}

function Get-SecondDisplayDevice($Cfg) {
    if ($null -ne $Cfg -and -not [string]::IsNullOrWhiteSpace([string]$Cfg.SecondMonitorDevice)) {
        return [string]$Cfg.SecondMonitorDevice
    }
    $primary = [System.Windows.Forms.Screen]::PrimaryScreen
    $others = @([System.Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary })
    if ($others.Count -eq 0) { return $null }
    $pick = $others | Where-Object { $_.Bounds.X -ge $primary.Bounds.Right } | Select-Object -First 1
    if (-not $pick) { $pick = $others | Select-Object -First 1 }
    return $pick.DeviceName
}

function Read-LogTail {
    param([int]$Lines = 10)
    try {
        if (-not (Test-Path -LiteralPath $LogFile)) { return '' }
        $fs = [System.IO.File]::Open($LogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
            $all = $sr.ReadToEnd()
            $sr.Close()
        } finally { $fs.Close() }
        $arr = @($all -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($arr.Count -eq 0) { return '' }
        $start = [Math]::Max(0, $arr.Count - $Lines)
        return (($arr[$start..($arr.Count - 1)]) -join "`r`n")
    } catch { return '' }
}

function Invoke-CoreSync {
    param([string]$ActionName)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $PSExe
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$CoreScript`" -Action $ActionName"
    $psi.WorkingDirectory = $ProjectRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    $text = (($outTask.Result + "`r`n" + $errTask.Result).Trim())
    return @{ Code = $p.ExitCode; Text = $text }
}

function Start-CoreLaunchBackground {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $PSExe
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$CoreScript`" -Action Launch"
    $psi.WorkingDirectory = $ProjectRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    return [System.Diagnostics.Process]::Start($psi)
}

function Update-PlanData {
    try {
        $res = Invoke-CoreSync 'PlanJson'
        if ($res.Code -eq 0 -and -not [string]::IsNullOrWhiteSpace($res.Text)) {
            $jsonLine = @($res.Text -split "`r?`n" | Where-Object { $_.Trim().StartsWith('{') } | Select-Object -Last 1)
            if ($jsonLine.Count -gt 0) {
                $script:planData = $jsonLine[0] | ConvertFrom-Json
                return $true
            }
        }
    } catch { }
    return $false
}

function Get-EffectiveFromPlan($Cfg) {
    $plan = $script:planData
    if ($null -ne $plan -and [bool]$Cfg.AutoTune) {
        return @{
            SecondMonitorHz = [int]$plan.AutoPlan.SecondMonitorHz; FpsLimit = [double]$plan.AutoPlan.FpsLimit;
            MaxUsedVideoMemoryMb = [int]$plan.AutoPlan.MaxUsedVideoMemoryMb; TargetFreeVideoMemoryMb = [int]$plan.AutoPlan.TargetFreeVideoMemoryMb
        }
    }
    return @{
        SecondMonitorHz = [int]$Cfg.SecondMonitorHz; FpsLimit = [double]$Cfg.FpsLimit;
        MaxUsedVideoMemoryMb = [int]$Cfg.MaxUsedVideoMemoryMb; TargetFreeVideoMemoryMb = [int]$Cfg.TargetFreeVideoMemoryMb
    }
}

function Test-CanLaunch($Cfg) {
    $uri = [string]$Cfg.GameUri
    $exe = [string]$Cfg.GameExe
    if (-not [string]::IsNullOrWhiteSpace($uri)) { return $true }
    if (-not [string]::IsNullOrWhiteSpace($exe) -and (Test-Path -LiteralPath $exe)) { return $true }
    return $false
}

# ---------------------------------------------------------------------------
# Список запущенных оконных приложений
# ---------------------------------------------------------------------------
$script:appItems = @()
$script:suppressSelection = $false

function Get-RunningWindowApps {
    $items = @()
    $own = @('GameCinema', 'powershell', 'pwsh', 'explorer', 'ShellExperienceHost', 'ApplicationFrameHost', 'SearchHost', 'TextInputHost')
    try {
        $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 -and -not [string]::IsNullOrWhiteSpace($_.MainWindowTitle) })
        $seen = @{}
        foreach ($p in $procs) {
            if ($own -contains $p.ProcessName) { continue }
            $key = "$($p.ProcessName)|$($p.Id)"
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $path = ''
            try { $path = [string]$p.Path } catch { }
            $title = ([string]$p.MainWindowTitle -replace '\s+', ' ').Trim()
            if ($title.Length -gt 42) { $title = $title.Substring(0, 41) + '…' }
            $items += @{ Display = ("{0}.exe  —  {1}" -f $p.ProcessName, $title); ProcessName = [string]$p.ProcessName; Path = $path; Pid = [int]$p.Id; Title = [string]$p.MainWindowTitle }
        }
    } catch { }
    return @($items | Sort-Object @{ Expression = { $_.ProcessName.ToLowerInvariant() } })
}

function Refresh-GameList {
    $script:suppressSelection = $true
    try {
        $script:appItems = @(Get-RunningWindowApps)
        $cmbApps.Items.Clear()
        foreach ($it in $script:appItems) { [void]$cmbApps.Items.Add([string]$it.Display) }
        $cfgCur = Read-CinemaConfig
        $idx = -1
        if (-not [string]::IsNullOrWhiteSpace([string]$cfgCur.GameProcess)) {
            for ($i = 0; $i -lt $script:appItems.Count; $i++) {
                if ($script:appItems[$i].ProcessName -ieq [string]$cfgCur.GameProcess) { $idx = $i; break }
            }
        }
        if ($idx -ge 0) { $cmbApps.SelectedIndex = $idx } else { $cmbApps.SelectedIndex = -1 }
    } finally {
        $script:suppressSelection = $false
    }
}

function Apply-SelectedApp($Item) {
    if ($null -eq $Item) { return }
    $cfgObj = Read-CinemaConfig
    $procName = [string]$Item.ProcessName
    $exePath = [string]$Item.Path
    $oldProc = [string]$cfgObj.GameProcess
    $exeBase = ''
    if (-not [string]::IsNullOrWhiteSpace($exePath)) {
        try { $exeBase = [System.IO.Path]::GetFileNameWithoutExtension($exePath) } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($exeBase)) { $exeBase = $procName }
    if ($exeBase -ieq $procName -or $oldProc -ine $procName) {
        Set-CfgProp $cfgObj 'GameExe' $exePath
        Set-CfgProp $cfgObj 'GameArgs' ''
    }
    Set-CfgProp $cfgObj 'GameProcess' $procName
    Set-CfgProp $cfgObj 'GameName' $exeBase
    if ($oldProc -ine $procName) {
        Set-CfgProp $cfgObj 'GameUri' ''
        if (-not [string]::IsNullOrWhiteSpace($exePath) -and (Test-Path -LiteralPath $exePath)) { Set-CfgProp $cfgObj 'GameExe' $exePath } else { Set-CfgProp $cfgObj 'GameExe' '' }
        Set-CfgProp $cfgObj 'GameArgs' ''
    }
    Save-CinemaConfig $cfgObj
    Update-PlanData | Out-Null
    Update-CinemaUi -Force
}

# ---------------------------------------------------------------------------
# Построение окна
# ---------------------------------------------------------------------------
$script:busy = $false
$script:lastLogText = $null
$script:planData = $null

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Game Cinema — режим кино для любой игры'
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size(1180, 880)
$form.MinimumSize = New-Object System.Drawing.Size(1080, 800)
$form.BackColor = $clrBg
$form.ForeColor = $clrText
$form.Font = New-Font 'Segoe UI' 9.5

$root = New-Object System.Windows.Forms.TableLayoutPanel
$root.Dock = [System.Windows.Forms.DockStyle]::Fill
$root.ColumnCount = 1
$root.BackColor = $clrBg
$root.Padding = New-Object System.Windows.Forms.Padding(22, 14, 22, 12)
$root.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$rowHeights = @(78, 98, 88, 114, 104, 78, 46)
foreach ($h in $rowHeights) {
    $root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, $h))) | Out-Null
}
$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$form.Controls.Add($root)

# --- Шапка ---
$header = New-Object System.Windows.Forms.Panel
$header.Dock = [System.Windows.Forms.DockStyle]::Fill
$header.Margin = New-Object System.Windows.Forms.Padding(0)
$header.BackColor = $clrBg
$root.Controls.Add($header, 0, 0)

$title = New-Object System.Windows.Forms.Label
$title.Text = 'Game Cinema — режим кино'
$title.Font = New-Font 'Segoe UI' 20 ([System.Drawing.FontStyle]::Bold)
$title.ForeColor = $clrText
$title.BackColor = $clrBg
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(0, 0)
$header.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = 'Выбери игру — профиль подстроится под этот компьютер. Универсальный режим кино для любой игры.'
$subtitle.Font = New-Font 'Segoe UI' 9.5
$subtitle.ForeColor = $clrMuted
$subtitle.BackColor = $clrBg
$subtitle.AutoSize = $true
$subtitle.Location = New-Object System.Drawing.Point(2, 46)
$header.Controls.Add($subtitle)

$badge = New-Object StatusBadge
$badge.Size = New-Object System.Drawing.Size(310, 38)
$badge.Location = New-Object System.Drawing.Point(820, 8)
$badge.Font = New-Font 'Segoe UI Semibold' 9.5
$badge.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$badge.Text = 'РЕЖИМ КИНО: ВЫКЛЮЧЕН'
$header.Controls.Add($badge)

# --- Выбор игры ---
$gamePanel = New-Object RoundedPanel
$gamePanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$gamePanel.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
$gamePanel.Padding = New-Object System.Windows.Forms.Padding(16, 8, 16, 8)
$gamePanel.FillColor = $clrCard
$gamePanel.BorderColor = $clrBorder
$root.Controls.Add($gamePanel, 0, 1)

$gameCaption = New-Object System.Windows.Forms.Label
$gameCaption.Text = 'ИГРА'
$gameCaption.Font = New-Font 'Segoe UI Semibold' 8.5
$gameCaption.ForeColor = $clrMuted
$gameCaption.BackColor = $clrCard
$gameCaption.AutoSize = $true
$gameCaption.Location = New-Object System.Drawing.Point(16, 8)
$gamePanel.Controls.Add($gameCaption)

$cmbApps = New-Object System.Windows.Forms.ComboBox
$cmbApps.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cmbApps.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$cmbApps.BackColor = $clrCard2
$cmbApps.ForeColor = $clrText
$cmbApps.Font = New-Font 'Segoe UI' 9.5
$cmbApps.Location = New-Object System.Drawing.Point(16, 28)
$cmbApps.Size = New-Object System.Drawing.Size(560, 28)
$cmbApps.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
$gamePanel.Controls.Add($cmbApps)

$btnRefreshApps = New-ToolButton 'Обновить список' 150
$btnRefreshApps.Location = New-Object System.Drawing.Point(588, 24)
$btnRefreshApps.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
$gamePanel.Controls.Add($btnRefreshApps)

$btnPickExe = New-ToolButton 'Выбрать .exe…' 150
$btnPickExe.Location = New-Object System.Drawing.Point(742, 24)
$btnPickExe.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
$gamePanel.Controls.Add($btnPickExe)

$gameSelectedLabel = New-Object System.Windows.Forms.Label
$gameSelectedLabel.Text = 'Выбранная игра: —'
$gameSelectedLabel.Font = New-Font 'Segoe UI' 9
$gameSelectedLabel.ForeColor = $clrMuted
$gameSelectedLabel.BackColor = $clrCard
$gameSelectedLabel.AutoEllipsis = $true
$gameSelectedLabel.Location = New-Object System.Drawing.Point(898, 28)
$gameSelectedLabel.Size = New-Object System.Drawing.Size(400, 22)
$gameSelectedLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$gamePanel.Controls.Add($gameSelectedLabel)

$gameHintLabel = New-Object System.Windows.Forms.Label
$gameHintLabel.Text = 'Выбери запущенную игру из списка или укажи её .exe. Для игр с защитой путь может быть скрыт — запусти игру и используй режим «на лету».'
$gameHintLabel.Font = New-Font 'Segoe UI' 8.5
$gameHintLabel.ForeColor = $clrMuted
$gameHintLabel.BackColor = $clrCard
$gameHintLabel.AutoEllipsis = $true
$gameHintLabel.Location = New-Object System.Drawing.Point(16, 64)
$gameHintLabel.Size = New-Object System.Drawing.Size(1280, 18)
$gameHintLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$gamePanel.Controls.Add($gameHintLabel)

# --- Железо и автоподбор ---
$hwPanel = New-Object RoundedPanel
$hwPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$hwPanel.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
$hwPanel.FillColor = $clrCard
$hwPanel.BorderColor = $clrBorder
$root.Controls.Add($hwPanel, 0, 2)

$hwCaption = New-Object System.Windows.Forms.Label
$hwCaption.Text = 'ЖЕЛЕЗО И АВТОПОДБОР'
$hwCaption.Font = New-Font 'Segoe UI Semibold' 8.5
$hwCaption.ForeColor = $clrMuted
$hwCaption.BackColor = $clrCard
$hwCaption.AutoSize = $true
$hwCaption.Location = New-Object System.Drawing.Point(16, 8)
$hwPanel.Controls.Add($hwCaption)

$hwLine = New-Object System.Windows.Forms.Label
$hwLine.Text = 'Определяю характеристики…'
$hwLine.Font = New-Font 'Segoe UI Semibold' 10
$hwLine.ForeColor = $clrText
$hwLine.BackColor = $clrCard
$hwLine.AutoEllipsis = $true
$hwLine.Location = New-Object System.Drawing.Point(16, 30)
$hwLine.Size = New-Object System.Drawing.Size(1260, 22)
$hwLine.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$hwPanel.Controls.Add($hwLine)

$planLine = New-Object System.Windows.Forms.Label
$planLine.Text = 'Автоплан: —'
$planLine.Font = New-Font 'Segoe UI' 9
$planLine.ForeColor = $clrAccent
$planLine.BackColor = $clrCard
$planLine.AutoEllipsis = $true
$planLine.Location = New-Object System.Drawing.Point(16, 55)
$planLine.Size = New-Object System.Drawing.Size(1260, 20)
$planLine.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$hwPanel.Controls.Add($planLine)

# --- Карточки статуса ---
$cardsTable = New-Object System.Windows.Forms.TableLayoutPanel
$cardsTable.Dock = [System.Windows.Forms.DockStyle]::Fill
$cardsTable.Margin = New-Object System.Windows.Forms.Padding(0)
$cardsTable.BackColor = $clrBg
$cardsTable.ColumnCount = 4
$cardsTable.RowCount = 1
for ($i = 0; $i -lt 4; $i++) {
    $cardsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 25))) | Out-Null
}
$cardsTable.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$root.Controls.Add($cardsTable, 0, 3)

$cardGame   = New-Object StatusCard
$cardRecorders = New-Object StatusCard
$cardScreen = New-Object StatusCard
$cardOpts   = New-Object StatusCard
$cards = @($cardGame, $cardRecorders, $cardScreen, $cardOpts)
for ($i = 0; $i -lt 4; $i++) {
    $c = $cards[$i]
    $c.Dock = [System.Windows.Forms.DockStyle]::Fill
    $c.Margin = New-Object System.Windows.Forms.Padding(5, 2, 5, 6)
    $cardsTable.Controls.Add($c, $i, 0)
}

# --- Подсказка ---
$hintPanel = New-Object RoundedPanel
$hintPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$hintPanel.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
$hintPanel.FillColor = $clrGreenBg
$hintPanel.BorderColor = $clrGreenBrd
$root.Controls.Add($hintPanel, 0, 4)

$hintCaption = New-Object System.Windows.Forms.Label
$hintCaption.Text = 'ЧТО ДЕЛАТЬ'
$hintCaption.Font = New-Font 'Segoe UI Semibold' 8.5
$hintCaption.ForeColor = $clrGreen
$hintCaption.BackColor = $clrGreenBg
$hintCaption.AutoSize = $true
$hintCaption.Location = New-Object System.Drawing.Point(18, 8)
$hintPanel.Controls.Add($hintCaption)

$hintLabel = New-Object System.Windows.Forms.Label
$hintLabel.Text = 'Определяю игру и характеристики…'
$hintLabel.Font = New-Font 'Segoe UI' 10.5
$hintLabel.ForeColor = $clrText
$hintLabel.BackColor = $clrGreenBg
$hintLabel.Location = New-Object System.Drawing.Point(18, 30)
$hintLabel.Size = New-Object System.Drawing.Size(1100, 60)
$hintLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$hintPanel.Controls.Add($hintLabel)

# --- Главные кнопки ---
$buttonsTable = New-Object System.Windows.Forms.TableLayoutPanel
$buttonsTable.Dock = [System.Windows.Forms.DockStyle]::Fill
$buttonsTable.Margin = New-Object System.Windows.Forms.Padding(0, 2, 0, 2)
$buttonsTable.BackColor = $clrBg
$buttonsTable.ColumnCount = 3
$buttonsTable.RowCount = 1
$buttonsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 41))) | Out-Null
$buttonsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 32))) | Out-Null
$buttonsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 27))) | Out-Null
$buttonsTable.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$root.Controls.Add($buttonsTable, 0, 5)

$btnStart = New-Object RoundButton
$btnStart.Text = 'Запустить игру в режиме кино'
$btnStart.Font = New-Font 'Segoe UI Semibold' 11.5
$btnStart.Dock = [System.Windows.Forms.DockStyle]::Fill
$btnStart.Margin = New-Object System.Windows.Forms.Padding(0, 5, 5, 5)
$btnStart.NormalColor = $clrGreen
$btnStart.HoverColor = [System.Drawing.Color]::FromArgb(68, 214, 140)
$btnStart.PressedColor = [System.Drawing.Color]::FromArgb(38, 156, 94)
$buttonsTable.Controls.Add($btnStart, 0, 0)

$btnToggle = New-Object RoundButton
$btnToggle.Text = 'Включить на лету'
$btnToggle.Font = New-Font 'Segoe UI Semibold' 11.5
$btnToggle.Dock = [System.Windows.Forms.DockStyle]::Fill
$btnToggle.Margin = New-Object System.Windows.Forms.Padding(5, 5, 5, 5)
$btnToggle.NormalColor = $clrBlue
$btnToggle.HoverColor = $clrBlueHi
$btnToggle.PressedColor = $clrBlueLow
$buttonsTable.Controls.Add($btnToggle, 1, 0)

$btnRestore = New-Object RoundButton
$btnRestore.Text = 'Откатить всё'
$btnRestore.Font = New-Font 'Segoe UI Semibold' 11
$btnRestore.Dock = [System.Windows.Forms.DockStyle]::Fill
$btnRestore.Margin = New-Object System.Windows.Forms.Padding(5, 5, 0, 5)
$btnRestore.NormalColor = $clrCard2
$btnRestore.HoverColor = [System.Drawing.Color]::FromArgb(48, 60, 84)
$btnRestore.PressedColor = [System.Drawing.Color]::FromArgb(24, 30, 44)
$btnRestore.BorderColor = $clrBorder
$btnRestore.ForeColor = $clrText
$buttonsTable.Controls.Add($btnRestore, 2, 0)

# --- Дополнительные кнопки ---
$tools = New-Object System.Windows.Forms.FlowLayoutPanel
$tools.Dock = [System.Windows.Forms.DockStyle]::Fill
$tools.Margin = New-Object System.Windows.Forms.Padding(0)
$tools.BackColor = $clrBg
$tools.Padding = New-Object System.Windows.Forms.Padding(0, 1, 0, 0)
$tools.WrapContents = $false
$root.Controls.Add($tools, 0, 6)

$btnTest    = New-ToolButton 'Проверить второй монитор' 205
$btnMeasure = New-ToolButton 'Замер 60 секунд' 165
$btnRescan  = New-ToolButton 'Пересчитать автоподбор' 195
$btnLog     = New-ToolButton 'Открыть журнал' 165
$btnFolder  = New-ToolButton 'Открыть папку' 155
foreach ($tb in @($btnTest, $btnMeasure, $btnRescan, $btnLog, $btnFolder)) { $tools.Controls.Add($tb) }

# --- Панель последних событий ---
$logPanel = New-Object RoundedPanel
$logPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$logPanel.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 0)
$logPanel.FillColor = $clrCard
$logPanel.BorderColor = $clrBorder
$root.Controls.Add($logPanel, 0, 7)

$logCaption = New-Object System.Windows.Forms.Label
$logCaption.Text = 'ПОСЛЕДНИЕ СОБЫТИЯ'
$logCaption.Font = New-Font 'Segoe UI Semibold' 8.5
$logCaption.ForeColor = $clrMuted
$logCaption.BackColor = $clrCard
$logCaption.AutoSize = $true
$logCaption.Location = New-Object System.Drawing.Point(16, 10)
$logPanel.Controls.Add($logCaption)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$logBox.BackColor = $clrCard2
$logBox.ForeColor = $clrText
$logBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$logBox.Font = New-Font 'Consolas' 9
$logBox.Location = New-Object System.Drawing.Point(16, 36)
$logBox.Size = New-Object System.Drawing.Size(1040, 140)
$logBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom
$logBox.TabStop = $false
$logPanel.Controls.Add($logBox)

$logFooter = New-Object System.Windows.Forms.Label
$logFooter.Text = 'Обновлено —'
$logFooter.Font = New-Font 'Segoe UI' 8.5
$logFooter.ForeColor = $clrMuted
$logFooter.BackColor = $clrCard
$logFooter.AutoSize = $true
$logFooter.Location = New-Object System.Drawing.Point(16, 180)
$logFooter.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
$logPanel.Controls.Add($logFooter)

$logPanel.Add_Resize({
    try {
        $logBox.Width = [Math]::Max(200, $logPanel.ClientSize.Width - 32)
        $logBox.Height = [Math]::Max(60, $logPanel.ClientSize.Height - 36 - 30)
        $logFooter.Top = [Math]::Max(0, $logPanel.ClientSize.Height - 24)
    } catch { }
})

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($btnStart, 'Только при закрытой игре: переключает второй монитор, закрывает фоновые рекордеры по нагрузке видеокодировщика, настраивает питание и GPU-предпочтение и запускает игру. После выхода всё вернётся автоматически.')
$tip.SetToolTip($btnToggle, 'На лету, без перезапуска: второй монитор на частоту кино, фоновые рекордеры закрываются по нагрузке видеокодировщика, схема питания. Файлы и процессы игры не меняются.')
$tip.SetToolTip($btnRestore, 'Вернуть монитор, фоновые рекордеры, Game Mode, схему питания и GPU-предпочтение в исходное состояние.')
$tip.SetToolTip($btnTest, 'Безопасно проверить поддержку целевой частоты вторым монитором. Ничего не меняет.')
$tip.SetToolTip($btnRescan, 'Заново прочитать железо и мониторы, пересчитать рекомендуемый профиль.')
$tip.SetToolTip($cmbApps, 'Запущенные приложения с окнами. Выбери игру — настройки сохранятся.')

# ---------------------------------------------------------------------------
# Обновление интерфейса
# ---------------------------------------------------------------------------
function Update-CinemaUi {
    param([switch]$Force)
    if ($script:busy -and -not $Force) { return }
    try {
        $cfg = Read-CinemaConfig
        $st = Read-CinemaState
        $launchActive = Test-StateActive $st.Launch
        $toggleActive = Test-StateActive $st.Toggle
        if ($null -eq $script:planData) { Update-PlanData | Out-Null }
        $plan = $script:planData
        $eff = Get-EffectiveFromPlan $cfg
        $gameProcs = @(Get-GuiGameProcesses $cfg)
        $gameRunning = ($gameProcs.Count -gt 0)
        $gamePid = ''
        $firstProc = $gameProcs | Select-Object -First 1
        if ($firstProc) { $gamePid = "PID $($firstProc.Id)" }
        $closeRecorders = if ($null -ne $cfg.PSObject.Properties['CloseRecorders']) { [bool]$cfg.CloseRecorders } else { $true }
        $recInfo = $null
        if ($launchActive -and $st.Launch -and $st.Launch.Recorders) { $recInfo = $st.Launch.Recorders }
        elseif ($toggleActive -and $st.Toggle -and $st.Toggle.Recorders) { $recInfo = $st.Toggle.Recorders }

        $dev = Get-SecondDisplayDevice $cfg
        $mode = $null
        if ($dev) { try { $mode = [CinemaGuiNative]::GetMode($dev) } catch { $mode = $null } }
        $targetHz = [int]$eff.SecondMonitorHz

        # Железо и план
        if ($null -ne $plan) {
            $hw = $plan.Hardware
            $pW = 0; $pH = 0; $pHz = 0
            if ($hw.Primary) { $pW = [int]$hw.Primary.Width; $pH = [int]$hw.Primary.Height; $pHz = [int]$hw.Primary.Hz }
            $hwLine.Text = ("{0}  ·  {1} МБ VRAM  ·  {2} ГБ RAM  ·  {3} ({4} ядер/{5} потоков)  ·  основной монитор {6}×{7} @ {8} Гц" -f $hw.GpuName, $hw.VramMb, $hw.RamGb, $hw.CpuName, $hw.CpuCores, $hw.CpuThreads, $pW, $pH, $pHz)
            $modeText = if ([bool]$cfg.AutoTune) { 'АВТОПОДБОР' } else { 'ВРУЧНУЮ (AutoTune=false)' }
            $vramPlanText = if ([int]$eff.MaxUsedVideoMemoryMb -gt 0) { "$([int]$eff.MaxUsedVideoMemoryMb) МБ" } else { 'не задаётся (мало VRAM)' }
            $freePlanText = if ([int]$eff.TargetFreeVideoMemoryMb -gt 0) { "$([int]$eff.TargetFreeVideoMemoryMb) МБ" } else { 'не задаётся' }
            $planLine.Text = ("{0}: лимит FPS {1} · VRAM игры {2} · свободный буфер {3} · второй монитор {4} Гц · ориентир для меню игры (файлы игры не меняются)" -f $modeText, [int]$eff.FpsLimit, $vramPlanText, $freePlanText, [int]$eff.SecondMonitorHz)
        } else {
            $hwLine.Text = 'Характеристики не определены (не удалось получить автоплан).'
            $planLine.Text = 'Используются значения из config.json.'
        }

        # Выбранная игра
        $gameName = if (-not [string]::IsNullOrWhiteSpace([string]$cfg.GameName)) { [string]$cfg.GameName } else { '—' }
        $canLaunch = Test-CanLaunch $cfg
        $gameSelectedLabel.Text = "Выбранная игра: $gameName  ·  процесс: $(if ($cfg.GameProcess) { [string]$cfg.GameProcess } else { '—' })"

        # Бейдж
        if ($launchActive) {
            if ($gameRunning) { $badge.Text = 'РЕЖИМ КИНО: АКТИВЕН'; $badge.SetStyle($clrGreenBg, $clrGreenBrd, $clrGreen) }
            else { $badge.Text = 'РЕЖИМ ЗАПУСКА: ОЖИДАНИЕ'; $badge.SetStyle($clrAmberBg, $clrAmberBrd, $clrAmber) }
        } elseif ($toggleActive) {
            $badge.Text = 'РЕЖИМ КИНО: НА ЛЕТУ'; $badge.SetStyle($clrGreenBg, $clrGreenBrd, $clrGreen)
        } else {
            $badge.Text = 'РЕЖИМ КИНО: ВЫКЛЮЧЕН'; $badge.SetStyle($clrCard2, $clrBorder, $clrMuted)
        }

        # Карточка «Игра»
        if ($gameRunning) {
            $det = "$([string]$cfg.GameProcess).exe"
            if ($gamePid) { $det = "$det · $gamePid" }
            $cardGame.SetCard('ИГРА', 'Запущена', $det, $clrGreen, $clrMuted, $clrCard, $clrBorder)
        } elseif ([string]::IsNullOrWhiteSpace([string]$cfg.GameProcess)) {
            $cardGame.SetCard('ИГРА', 'Не выбрана', 'Выбери игру из списка или .exe', $clrAmber, $clrAmber, $clrCard, $clrBorder)
        } else {
            $det = if ($canLaunch) { 'Закрыта · можно запустить в режиме кино' } else { 'Закрыта · автозапуск недоступен (.exe/URI скрыт): запусти вручную и нажми «на лету»' }
            $cardGame.SetCard('ИГРА', 'Не запущена', $det, $clrMuted, $clrMuted, $clrCard, $clrBorder)
        }

        # Карточка «Рекордеры»
        if (-not $closeRecorders) {
            $cardRecorders.SetCard('РЕКОРДЕРЫ · ЗАПИСЬ', 'Выключено', 'Закрытие фоновых рекордеров отключено', $clrMuted, $clrMuted, $clrCard, $clrBorder)
        } elseif ($recInfo -and [bool]$recInfo.WasRunning) {
            $cnt = [int]$recInfo.Count
            if ($cnt -lt 1) { $cnt = @($recInfo.Items).Count }
            $cardRecorders.SetCard('РЕКОРДЕРЫ · ЗАПИСЬ', "Закрыты: $cnt", 'Фоновые процессы с нагрузкой видеокодировщика', $clrGreen, $clrMuted, $clrCard, $clrBorder)
        } elseif ($recInfo) {
            $cardRecorders.SetCard('РЕКОРДЕРЫ · ЗАПИСЬ', 'Не найдены', 'Активные фоновые рекордеры не обнаружены', $clrMuted, $clrMuted, $clrCard, $clrBorder)
        } else {
            $cardRecorders.SetCard('РЕКОРДЕРЫ · ЗАПИСЬ', 'Автоопределение', 'Закрываются по нагрузке видеокодировщика', $clrAccent, $clrMuted, $clrCard, $clrBorder)
        }

        # Карточка «Монитор»
        if ($dev -and $mode) {
            $isTarget = ($mode.Frequency -eq $targetHz)
            $acc = if ($isTarget) { $clrGreen } else { $clrAccent }
            $det = "{0}×{1} · цель {2} Гц" -f $mode.Width, $mode.Height, $targetHz
            $cardScreen.SetCard('ВТОРОЙ МОНИТОР', "$($mode.Frequency) Гц", $det, $acc, $clrMuted, $clrCard, $clrBorder)
        } else {
            $cardScreen.SetCard('ВТОРОЙ МОНИТОР', 'Не найден', 'Проверьте подключение кабеля', $clrAmber, $clrAmber, $clrCard, $clrBorder)
        }

        # Карточка «Рекомендация для игры»
        $targetVramText = if ([int]$eff.MaxUsedVideoMemoryMb -gt 0) { "$([int]$eff.MaxUsedVideoMemoryMb) МБ" } else { 'VRAM не задаётся' }
        $cardOpts.SetCard('РЕКОМЕНДАЦИЯ ДЛЯ ИГРЫ', "$([int][double]$eff.FpsLimit) FPS / $targetVramText", 'ориентир для меню игры · файлы игры не меняются', $clrAccent, $clrMuted, $clrCard, $clrBorder)

        # Кнопки
        $btnStart.Enabled = (-not $gameRunning) -and (-not $launchActive) -and $canLaunch
        $btnToggle.Enabled = (-not $launchActive) -and (-not [string]::IsNullOrWhiteSpace([string]$cfg.GameProcess))
        if ($toggleActive) {
            $btnToggle.Text = 'Выключить на лету'
            $btnToggle.NormalColor = [System.Drawing.Color]::FromArgb(164, 106, 24)
            $btnToggle.HoverColor = [System.Drawing.Color]::FromArgb(190, 126, 34)
            $btnToggle.PressedColor = [System.Drawing.Color]::FromArgb(130, 84, 18)
        } else {
            $btnToggle.Text = 'Включить на лету'
            $btnToggle.NormalColor = $clrBlue
            $btnToggle.HoverColor = $clrBlueHi
            $btnToggle.PressedColor = $clrBlueLow
        }
        $btnRestore.Enabled = $toggleActive -or ($launchActive -and -not $gameRunning)

        # Подсказка
        $hint = ''
        $maxFps = [int][double]$eff.FpsLimit
        $maxVram = [int]$eff.MaxUsedVideoMemoryMb
        $hzShow = [int]$eff.SecondMonitorHz
        $vramHint = if ($maxVram -gt 0) { "$maxVram МБ" } else { 'не задаётся' }
        if ($launchActive) {
            if ($gameRunning) {
                $hint = "Полный режим кино работает: второй монитор $hzShow Гц, фоновые рекордеры закрыты по нагрузке видеокодировщика, схема питания и GPU настроены. Файлы игры не изменялись. Ориентир для меню игры: $maxFps FPS / $vramHint VRAM. После выхода из игры всё вернётся автоматически."
            } else {
                $hint = "Режим запуска активен: ожидаю появления процесса «$([string]$cfg.GameProcess)». Если игра так и не открылась — нажми «Откатить всё»."
            }
        } elseif ($toggleActive) {
            if ($gameRunning) {
                $hint = "Режим на лету включён: второй монитор $hzShow Гц, фоновые рекордеры закрыты по нагрузке видеокодировщика — файлы и процессы игры не тронуты. Для лимита FPS и VRAM закрой игру и запусти её кнопкой «Запустить игру в режиме кино»."
            } else {
                $hint = 'Режим на лету включён, но игра закрыта. Выключи его кнопкой «Выключить на лету» или сразу нажми «Запустить игру в режиме кино» — полный режим сам снимет настройки на лету.'
            }
        } elseif ([string]::IsNullOrWhiteSpace([string]$cfg.GameProcess)) {
            $hint = 'Сначала выбери игру: запусти её и выбери из списка «Обновить список» либо укажи её .exe кнопкой «Выбрать .exe…».'
        } elseif ($gameRunning) {
            $hint = "Игра запущена без режима кино. Нажми «Включить на лету» — второй монитор станет $hzShow Гц, фоновые рекордеры закроются по нагрузке видеокодировщика, перезапускать игру не нужно."
        } elseif (-not $canLaunch) {
            $hint = 'У выбранной игры недоступен путь запуска (например, его скрывает защита). Запусти игру вручную, затем нажми «Включить на лету» — либо укажи .exe кнопкой «Выбрать .exe…».'
        } else {
            $hint = "Игра закрыта. Нажми «Запустить игру в режиме кино»: второй монитор $hzShow Гц, фоновые рекордеры закроются по нагрузке видеокодировщика, схема питания настроится. В меню игры при желании выставь ориентир $maxFps FPS / $vramHint VRAM."
        }
        $hintLabel.Text = $hint

        # Журнал
        $logText = Read-LogTail -Lines 10
        if ([string]::IsNullOrWhiteSpace($logText)) { $logText = 'Событий пока нет. Нажми одну из кнопок — здесь появятся последние строки журнала.' }
        if ($logText -ne $script:lastLogText) {
            $script:lastLogText = $logText
            $logBox.Text = $logText
            $logBox.SelectionStart = 0
            $logBox.SelectionLength = 0
            if ($logBox.Text.Length -gt 0) {
                $logBox.SelectionStart = $logBox.Text.Length
                $logBox.ScrollToCaret()
            }
        }
        $logFooter.Text = "Обновлено $(Get-Date -Format 'HH:mm:ss') · данные обновляются каждые 2 секунды"
    } catch {
        $logFooter.Text = "Ошибка обновления: $($_.Exception.Message)"
    }
}

function Set-UiBusy([bool]$Busy) {
    $script:busy = $Busy
    $form.UseWaitCursor = $Busy
    if ($Busy) { [System.Windows.Forms.Application]::DoEvents() }
    else { Update-CinemaUi -Force }
}

function Invoke-UiCoreAction {
    param([string]$ActionName, [string]$Title = '', [string]$Question = '')
    if ($script:busy) { return }
    if ($Question) {
        $ans = [System.Windows.Forms.MessageBox]::Show($form, $Question, $Title,
            [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    }
    Set-UiBusy $true
    $res = $null
    try {
        $res = Invoke-CoreSync $ActionName
    } catch {
        $res = @{ Code = 1; Text = $_.Exception.Message }
    } finally {
        Set-UiBusy $false
    }
    if ($res.Code -ne 0) {
        $msg = $res.Text
        if ([string]::IsNullOrWhiteSpace($msg)) { $msg = 'Операция завершилась с ошибкой. Подробности — в журнале.' }
        [System.Windows.Forms.MessageBox]::Show($form, $msg, 'Не получилось',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    } elseif ($ActionName -eq 'TestDisplay') {
        $txt = if ([string]::IsNullOrWhiteSpace($res.Text)) { 'Проверка выполнена.' } else { $res.Text }
        [System.Windows.Forms.MessageBox]::Show($form, $txt, 'Проверка второго монитора',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    }
    Update-CinemaUi -Force
}

# ---------------------------------------------------------------------------
# Обработчики
# ---------------------------------------------------------------------------
$cmbApps.Add_SelectedIndexChanged({
    if ($script:suppressSelection) { return }
    $idx = $cmbApps.SelectedIndex
    if ($idx -lt 0 -or $idx -ge $script:appItems.Count) { return }
    Apply-SelectedApp $script:appItems[$idx]
})

$btnRefreshApps.Add_Click({
    Refresh-GameList
    Update-CinemaUi -Force
})

$btnPickExe.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Выбери .exe игры'
    $dlg.Filter = 'Исполняемые файлы (*.exe)|*.exe'
    $dlg.CheckFileExists = $true
    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $exe = [string]$dlg.FileName
    $proc = ''
    try { $proc = [System.IO.Path]::GetFileNameWithoutExtension($exe) } catch { }
    if ([string]::IsNullOrWhiteSpace($proc)) { return }
    $cfgObj = Read-CinemaConfig
    Set-CfgProp $cfgObj 'GameExe' $exe
    Set-CfgProp $cfgObj 'GameProcess' $proc
    Set-CfgProp $cfgObj 'GameName' $proc
    Set-CfgProp $cfgObj 'GameArgs' ''
    Set-CfgProp $cfgObj 'GameUri' ''
    Save-CinemaConfig $cfgObj
    Update-PlanData | Out-Null
    Refresh-GameList
    Update-CinemaUi -Force
})

$btnStart.Add_Click({
    if ($script:busy) { return }
    $cfg = Read-CinemaConfig
    $eff = Get-EffectiveFromPlan $cfg
    if (-not (Test-CanLaunch $cfg)) {
        [System.Windows.Forms.MessageBox]::Show($form, 'Для этой игры не указан .exe или способ запуска. Выбери .exe кнопкой «Выбрать .exe…» или запусти игру вручную и используй «Включить на лету».', 'Запуск в режиме кино',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        return
    }
    $lines = @()
    $lines += ("Запустить игру «{0}» в полном режиме кино?" -f $cfg.GameName)
    $lines += ''
    $vramTargetText = if ([int]$eff.MaxUsedVideoMemoryMb -gt 0) { "$([int]$eff.MaxUsedVideoMemoryMb) МБ" } else { 'не задаётся' }
    $lines += "• Файлы игры не изменяются. Ориентир для меню игры: лимит ~$([int][double]$eff.FpsLimit) FPS, VRAM ~$vramTargetText"
    $lines += "• второй монитор: $([int]$eff.SecondMonitorHz) Гц"
    if ($null -eq $cfg.PSObject.Properties['CloseRecorders'] -or [bool]$cfg.CloseRecorders) { $lines += '• фоновые рекордеры: определить по нагрузке видеокодировщика и закрыть на время кино' }
    if ([bool]$cfg.EnableHighPerformancePowerPlan) { $lines += '• схема питания: высокая производительность (обратимо)' }
    if ([bool]$cfg.PreferHighPerformanceGpu) { $lines += '• предпочтение дискретной GPU для .exe игры (обратимо)' }
    $lines += '• после выхода из игры всё вернётся автоматически.'
    $lines += ''
    $lines += 'Игра должна быть закрыта.'
    $q = $lines -join "`r`n"
    $ans = [System.Windows.Forms.MessageBox]::Show($form, $q, 'Запуск в режиме кино',
        [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    try {
        Start-CoreLaunchBackground | Out-Null
        $hintLabel.Text = "Режим запуска передан системе. Ожидаю появления процесса «$([string]$cfg.GameProcess)»…"
        $badge.Text = 'РЕЖИМ ЗАПУСКА: ОЖИДАНИЕ'; $badge.SetStyle($clrAmberBg, $clrAmberBrd, $clrAmber)
    } catch {
        [System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, 'Не получилось запустить',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    }
})

$btnToggle.Add_Click({
    if ($script:busy) { return }
    $cfg = Read-CinemaConfig
    $eff = Get-EffectiveFromPlan $cfg
    $st = Read-CinemaState
    $active = Test-StateActive $st.Toggle
    if ($active) {
        Invoke-UiCoreAction -ActionName 'Toggle' -Title 'Выключить режим на лету' -Question 'Вернуть второй монитор на обычную частоту, схему питания и снова запустить закрытые фоновые рекордеры?'
    } else {
        Invoke-UiCoreAction -ActionName 'Toggle' -Title 'Включить режим на лету' -Question "Включить режим на лету для «$([string]$cfg.GameName)»?`r`n`r`nВторой монитор переключится на $([int]$eff.SecondMonitorHz) Гц, фоновые рекордеры закроются по нагрузке видеокодировщика, при необходимости сменится схема питания. Файлы и процессы игры не затрагиваются."
    }
})

$btnRestore.Add_Click({
    if ($script:busy) { return }
    Invoke-UiCoreAction -ActionName 'Restore' -Title 'Откатить всё' -Question "Вернуть все настройки в исходное состояние (монитор, фоновые рекордеры, Game Mode, схема питания, GPU-предпочтение)?`r`n`r`nЕсли игра ещё запущена в полном режиме, откат возможен только после её выхода."
})

$btnTest.Add_Click({
    if ($script:busy) { return }
    Invoke-UiCoreAction -ActionName 'TestDisplay'
})

$btnRescan.Add_Click({
    if ($script:busy) { return }
    Set-UiBusy $true
    Update-PlanData | Out-Null
    Refresh-GameList
    Set-UiBusy $false
})

$btnMeasure.Add_Click({
    try {
        $measureScript = Join-Path $PSScriptRoot 'Measure-Cinema.ps1'
        if (Test-Path -LiteralPath $measureScript) {
            Start-Process -FilePath $PSExe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$measureScript`"" -WorkingDirectory $ProjectRoot | Out-Null
        } else {
            [System.Windows.Forms.MessageBox]::Show($form, "Не найден $measureScript", 'Замер',
                [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, 'Не удалось открыть замер',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    }
})

$btnLog.Add_Click({
    try {
        if (-not (Test-Path -LiteralPath $LogFile)) { New-Item -ItemType File -Path $LogFile -Force | Out-Null }
        Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$LogFile`"" | Out-Null
    } catch { }
})

$btnFolder.Add_Click({
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$ProjectRoot`"" | Out-Null } catch { }
})

# ---------------------------------------------------------------------------
# Запуск
# ---------------------------------------------------------------------------
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 2000
$timer.Add_Tick({ try { Update-CinemaUi } catch { } })

$form.Add_Shown({
    Update-PlanData | Out-Null
    Refresh-GameList
    Update-CinemaUi -Force
    $timer.Start()
})

# Начальное заполнение (нужно и для -SelfTest)
Update-PlanData | Out-Null
Refresh-GameList
Update-CinemaUi -Force

if ($SelfTest) {
    Write-Output ("SELFTEST OK: form={0}x{1}, hintLen={2}, game='{3}', selected='{4}', planFps={5}, planVram={6}, badge='{7}', startBtn={8}, toggleBtn={9}, restoreBtn={10}, apps={11}" -f `
        $form.Width, $form.Height, $hintLabel.Text.Length, $cardGame.ValueText, $gameSelectedLabel.Text, $script:planData.Effective.FpsLimit, $script:planData.Effective.MaxUsedVideoMemoryMb, $badge.Text, $btnStart.Enabled, $btnToggle.Enabled, $btnRestore.Enabled, $script:appItems.Count)
    $form.Dispose()
    exit 0
}

# Один экземпляр окна
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\GameCinemaGui', [ref]$createdNew)
if (-not $createdNew) {
    [System.Windows.Forms.MessageBox]::Show('Окно «Game Cinema» уже открыто.', 'Game Cinema',
        [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    $form.Dispose()
    exit 0
}

try {
    [System.Windows.Forms.Application]::Run($form)
} finally {
    try { $mutex.ReleaseMutex() } catch { }
    $mutex.Dispose()
}