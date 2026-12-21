#requires -Version 5.1
# ClockCore.ps1 - 钉钉自动打卡核心库
# 依赖：Windows 自带 UIAutomation + Windows.Media.Ocr，无需安装 Python/Node。

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

if (-not ('ClockNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class ClockNative {
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X,Y; }
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUT { public uint size,tick; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUT input);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT pt);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT pt);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
    public static bool Idle(uint ms) {
        var info=new LASTINPUT{size=8};
        if(!GetLastInputInfo(ref info) || unchecked((uint)Environment.TickCount-info.tick)<ms) return false;
        foreach(int key in new[]{1,2,4,5,6,16,17,18,91,92})
            if(GetAsyncKeyState(key)<0) return false;
        return true;
    }
    public static string LastBlock="";
    static bool Blocked(string reason){LastBlock=reason;return false;}
    static bool Owns(IntPtr h,POINT pt) {
        if (h==IntPtr.Zero || GetForegroundWindow()!=h) return Blocked("钉钉不在前台");
        if (GetAncestor(WindowFromPoint(pt),2)!=h) return Blocked("目标位置被其他窗口遮挡");
        return true;
    }
    public static bool VisibleArea(IntPtr h,int x,int y,int width,int height) {
        if (width < 16 || height < 16) return false;
        for(int r=0;r<=2;r++)for(int c=0;c<=2;c++)
            if(!Owns(h,new POINT{X=x+6+c*(width-13)/2,Y=y+6+r*(height-13)/2}))return false;
        return true;
    }
    public static bool SafeClick(IntPtr h,int x,int y,uint idle) {
        LastBlock="";
        POINT old,cur,target=new POINT{X=x,Y=y};
        if(!Owns(h,target)) return false;
        if(!GetCursorPos(out old))return Blocked("无法读取指针位置");
        if(!Idle(idle))return Blocked("检测到键鼠输入");
        if(!SetCursorPos(x,y))return Blocked("无法定位鼠标");
        try {
            System.Threading.Thread.Sleep(25);
            if(!GetCursorPos(out cur) || cur.X!=x || cur.Y!=y)return Blocked("用户已移动指针");
            if(!Owns(h,target))return false;
            if(!Idle(0))return Blocked("用户正在按键或拖动");
            mouse_event(2,0,0,0,IntPtr.Zero);
            try { System.Threading.Thread.Sleep(24); }
            finally { mouse_event(4,0,0,0,IntPtr.Zero); }
            return true;
        } finally {
            if(GetCursorPos(out cur) && cur.X==x && cur.Y==y) SetCursorPos(old.X,old.Y);
        }
    }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, IntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern IntPtr OpenInputDesktop(uint dwFlags, bool fInherit, uint dwDesiredAccess);
    [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr hDesktop);
}
'@
}

$script:ClockRoot    = Split-Path -Parent $PSScriptRoot
$script:OcrEngine    = $null
$script:AsTaskMethod = $null
$script:DingTalkExe = $null
$script:QuietMode = $true
$script:CheckPlan = $null
$script:AllowFocus = $true

# ---------------------------------------------------------------- 基础

function Initialize-ClockEnvironment {
    # 按「物理像素」工作：UIA 矩形、屏幕坐标、鼠标坐标单位一致，避免 150% 缩放错位
    try { [void][ClockNative]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch { }
}

function Get-ClockPaths {
    $cfgDir = Join-Path $script:ClockRoot 'config'
    $logDir = Join-Path $script:ClockRoot 'logs'
    foreach ($d in @($cfgDir, $logDir)) {
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    [pscustomobject]@{
        Root       = $script:ClockRoot
        ConfigDir  = $cfgDir
        ConfigFile = Join-Path $cfgDir 'settings.json'
        LogDir     = $logDir
        LogFile    = Join-Path $logDir ('clock-{0}.log' -f (Get-Date -Format 'yyyyMM'))
    }
}

function Write-ClockLog {
    param([string]$Message, [ValidateSet('INFO', 'OK', 'WARN', 'ERROR', 'DRYRUN')][string]$Level = 'INFO')
    $paths = Get-ClockPaths
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    # 多个进程可能同时写日志，撞上了就重试几次，别把整行悄悄丢掉
    for ($i = 0; $i -lt 5; $i++) {
        try { Add-Content -LiteralPath $paths.LogFile -Value $line -Encoding UTF8; break }
        catch { Start-Sleep -Milliseconds 120 }
    }
    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'WARN' { Write-Host $line -ForegroundColor Yellow }
        'OK' { Write-Host $line -ForegroundColor Green }
        'DRYRUN' { Write-Host $line -ForegroundColor Cyan }
        default { Write-Host $line }
    }
}

function Get-ClockConfig {
    $paths = Get-ClockPaths
    if (-not (Test-Path -LiteralPath $paths.ConfigFile)) { throw "找不到配置文件：$($paths.ConfigFile)" }
    $raw = [System.IO.File]::ReadAllText($paths.ConfigFile, [System.Text.Encoding]::UTF8)
    $cfg = ConvertFrom-Json -InputObject $raw
    if (-not $cfg.punches -or $cfg.punches.Count -eq 0) { throw '配置文件 punches 为空。' }
    foreach ($item in $cfg.punches) {
        if ($item.label -match '[?�]') {
            $name = @{'am-in'='上午上班';'am-out'='上午下班';'pm-in'='下午上班';'pm-out'='下午下班'}[$item.id]
            if ($name) { $item.label = $name }
        }
    }
    return $cfg
}

# ---------------------------------------------------------------- 窗口

function Get-WindowRectInfo {
    param([IntPtr]$Handle)
    $rect = New-Object ClockNative+RECT
    if (-not [ClockNative]::GetWindowRect($Handle, [ref]$rect)) { return $null }
    return (New-Object System.Drawing.Rectangle($rect.Left, $rect.Top, ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)))
}

