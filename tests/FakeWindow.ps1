# Test double. Only window-independent code and the guarded navigation loop are imported.
$source = Join-Path $PSScriptRoot '..\..\..\lib\ClockCore.ps1'
$names = @('Get-PhraseBoxInLine','Find-OcrKeyword','Get-ClockPanelState','Open-ClockPage','Invoke-OcrClick','Invoke-ClickAt','Show-DingTalkWindow','Test-WifiInRange','Restore-Foreground')
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$null)
$functions=$ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $names},$true)
if ($functions.Count -ne $names.Count) { throw 'Missing functions' }
$code=($functions | ForEach-Object {$_.Extent.Text}) -join [Environment]::NewLine
if ($code -match 'DllImport|Start-Process|Add-Type|System.Windows.Automation|mouse_event|SetCursorPos') {throw 'Desktop API disallowed'}
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.IO;
public class ClockNative {
    public static string mode=Environment.GetEnvironmentVariable("ClockTestMode");
    public static int clicks;
    public static bool minimized=(mode=="min");
    public static IntPtr fg=(IntPtr)4;
    public static string LastBlock="目标位置被遮挡";
    public static bool IsIconic(IntPtr h){return minimized;}
    public static bool ShowWindow(IntPtr h,int cmd){minimized=false;return true;}
    public static bool SetForegroundWindow(IntPtr h) {if(mode=="deny")return false;fg=h;return true;}
    public static IntPtr GetForegroundWindow(){return fg;}
    public static uint GetWindowThreadProcessId(IntPtr h,out uint i){i=(uint)(int)h;return 1;}
    public static bool Idle(uint delay){return mode!="busy";}
    public static bool VisibleArea(IntPtr h,int x,int y,int w,int z){return fg==h && mode!="covered";}
    public static bool SafeClick(IntPtr h,int x,int y,uint idle){
        File.AppendAllText(Environment.GetEnvironmentVariable("ClockClickFile"),x+","+y+Environment.NewLine);
        clicks++;
        return true;
    }
}
'@
. ([scriptblock]::Create($code))
$mode=$env:ClockTestMode
$script:AllowFocus=$true
$script:panelCalls=0
$script:column=0
$script:started=$false
$script:panelReads=0
$script:navReads=0
function Initialize-ClockEnvironment {}
function Get-ClockConfig { [pscustomobject]@{captureMode='auto';requireWifiRange=($mode -ne 'nowifireq')} }
function Get-Process {param($Id,$ErrorAction) [pscustomobject]@{ProcessName='DingTalk'}}
function Test-SessionLocked { $mode -eq 'locked' }
function Initialize-Ocr { if($mode -eq 'missingocr'){throw '无中文 OCR'} }
function Get-WindowRectInfo {param($Handle) [Drawing.Rectangle]::new(0,0,1800,1300)}
function Start-DingTalkProcess {param($WaitSeconds) $script:started=$true; return $true}
function Get-DingTalkMainWindow {
    if ($mode -eq 'noapp' -or ($mode -eq 'launch' -and -not $script:started)) {return $null}
    [pscustomobject]@{Handle=[IntPtr]96;Pid=96;Rect=(Get-WindowRectInfo)}
}
function Confirm-WindowUsable {param($Win) [ClockNative]::minimized=$false; return $Win}
function Find-ClockPanel {
    param($Win)
    $script:panelCalls++
    if ($mode -eq 'route' -and [ClockNative]::clicks -lt 3) { return $null }
    if ($mode -in @('direct','launch') -and [ClockNative]::clicks -lt 1) { return $null }
    if ($mode -eq 'race' -and $script:navReads -eq 0) { return $null }
    if ($mode -in @('unsafe','missingpanel','cancel','paneltext','switched')) { return $null }
    $x=if($mode -eq 'moved' -and $script:panelReads){900}else{1000}
    [pscustomobject]@{Rect=[Drawing.Rectangle]::new($x,20,720,1200)}
}
function Wait-ClockIdle {param($Seconds) return $mode -ne 'busy'}
function Start-Sleep {param($Milliseconds,$Seconds) if($mode -eq 'cancel'){[Threading.Thread]::Sleep(300)}}
function Test-BitmapBlank {param($Bitmap) return $false}
function New-WindowBitmap {param($Handle,$Crop) $script:column=$Crop.X;[Drawing.Bitmap]::new(5,5)}
function New-ScreenBitmap {param($Rect) $script:column=$Rect.X;[Drawing.Bitmap]::new(5,5)}
function Invoke-OcrBitmap {
    param($Bitmap)
    if ($script:column -ge 900) {
        $script:panelReads++
        $x=320;$y=783
        if ($mode -eq 'readfail') {throw '模拟截图识别失败'}
        if ($mode -eq 'delayed' -and $script:panelReads -lt 4) { return $null }
        $btn=if($mode -eq 'out'){'下班打卡'}elseif($mode -eq 'nobutton'){'已打卡 4/4'}elseif($mode -eq 'success'){'上班打卡成功'}elseif($mode -eq 'confirm'){'迟到打卡'}else{'上班打卡'}
        $wifi=if($mode -eq 'wifiout'){'不在考勤范围'}elseif($mode -in @('unknown','nowifireq')){'未显示'}else{'已进入 Wi-Fi 考勤范围'}
        $text=$btn+' '+$wifi
    } else {
        $script:navReads++
        if ($mode -eq 'switched') {[ClockNative]::fg=[IntPtr]8}
        if ($mode -in @('missingpanel','cancel')) {return $null}
        if ($mode -eq 'unsafe') {
            Invoke-ClickAt -Handle ([IntPtr]96) -X 1360 -Y 812 -RequireFront -Bounds (Get-WindowRectInfo)
            throw '禁止直接点击'
        }
        $x=30;$y=200
        $btn='电脑端打卡'
        if ($mode -eq 'paneltext') {$btn='上班打卡'}
        if ($mode -eq 'route'){
            if ([ClockNative]::clicks -eq 0){if($script:column -eq 0){$btn='工作台'}else{return $null}}
            if ([ClockNative]::clicks -eq 1){$btn='考勤打卡'; $y=300}
        }
        $text=$btn
    }
    [pscustomobject]@{Text=$text;Lines=@([pscustomobject]@{Text=$btn;X=$x;Y=$y;W=80;H=18;Items=@()})}
}