function Get-DingTalkWindows {
    # 可见且尺寸正常的钉钉主窗口（排除最小化时 237x39 的占位窗口）
    $script:ClockWinHits = New-Object System.Collections.ArrayList
    $cb = [ClockNative+EnumWindowsProc]{
        param([IntPtr]$hWnd, [IntPtr]$lParam)
        if (-not [ClockNative]::IsWindowVisible($hWnd)) { return $true }
        $sb = New-Object System.Text.StringBuilder 256
        [void][ClockNative]::GetClassName($hWnd, $sb, 256)
        if ($sb.ToString() -ne 'DtMainFrameView') { return $true }
        $procId = 0
        [void][ClockNative]::GetWindowThreadProcessId($hWnd, [ref]$procId)
        $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
        if (-not $proc -or $proc.ProcessName -ne 'DingTalk') { return $true }
        $rect = New-Object ClockNative+RECT
        if (-not [ClockNative]::GetWindowRect($hWnd, [ref]$rect)) { return $true }
        $w = $rect.Right - $rect.Left
        $h = $rect.Bottom - $rect.Top
        $minimized = [ClockNative]::IsIconic($hWnd)
        if (-not $minimized -and ($w -lt 600 -or $h -lt 400)) { return $true }
        [void]$script:ClockWinHits.Add([pscustomobject]@{ Handle = $hWnd; Pid = $procId; Area = $(if($minimized){0}else{$w*$h}) })
        return $true
    }
    [void][ClockNative]::EnumWindows($cb, [IntPtr]::Zero)
    return @($script:ClockWinHits | Sort-Object -Property Area -Descending)
}

function Get-DingTalkMainWindow {
    # 不把消息通知或登录浮窗当成主界面。先按进程和主窗口类名定位，避免遍历整个桌面的 UIA 树。
    $win = $null
    try { $win = Get-DingTalkWindows | Select-Object -First 1 } catch {}
    if (-not $win) {
        try {
            $type = [System.Windows.Automation.AutomationElement]
            $filter = [System.Windows.Automation.PropertyCondition]::new($type::ClassNameProperty,'DtMainFrameView')
            $children = $type::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children,$filter)
            foreach ($child in $children) {
                $c = $child.Current
                $h = [IntPtr]$c.NativeWindowHandle
                if ($h -eq [IntPtr]::Zero -or -not [ClockNative]::IsWindowVisible($h)) { continue }
                $proc = Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue
                if (-not $proc -or $proc.ProcessName -ne 'DingTalk') { continue }
                $r = Get-WindowRectInfo -Handle $h
                $area = 0
                if (-not [ClockNative]::IsIconic($h)) {
                    if (-not $r -or $r.Width -lt 600 -or $r.Height -lt 400) { continue }
                    $area = $r.Width*$r.Height
                }
                if (-not $win -or $area -gt $win.Area) {
                    $win = [pscustomobject]@{Handle=$h; Pid=$c.ProcessId; Area=$area}
                }
            }
        } catch {}
    }
    if (-not $win) { return $null }
    $el = $null
    try { $el = [System.Windows.Automation.AutomationElement]::FromHandle($win.Handle) } catch {}
    [pscustomobject]@{ Handle=[IntPtr]$win.Handle; Pid=$win.Pid; Element=$el; Rect=(Get-WindowRectInfo -Handle $win.Handle) }
}

# 打卡结束后收拾界面：关掉打卡面板（下次打开是干净的打卡页），可选把钉钉窗口最小化
function Close-ClockUi {
    param($Win, [switch]$Minimize, [switch]$Cleanup)
    if ($Cleanup -and $script:QuietMode -and -not [ClockNative]::Idle(1100)) { return }
    if (-not $Win) { $Win = Get-DingTalkMainWindow }
    if (-not $Win) { return }
    if ($Cleanup -and $script:QuietMode -and [ClockNative]::GetForegroundWindow() -ne $Win.Handle) { return }
    $bounds = Get-WindowRectInfo -Handle $Win.Handle
    $panel = Find-ClockPanel -Win $Win
    if ($panel) {
        $cx = [int]($panel.Rect.X + $panel.Rect.Width - 46)
        $cy = [int]($panel.Rect.Y + 48)
        Invoke-ClickAt -X $cx -Y $cy -Handle $Win.Handle -Bounds $bounds -Optional:$Cleanup
        Start-Sleep -Milliseconds 1200
    }
    if ($Minimize -and (-not $script:QuietMode -or ($script:OpenedByClock -and [ClockNative]::Idle(900)))) {
        $Win = Get-DingTalkMainWindow
        if ($Win) {
            [void][ClockNative]::ShowWindow($Win.Handle, 6)   # SW_MINIMIZE
            Write-ClockLog '钉钉窗口已最小化' 'INFO'
        }
    }
}

# 把钉钉窗口摆回可见区域：最小化就还原、跑到屏幕外或太窄就最大化
function Confirm-WindowUsable {
    param($Win)
    if (-not $Win) { return $null }
    if ([ClockNative]::IsIconic($Win.Handle)) {
        if (-not (Wait-ClockIdle)) { return $null }
        if ($script:AllowFocus) { [void][ClockNative]::ShowWindow($Win.Handle, 9) }
        else { [void][ClockNative]::ShowWindow($Win.Handle, 4) }
        Start-Sleep -Milliseconds 900
        $Win = Get-DingTalkMainWindow
        if (-not $Win) { return $null }
    }
    $r = Get-WindowRectInfo -Handle $Win.Handle
    if (-not $r -or $r.Width -lt 600 -or $r.Height -lt 400) { return $null }
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    if ([ClockNative]::IsZoomed($Win.Handle)) { return $Win }
    $screen = [System.Windows.Forms.Screen]::FromRectangle($r).Bounds
    $visible = [System.Drawing.Rectangle]::Intersect($screen,$r)
    $tooSmall = ($visible.Width -lt 930) -or ($visible.Height -lt 640)
    if ($tooSmall -and (Wait-ClockIdle)) {
        Write-ClockLog ('钉钉窗口位置异常（{0}），最大化到屏幕内' -f $r) 'WARN'
        [void][ClockNative]::ShowWindow($Win.Handle, 3)   # SW_MAXIMIZE
        Start-Sleep -Milliseconds 1200
        $Win = Get-DingTalkMainWindow
    }
    return $Win
}

function Show-DingTalkWindow {
    param($Win)
    if (-not $Win -or (Test-SessionLocked)) { return $false }
    if ([ClockNative]::GetForegroundWindow() -eq $Win.Handle) { return $true }
    if (-not $script:AllowFocus -or -not (Wait-ClockIdle -Seconds 3)) { return $false }
    if ([ClockNative]::IsIconic($Win.Handle)) { [void][ClockNative]::ShowWindow($Win.Handle,9) }
    else { [void][ClockNative]::ShowWindow($Win.Handle,5) }
    [void][ClockNative]::SetForegroundWindow($Win.Handle)
    # Windows 可以拒绝切换前台。验证实际结果，遇到用户输入立即停止等待。
    for ($n=0; $n -lt 12; $n++) {
        Start-Sleep -Milliseconds 100
        if ([ClockNative]::GetForegroundWindow() -eq $Win.Handle) { return $true }
        if (-not [ClockNative]::Idle(80)) { break }
    }
    return $false
}

# 启动钉钉并一直等到主窗口真的出现（冷启动 + 托盘里只有进程 两种情况都能处理）
function Start-DingTalkProcess {
    param([int]$WaitSeconds = 90)
    if (-not $script:DingTalkExe) {
        . (Join-Path $script:ClockRoot 'lib\Client.ps1')
        $script:DingTalkExe = Resolve-ClockClient -Preferred ([string](Get-ClockConfig).dingPath)
    }
    if (-not $script:DingTalkExe -or -not (Test-Path -LiteralPath $script:DingTalkExe)) { return $false }
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $attempt = 0
    while ((Get-Date) -lt $deadline) {
        $attempt++
        $running = @(Get-Process -Name DingTalk -ErrorAction SilentlyContinue).Count -gt 0
        # 第 1 次必定启动；之后只有进程不在、或每 4 轮（约 12 秒）补一次，让已有实例把主窗口弹出来
        if (-not $running -or $attempt -eq 1 -or ($attempt % 4) -eq 0) {
            try { Start-Process -FilePath $script:DingTalkExe | Out-Null } catch { }
        }
        Start-Sleep -Seconds 3
        $win = Get-DingTalkMainWindow
        if ($win) {
            Write-ClockLog ('钉钉主窗口已就绪（第 {0} 轮探测）' -f $attempt) 'OK'
            return $true
        }
    }
    return $false
}

# 考勤打卡面板：右侧 EAppWndView。
# 注意：打完卡钉钉会在面板上盖一层「打卡成功」模态，把底部「打卡」标签遮住，
# 老逻辑要求必须看到该标签才算面板打开，会把已打开的面板误判成未打开，进而乱点导航。
# 现在只认容器本身（宽度 > 400），内容是否像打卡页交给 Get-ClockPanelState 的 OCR 校验。
function Find-ClockPanel {
    param($Win)
    if (-not $Win -or -not $Win.Element) { return $null }
    try {
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ClassNameProperty, 'EAppWndView')
        $apps = $Win.Element.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
    } catch { return $null }
    foreach ($av in $apps) {
        $rect = $av.Current.BoundingRectangle
        if ($rect.Width -lt 400) { continue }
        return [pscustomobject]@{
            Element = $av
            Rect    = $rect
        }
    }
    return $null
}

# ---------------------------------------------------------------- 截图

function New-WindowBitmap {
    param([IntPtr]$Handle, [System.Drawing.Rectangle]$Crop = [System.Drawing.Rectangle]::Empty)
    $wrect = Get-WindowRectInfo -Handle $Handle
    if (-not $wrect -or $wrect.Width -le 0 -or $wrect.Height -le 0) { throw '窗口尺寸异常' }
    $bmp = New-Object System.Drawing.Bitmap($wrect.Width, $wrect.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    $ok = $false
    try { $ok = [ClockNative]::PrintWindow($Handle, $hdc, 2) } finally { $g.ReleaseHdc($hdc); $g.Dispose() }
    if (-not $ok) { $bmp.Dispose(); throw 'PrintWindow 失败' }
    if ($Crop -ne [System.Drawing.Rectangle]::Empty) {
        $c = New-Object System.Drawing.Rectangle(($Crop.X - $wrect.X), ($Crop.Y - $wrect.Y), $Crop.Width, $Crop.Height)
        $c = [System.Drawing.Rectangle]::Intersect($c, (New-Object System.Drawing.Rectangle(0, 0, $wrect.Width, $wrect.Height)))
        if ($c.Width -le 0 -or $c.Height -le 0) { $bmp.Dispose(); throw '裁剪区域不在窗口内' }
        $crop2 = $bmp.Clone($c, $bmp.PixelFormat)
        $bmp.Dispose()
        return $crop2
    }
    return $bmp
}

function New-ScreenBitmap {
    param([System.Drawing.Rectangle]$Rect)
    $bmp = New-Object System.Drawing.Bitmap($Rect.Width, $Rect.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($Rect.X, $Rect.Y, 0, 0, (New-Object System.Drawing.Size($Rect.Width, $Rect.Height))) }
    catch { $bmp.Dispose(); throw }
    finally { $g.Dispose() }
    return $bmp
}

function Test-BitmapBlank {
    param([System.Drawing.Bitmap]$Bitmap)
    $sum = 0; $n = 0
    for ($y = 5; $y -lt $Bitmap.Height; $y += 37) {
        for ($x = 5; $x -lt $Bitmap.Width; $x += 37) {
            $c = $Bitmap.GetPixel($x, $y)
            $sum += ($c.R + $c.G + $c.B); $n++
        }
    }
    if ($n -eq 0) { return $true }
    return (($sum / $n) -lt 8)
}

# ---------------------------------------------------------------- OCR

function Get-AsTaskMethod {
    if (-not $script:AsTaskMethod) {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $script:AsTaskMethod = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
                $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
                $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
            })[0]
    }
    return $script:AsTaskMethod
}

function Await-WinRt {
    param($Operation, [Type]$ResultType)
    $m = Get-AsTaskMethod
    $task = $m.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait(15000)) { throw 'OCR 等待超时' }
    return $task.Result
}

function Initialize-Ocr {
    if ($script:OcrEngine) { return $script:OcrEngine }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.BitmapPixelFormat, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.BitmapAlphaMode, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Media.Ocr.OcrResult, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    $lang = New-Object Windows.Globalization.Language('zh-Hans-CN')
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
    if (-not $engine) { throw '本机缺少中文 OCR 语言包，无法识别打卡按钮文字。' }
    $script:OcrEngine = $engine
    return $engine
}

# PS 5.1 无法索引 WinRT 的 IVectorView，只能拿到扁平词表；此处按行重组中文文本
function ConvertFrom-OcrWords {
    param([object[]]$Words)
    $items = New-Object System.Collections.ArrayList
    foreach ($wd in $Words) {
        if (-not $wd) { continue }
        $br = $wd.BoundingRect
        [void]$items.Add([pscustomobject]@{
                Text = [string]$wd.Text
                X    = [int]$br.X
                Y    = [int]$br.Y
                W    = [int]$br.Width
                H    = [int]$br.Height
                CY   = [int]($br.Y + $br.Height / 2)
            })
    }
    if ($items.Count -eq 0) { return @() }
    $sorted = @($items | Sort-Object -Property CY, X)
    $groups = New-Object System.Collections.ArrayList
    $cur = $null
    foreach ($it in $sorted) {
        $tol = [Math]::Max(4, ($it.H * 0.55))
        if ($cur -and [Math]::Abs($it.CY - $cur.CY) -le $tol) {
            [void]$cur.Items.Add($it)
            $cur.CY = [int](($cur.CY * ($cur.Items.Count - 1) + $it.CY) / $cur.Items.Count)
        }
        else {
            $cur = [pscustomobject]@{ Items = (New-Object System.Collections.ArrayList); CY = $it.CY }
            [void]$cur.Items.Add($it)
            [void]$groups.Add($cur)
        }
    }
    $out = New-Object System.Collections.ArrayList
    foreach ($g in $groups) {
        $its = @($g.Items | Sort-Object -Property X)
        $sb = New-Object System.Text.StringBuilder
        $x1 = [int]::MaxValue; $y1 = [int]::MaxValue; $x2 = 0; $y2 = 0; $prevEnd = $null
        foreach ($it in $its) {
            if ($null -ne $prevEnd) {
                $gap = $it.X - $prevEnd
                if ($gap -gt [Math]::Max(8, ($it.H * 1.1))) { [void]$sb.Append(' ') }
            }
            [void]$sb.Append($it.Text)
            $prevEnd = $it.X + $it.W
            if ($it.X -lt $x1) { $x1 = $it.X }
            if ($it.Y -lt $y1) { $y1 = $it.Y }
            if (($it.X + $it.W) -gt $x2) { $x2 = $it.X + $it.W }
            if (($it.Y + $it.H) -gt $y2) { $y2 = $it.Y + $it.H }
        }
        [void]$out.Add([pscustomobject]@{
                Text = $sb.ToString()
                X = $x1; Y = $y1; W = ($x2 - $x1); H = ($y2 - $y1)
                CX = [int](($x1 + $x2) / 2); CY = [int](($y1 + $y2) / 2)
                Items = $its
            })
    }
    return $out.ToArray()
}

function Invoke-OcrBitmap {
    param([System.Drawing.Bitmap]$Bitmap)
    $engine = Initialize-Ocr
    # 直接传入 BGRA 像素，避免 WinRT 重新打开临时图片失败或残留截图。
    $w=$Bitmap.Width; $h=$Bitmap.Height
    $rect=[Drawing.Rectangle]::new(0,0,$w,$h)
    $pixels=[byte[]]::new(4*$w*$h)
    $bits=$Bitmap.LockBits($rect,[Drawing.Imaging.ImageLockMode]::ReadOnly,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        if ($bits.Stride -eq 4*$w) {
            [Runtime.InteropServices.Marshal]::Copy($bits.Scan0,$pixels,0,$pixels.Length)
        } else {
            for ($row=0;$row -lt $h;$row++){
                [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($bits.Scan0,$row*$bits.Stride),$pixels,4*$w*$row,4*$w)
            }
        }
    } finally { $Bitmap.UnlockBits($bits) }
    $buffer=[System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions]::AsBuffer($pixels)
    $soft=[Windows.Graphics.Imaging.SoftwareBitmap]::CreateCopyFromBuffer($buffer,[Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,$w,$h,[Windows.Graphics.Imaging.BitmapAlphaMode]::Ignore)
    try {
        $res     = Await-WinRt ($engine.RecognizeAsync($soft)) ([Windows.Media.Ocr.OcrResult])

        $wordsRaw = $null
        try { $wordsRaw = $res.Lines.Words } catch { }
        $words = @()
        if ($null -ne $wordsRaw) { $words = @($wordsRaw) }
        $lines = @(ConvertFrom-OcrWords -Words $words)
        $text = ($lines | ForEach-Object { $_.Text }) -join "`n"
        return [pscustomobject]@{ Lines = $lines; Words = $words; Text = $text }
    }
    finally {
        if ($soft -is [IDisposable]) { ([IDisposable]$soft).Dispose() }
    }
}

# 在一行文字里定位关键词对应的「词级」包围盒
# （OCR 会把相邻图标标签并成一行，如「考勤打卡 OA审批」，按行取中心会点偏）
function Get-PhraseBoxInLine {
    param($Line, [string]$Keyword)
    $items = $Line.Items
    if (-not $items -or $items.Count -eq 0) { return $null }
    for ($i = 0; $i -lt $items.Count; $i++) {
        $sb = New-Object System.Text.StringBuilder
        $j = $i
        while ($j -lt $items.Count -and $sb.Length -lt $Keyword.Length) {
            [void]$sb.Append([string]$items[$j].Text)
            $j++
        }
        if ($sb.ToString().Contains($Keyword)) {
            $x1 = [int]::MaxValue; $y1 = [int]::MaxValue; $x2 = 0; $y2 = 0
            for ($k = $i; $k -lt $j; $k++) {
                $it = $items[$k]
                if ($it.X -lt $x1) { $x1 = $it.X }
                if ($it.Y -lt $y1) { $y1 = $it.Y }
                if (($it.X + $it.W) -gt $x2) { $x2 = $it.X + $it.W }
                if (($it.Y + $it.H) -gt $y2) { $y2 = $it.Y + $it.H }
            }
            return [pscustomobject]@{ Text = $Keyword; X = $x1; Y = $y1; W = ($x2 - $x1); H = ($y2 - $y1) }
        }
    }
    return $null
}

# 在 OCR 结果里找关键词，返回命中位置中心（相对位图坐标）
# -Topmost：取最靠上的一处（找导航/应用图标时用）；默认取面积最大的一处（找打卡大按钮时用）
function Find-OcrKeyword {
    param($Ocr, [string[]]$Keywords, [switch]$Topmost)
    if (-not $Ocr -or -not $Ocr.Lines) { return $null }
    foreach ($k in $Keywords) {
        $best = $null
        foreach ($ln in $Ocr.Lines) {
            if (-not $ln.Text -or -not $ln.Text.Contains($k)) { continue }
            $box = Get-PhraseBoxInLine -Line $ln -Keyword $k
            if (-not $box) {
                $box = [pscustomobject]@{ Text = $k; X = $ln.X; Y = $ln.Y; W = $ln.W; H = $ln.H }
            }
            if (-not $best) { $best = $box; continue }
            if ($Topmost) {
                if ($box.Y -lt $best.Y) { $best = $box }
            }
            else {
                if (($box.W * $box.H) -gt ($best.W * $best.H)) { $best = $box }
            }
        }
        if ($best) {
            return [pscustomobject]@{
                Text    = $best.Text
                X       = $best.X; Y = $best.Y; W = $best.W; H = $best.H
                CX      = [int]($best.X + $best.W / 2)
                CY      = [int]($best.Y + $best.H / 2)
            }
        }
    }
    return $null
}

# 抓取打卡面板 + OCR，返回面板状态
function Get-ClockPanelState {
    param($Win, [string]$CaptureMode = 'auto', [switch]$KeepBitmap)
    if (-not $Win) { return $null }
    if ([ClockNative]::IsIconic($Win.Handle)) { return $null }
    $bounds = Get-WindowRectInfo -Handle $Win.Handle
    $panel = Find-ClockPanel -Win $Win
    if (-not $panel) { return $null }
    $pr = $panel.Rect
    if ($pr.Width -lt 400 -or $pr.Height -lt 400 -or -not $bounds) { return $null }
    $rect = New-Object System.Drawing.Rectangle([int]$pr.X, [int]$pr.Y, [int]$pr.Width, [int]$pr.Height)
    $bmp = $null
    $ocr = $null
    for ($round = 1; $round -le 2; $round++) {
        $frame = $null
        $screenOk = ($CaptureMode -eq 'screen' -or ($CaptureMode -eq 'auto' -and $round -eq 2)) -and
            [ClockNative]::VisibleArea($Win.Handle,$rect.X,$rect.Y,$rect.Width,$rect.Height)
        if ($screenOk) {
            try { $frame = New-ScreenBitmap -Rect $rect } catch {}
        }
        if (-not $frame -and $CaptureMode -in @('auto', 'printwindow')) {
            try { $frame = New-WindowBitmap -Handle $Win.Handle -Crop $rect } catch { }
            if ($frame -and (Test-BitmapBlank -Bitmap $frame)) { $frame.Dispose(); $frame = $null }
        }
        if ($frame) {
            try { $ocr = Invoke-OcrBitmap -Bitmap $frame }
            catch { Write-ClockLog ('识别面板失败：'+$_.Exception.GetBaseException().Message) 'WARN'; $ocr = $null }
            # 合理性校验：画面必须真的像打卡页（有按钮或卡片状态），管理后台的列表不算
            if ($ocr -and $ocr.Text -and ($ocr.Text -match '上班打卡|下班打卡|已打卡|未打卡|打卡成功|迟到打卡')) {
                $bmp = $frame
                break
            }
            $frame.Dispose()
            $ocr = $null
        }
    }
    if (-not $bmp -or -not $ocr) { return $null }
    if (-not $KeepBitmap) { $bmp.Dispose(); $bmp = $null }
    [pscustomobject]@{ Panel = $panel; Handle = $Win.Handle; Bounds = $bounds; Rect = $rect; Lines = $ocr.Lines; Text = $ocr.Text; Bitmap = $bmp }
}

# 导航和真正的打卡分开。这里只允许按名称寻找三个导航入口，每次重试都重抓。
function Invoke-OcrClick {
    param([IntPtr]$Handle, [System.Drawing.Rectangle]$Rect,
          [ValidateSet('工作台','考勤打卡','电脑端打卡')][string]$Keyword, [switch]$TryScreen)
    $bounds = Get-WindowRectInfo -Handle $Handle
    if (-not $bounds -or -not $bounds.Contains($Rect)) { return $false }
    $bmp = $null
    try {
        if ($TryScreen -and [ClockNative]::VisibleArea($Handle,$Rect.X,$Rect.Y,$Rect.Width,$Rect.Height)) {
            try { $bmp=New-ScreenBitmap -Rect $Rect } catch {}
        }
        if (-not $bmp) { $bmp=New-WindowBitmap -Handle $Handle -Crop $Rect }
        if (-not $bmp -or (Test-BitmapBlank $bmp)) { return $false }
        $ocr = Invoke-OcrBitmap -Bitmap $bmp
    } finally { if ($bmp) { $bmp.Dispose() } }
    $hit = Find-OcrKeyword -Ocr $ocr -Keywords @($Keyword) -Topmost
    if (-not $hit -or $hit.W -gt [Math]::Max(260,2*$Keyword.Length*$hit.H)) { return $false }
    $ax = [int]($Rect.X + $hit.CX)
    $ay = [int]($Rect.Y + $hit.CY)
    if (-not $Rect.Contains($ax,$ay)) { return $false }
    if ([ClockNative]::GetForegroundWindow() -ne $Handle) { throw '钉钉已离开前台，等待重新识别' }
    Invoke-ClickAt -X $ax -Y $ay -Handle $Handle -Bounds $bounds -RequireFront
    Write-ClockLog ('导航已点击「{0}」({1},{2})' -f $Keyword,$ax,$ay) 'INFO'
    return $true
}

function Open-ClockPage {
    param($Win, [int]$TimeoutSeconds=60)
    if ($script:isDry -or -not $Win) { return $false }
    $original = [ClockNative]::GetForegroundWindow()
    $until = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    $next='工作台'
    $reason='等待打开工作台'
    $lastLog=''
    $focusTries=0
    $borrowed=[IntPtr]::Zero
    $notified=$false
    try {
        # 延迟渲染、临时遮挡、弹窗、焦点变化都在期限内重新检测。不能复用之前的 OCR 坐标。
        for ($n=0; $n -lt 40 -and [datetime]::UtcNow -lt $until; $n++) {
            if ($n) { Start-Sleep -Milliseconds 1500 }
            if ($script:CheckPlan) { & $script:CheckPlan }
            if (Test-SessionLocked) { $reason='屏幕已锁定'; break }
            try {
                if ($n) { $win=Get-DingTalkMainWindow }
                if (-not $win) { throw '主窗口还未就绪' }
                if ([ClockNative]::IsIconic($win.Handle)) {
                    $win=Confirm-WindowUsable -Win $win
                    if (-not $win) { throw '钉钉窗口仍在最小化' }
                }
                if (Find-ClockPanel -Win $win) {
                    Write-ClockLog '已检测到打卡面板' 'OK'
                    return $true
                }
                if ($next -eq '等待面板') { throw '已点击电脑端打卡，等待面板加载' }
                $r=Get-WindowRectInfo -Handle $win.Handle
                if (-not $r -or $r.Width -lt 600 -or $r.Height -lt 400) { throw '窗口尺寸过小，等待主窗口' }
                if (-not (Wait-ClockIdle -Seconds 2)) { throw '正在使用键鼠，等待空闲' }
                if ([ClockNative]::GetForegroundWindow() -ne $win.Handle) {
                    # 前台被拒时不能把鼠标发往当前应用。限制主动切换次数，其余时间等用户切回。
                    if ($focusTries -lt 2 -and $script:AllowFocus) {
                        $focusTries++
                        $original=[ClockNative]::GetForegroundWindow()
                        if (Show-DingTalkWindow -Win $win) {
                            $borrowed=$win.Handle
                            Start-Sleep -Milliseconds 350
                        }
                    }
                    if ([ClockNative]::GetForegroundWindow() -ne $win.Handle) {
                        if (-not $notified -and ($focusTries -ge 2 -or -not $script:AllowFocus)) {
                            $notified=$true
                            if (Get-Command Send-Alert -CommandType Function -ErrorAction SilentlyContinue) {
                                Send-Alert '钉钉未能切换到前台，请打开钉钉主窗口。' 'warn'
                            }
                        }
                        throw '钉钉未能切到前台'
                    }
                    $r=Get-WindowRectInfo -Handle $win.Handle
                    if (-not $r -or $r.Width -lt 600 -or $r.Height -lt 400) { throw '窗口尚未就绪' }
                }
                # 导航单独裁剪，以免左侧文字和内容区拼成一行。只从真实客户区域取坐标。
                $area=[Drawing.Rectangle]::new($r.X+230,$r.Y+60,$r.Width-230,$r.Height-60)
                $nav=[Drawing.Rectangle]::new($r.X,$r.Y+60,230,$r.Height-60)
                $screen=(($n % 2) -eq 1)
                if (Invoke-OcrClick -Handle $win.Handle -Rect $area -Keyword '电脑端打卡' -TryScreen:$screen) {
                    $next='等待面板'
                } elseif ($next -eq '工作台' -and (Invoke-OcrClick -Handle $win.Handle -Rect $nav -Keyword '工作台' -TryScreen:$screen)) {
                    $next='考勤打卡'
                } elseif ($next -eq '考勤打卡' -and (Invoke-OcrClick -Handle $win.Handle -Rect $area -Keyword '考勤打卡' -TryScreen:$screen)) {
                    $next='电脑端打卡'
                }
                $reason=if($next -eq '等待面板'){'已点击电脑端打卡，等待面板加载'}else{'等待识别「'+$next+'」'}
            } catch { $reason=$_.Exception.Message }
            if ($reason -ne $lastLog) {
                Write-ClockLog ('打开面板：'+$reason) 'INFO'
                $lastLog=$reason
            }
        }
    } finally {
        if ($borrowed -ne [IntPtr]::Zero -and [ClockNative]::GetForegroundWindow() -eq $borrowed -and [ClockNative]::Idle(300)) {
            Restore-Foreground $original
        }
    }
    $script:PanelError=$reason
    Write-ClockLog ('打开面板超时或中止：'+$reason) 'WARN'
    return $false
}

# 所有鼠标操作都通过同一处检查。拒绝旧坐标、其他窗口和用户正在拖动的指针。
function Wait-ClockIdle {
    param([int]$Seconds = 5)
    $until = [datetime]::UtcNow.AddSeconds($Seconds)
    $ms = if ($script:QuietMode) { 850 } else { 80 }
    do {
        if ([ClockNative]::Idle($ms)) { return $true }
        Start-Sleep -Milliseconds 150
    } while ([datetime]::UtcNow -lt $until)
    return $false
}

function Invoke-ClickAt {
    param([int]$X, [int]$Y, [IntPtr]$Handle, $Bounds, [switch]$Optional, [switch]$RequireFront, $PanelRect)
    $fg = [ClockNative]::GetForegroundWindow()
    $borrowed = $false
    try {
        if ($script:isDry) { throw '试运行禁止点击' }
        if ($Handle -eq [IntPtr]::Zero -or -not $Bounds -or (Test-SessionLocked)) { throw '窗口不可用或屏幕锁定' }
        $procId = 0
        [void][ClockNative]::GetWindowThreadProcessId($Handle,[ref]$procId)
        if ((Get-Process -Id $procId -ErrorAction Stop).ProcessName -ne 'DingTalk') { throw '目标窗口不属于钉钉' }
        if (-not $Bounds.Contains($X,$Y)) { throw '目标超出钉钉窗口' }
        if (-not [ClockNative]::Idle($(if ($script:QuietMode) { 450 } else { 40 }))) { throw '键鼠仍在使用，需重新识别' }
        if ($script:CheckPlan -and -not $Optional) { & $script:CheckPlan }
        if ((Get-WindowRectInfo -Handle $Handle) -ne $Bounds) { throw '窗口位置已改变' }
        if ([ClockNative]::GetForegroundWindow() -ne $Handle) {
            if ($RequireFront -or ($Optional -and $script:QuietMode) -or $script:AllowFocus -eq $false) { throw '保留当前前台窗口' }
            $fg = [ClockNative]::GetForegroundWindow()
            $borrowed = Show-DingTalkWindow -Win ([pscustomobject]@{Handle=$Handle})
            if (-not $borrowed) { throw '钉钉未能切到前台' }
            Start-Sleep -Milliseconds 150
        }
        if ($PanelRect) {
            $winNow = Get-DingTalkMainWindow
            if (-not $winNow -or $winNow.Handle -ne $Handle) { throw '钉钉主窗口已变化' }
            $live = Find-ClockPanel -Win $winNow
            if (-not $live -or [int]$live.Rect.X -ne $PanelRect.X -or [int]$live.Rect.Y -ne $PanelRect.Y -or
                [int]$live.Rect.Width -ne $PanelRect.Width -or [int]$live.Rect.Height -ne $PanelRect.Height -or
                -not $PanelRect.Contains($X,$Y)) { throw '面板位置已改变' }
        }
        if ((Get-WindowRectInfo -Handle $Handle) -ne $Bounds) { throw '窗口位置已改变' }
        if (Test-SessionLocked) { throw '屏幕已锁定' }
        if ($script:CheckPlan -and -not $Optional) { & $script:CheckPlan }
        if ([ClockNative]::SafeClick($Handle,$X,$Y,$(if ($script:QuietMode) { 450 } else { 40 }))) { return }
        $problem = [ClockNative]::LastBlock
        if (-not $problem) { $problem = '目标不可用，已停止点击' }
    }
    catch { $problem = $_.Exception.Message }
    finally {
        if ($borrowed -and $fg -ne $Handle -and [ClockNative]::GetForegroundWindow() -eq $Handle) { Restore-Foreground $fg }
    }
    Write-ClockLog ('跳过点击：' + $problem) 'WARN'
    if (-not $Optional) { throw $problem }
}

function Send-ClockNotification {
    param([string]$Title, [string]$Message, [ValidateSet('info', 'warn', 'error')][string]$Kind = 'info')
    $notify = Join-Path $script:ClockRoot 'lib\Notify.ps1'
    if (-not (Test-Path -LiteralPath $notify)) { return }
    try {
        Start-Process -FilePath (Get-Command powershell.exe).Source -WindowStyle Hidden -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$notify`"",
            '-Title', "`"$Title`"", '-Message', "`"$Message`"", '-Kind', $Kind
        ) | Out-Null
    }
    catch { }
}

# ---------------------------------------------------------------- 计划

function Get-DayKind {
    param($Config, [datetime]$Day)
    $dateStr = $Day.ToString('yyyy-MM-dd')
    if ($Config.holidays -and ($Config.holidays -contains $dateStr)) { return 'holiday' }
    if ($Config.extraWorkdays -and ($Config.extraWorkdays -contains $dateStr)) { return 'workday' }
    $dow = [int]$Day.DayOfWeek
    if ($null -ne $Config.workdays -and @($Config.workdays).Count -gt 0 -and ($Config.workdays -notcontains $dow)) { return 'weekend' }
    return 'workday'
}

function Get-TodayPunches {
    param($Config, [datetime]$Now)
    if ((Get-DayKind -Config $Config -Day $Now) -ne 'workday') { return @() }
    $list = New-Object System.Collections.ArrayList
    foreach ($p in $Config.punches) {
        $parts = $p.time.Split(':')
        $dt = Get-Date -Year $Now.Year -Month $Now.Month -Day $Now.Day -Hour ([int]$parts[0]) -Minute ([int]$parts[1]) -Second 0
        [void]$list.Add([pscustomobject]@{
                Id      = $p.id
                Label   = $p.label
                Time    = $dt
                Advance = $(if ($null -ne $p.advanceSeconds) { [int]$p.advanceSeconds } else { 0 })
                Expect  = $p.expect
                Tokens  = @($p.tokens)
            })
    }
    return @($list | Sort-Object -Property Time)
}

# 会话是否锁屏（锁屏时无法模拟鼠标点击）
function Test-SessionLocked {
    $h = [ClockNative]::OpenInputDesktop(0, $false, 0x0100)   # DESKTOP_READOBJECTS
    if ($h -eq [IntPtr]::Zero) { return $true }
    [void][ClockNative]::CloseDesktop($h)
    return $false
}

# 把前台窗口还回去（打卡时短暂抢焦点，用完还给用户）
function Restore-Foreground {
    param([IntPtr]$Handle)
    if ($Handle -eq [IntPtr]::Zero) { return }
    try {
        $now = [ClockNative]::GetForegroundWindow()
        if ($now -eq $Handle) { return }
        $pidNow = 0
        [void][ClockNative]::GetWindowThreadProcessId($now,[ref]$pidNow)
        if ((Get-Process -Id $pidNow -ErrorAction Stop).ProcessName -eq 'DingTalk') {
            [void][ClockNative]::SetForegroundWindow($Handle)
        }
    } catch { }
}

# ---------------------------------------------------------------- 状态

function Get-ClockStateFile {
    $paths = Get-ClockPaths
    return (Join-Path $paths.Root 'state.json')
}

function Read-ClockState {
    # 统一读成 @{ 'yyyy-MM-dd' = @{ slotId = @{status;at;note} } } 的哈希表，避免 PSCustomObject 写入问题
    $f = Get-ClockStateFile
    $state = @{}
    if (-not (Test-Path -LiteralPath $f)) { return $state }
    try {
        $raw = [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8)
        if ($raw -notmatch '^\s*\{') { throw '状态文件格式错误' }
        $obj = ConvertFrom-Json -InputObject $raw
        foreach ($dp in $obj.PSObject.Properties) {
            $day = @{}
            if ($dp.Value) {
                foreach ($sp in $dp.Value.PSObject.Properties) { $day[$sp.Name] = $sp.Value }
            }
            $state[$dp.Name] = $day
        }
    }
    catch { throw '打卡状态文件读取失败，已保留原文件，暂停本次操作。' }
    return $state
}

function Save-ClockState {
    param($State)
    $f = Get-ClockStateFile
    $json = ConvertTo-Json -InputObject $State -Depth 8
    $temp = $f + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [System.IO.File]::WriteAllText($temp, $json, (New-Object System.Text.UTF8Encoding($false)))
        if ([System.IO.File]::Exists($f)) { [System.IO.File]::Replace($temp, $f, ($f + '.bak')) }
        else { [System.IO.File]::Move($temp, $f) }
    }
    finally { if ([System.IO.File]::Exists($temp)) { [System.IO.File]::Delete($temp) } }
}

function Test-SlotDone {
    param($State, [string]$DateKey, [string]$SlotId)
    if (-not $State -or -not $State.ContainsKey($DateKey)) { return $false }
    $day = $State[$DateKey]
    if (-not $day -or -not $day.ContainsKey($SlotId)) { return $false }
    $rec = $day[$SlotId]
    return ($null -ne $rec -and $rec.status -eq 'ok')
}

function Set-SlotDone {
    param($State, [string]$DateKey, [string]$SlotId, [string]$Status, [string]$Note)
    $State = Read-ClockState
    if ($Status -ne 'ok' -and (Test-SlotDone -State $State -DateKey $DateKey -SlotId $SlotId)) { return }
    if (-not $State.ContainsKey($DateKey)) { $State[$DateKey] = @{} }
    $State[$DateKey][$SlotId] = [pscustomobject]@{
        status = $Status
        at     = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        note   = $Note
    }
    Save-ClockState -State $State
}

# 读「某个打卡点在钉钉上是否已打卡」：done / pending / $null（读不准）
# 面板结构：一行是各卡片时间（如「下班13：30 上班14：30 下班19：00」），
# 下一行是各自状态（如「13：30已打卡 13：33已打卡 未打卡」），按列左右对齐。
function Get-SlotPunchState {
    param($PanelState, [string]$SlotTime)
    if (-not $PanelState -or -not $PanelState.Lines -or -not $SlotTime) { return $null }
    $norm = { param($t) ($t -replace '：', ':' -replace '\s', '') }

    # 1) 找时间行：含目标时间且整行至少 2 个时间
    $timeLine = $null
    foreach ($ln in $PanelState.Lines) {
        $t = & $norm $ln.Text
        $count = ([regex]::Matches($t, '\d{1,2}:\d{2}')).Count
        if ($count -ge 2 -and $t.Contains($SlotTime)) { $timeLine = $ln; break }
    }
    if (-not $timeLine) { return $null }

    # 2) 在时间行里定位目标时间的横向中心
    $items = @($timeLine.Items)
    $targetX = $null
    for ($i = 0; $i -lt $items.Count; $i++) {
        $buf = ''
        for ($j = $i; $j -lt [Math]::Min($items.Count, $i + 6); $j++) {
            $buf += (& $norm $items[$j].Text)
            if ($buf -eq $SlotTime) {
                $targetX = [int](($items[$i].X + $items[$j].X + $items[$j].W) / 2)
                break
            }
            if ($buf.Length -ge $SlotTime.Length) { break }
        }
        if ($null -ne $targetX) { break }
    }
    if ($null -eq $targetX) { return $null }

    # 3) 找状态行：时间行下方 90px 内、含 已打卡/未打卡
    $statusLine = $null
    foreach ($ln in $PanelState.Lines) {
        $dy = $ln.Y - $timeLine.Y
        if ($dy -le 0 -or $dy -gt 90) { continue }
        if ($ln.Text -match '已打卡|未打卡') { $statusLine = $ln; break }
    }
    if (-not $statusLine) { return $null }

    # 4) 围绕目标 x 取窗口，判断窗口里是「已打卡」还是「未打卡」
    $window = ''
    foreach ($it in $statusLine.Items) {
        $cx = $it.X + [int]($it.W / 2)
        if ([Math]::Abs($cx - $targetX) -le 110) { $window += $it.Text }
    }
    $window = & $norm $window
    if ($window -match '未打卡') { return 'pending' }
    if ($window -match '已打卡') { return 'done' }
    return $null
}

# 从面板文字判断是否在公司 Wi-Fi 考勤范围：True=在范围 / False=明确不在 / $null=无法判断
# 先排除否定提示。只出现“范围”两个字时，按识别不明确处理。
function Test-WifiInRange {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $line = $Text -replace '\s',''
    if ($line -match '(未进入|尚未进入|未在|不在|超出|离开|不属于|未连接|未到达).{0,20}范围|范围外') { return $false }
    if ($line -match '(已进入|已在|当前在|处于).{0,14}范围|考勤范围内') { return $true }
    return $null
}

# 从面板文字里读「已打卡 N/4」的 N，用于前后对比确认打卡生效
function Get-PunchedCount {
    param([string]$Text)
    if (-not $Text) { return -1 }
    $m = [regex]::Match($Text, '已\s*打\s*卡\s*(\d+)\s*/\s*(\d+)')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    $m2 = [regex]::Match($Text, '已打卡')
    if ($m2.Success) { return -2 }
    return -1
}

