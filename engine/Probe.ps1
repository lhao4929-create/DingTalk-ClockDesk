#requires -Version 5.1
param([string]$DingPath='', [Parameter(Mandatory=$true)][string]$ResultPath)
$ErrorActionPreference='Stop'
$report = [ordered]@{ok=$true;dingPath='';lines=[Collections.Generic.List[string]]::new()}
function Report([string]$Text,[string]$Kind='通过') {
    $report.lines.Add("[$Kind]  $Text")
    if ($Kind -eq '异常') { $report.ok=$false }
}
try {
    $build = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber
    if ($build -lt 10240) { throw 'Windows version' }
    $ver = if ($build -ge 22000) { '11' } else { '10' }
    Report ('Windows {0}   ·   Windows PowerShell {1}' -f $ver,$PSVersionTable.PSVersion.ToString(2))
} catch { Report '请使用 Windows 10 或 11 和 Windows PowerShell 5.1。' '异常' }
try {
    foreach ($rel in @('Start-AutoClock.ps1','Test-ClockWindow.ps1','lib\ClockCore.ps1','lib\Notify.ps1','lib\Client.ps1')) {
        $f = Join-Path $PSScriptRoot $rel
        if (-not [IO.File]::Exists($f)) { throw 'missing' }
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($f,[ref]$null,[ref]$errors)
        if ($errors) { throw 'syntax' }
    }
    Report '打卡、窗口识别测试与通知脚本完整'
} catch { Report '安装包组件不完整，请重新复制安装包。' '异常' }
try {
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing,System.Windows.Forms
    $release = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -Name Release).Release
    if ([int]$release -lt 528040) { throw 'Requires .NET Framework 4.8' }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ProbeDisplay {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
}
'@
    Report '.NET Framework、桌面识别和系统托盘组件可用'
} catch { Report '请检查 .NET Framework 4.8、桌面组件和 PowerShell 运行权限。' '异常' }
try {
    [void][ProbeDisplay]::SetProcessDPIAware()
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $dpi=[ProbeDisplay]::GetDpiForSystem()
    $dims = '主屏 {0} × {1}   ·   缩放 {2}%' -f $screen.Width,$screen.Height,([Math]::Round(100*$dpi/96))
    if ($screen.Width -lt 1200 -or $screen.Height -lt 800) { Report ($dims+'，请检查面板是否显示完整。') '提示' }
    else { Report $dims }
} catch { Report '无法检测屏幕尺寸，使用时请确保打卡按钮可见。' '提示' }
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null
    [Windows.Globalization.Language,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null
    $lang = New-Object Windows.Globalization.Language('zh-Hans-CN')
    if (-not [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)) { throw 'ocr' }
    Report '简体中文文字识别引擎可用'
} catch { Report '未能加载中文 OCR，请在 Windows 语言设置中安装简体中文识别组件。' '异常' }
try {
    . (Join-Path $PSScriptRoot 'lib\Client.ps1')
    $hit = Resolve-ClockClient -Preferred $DingPath
    if ($hit) {
        $report.dingPath=$hit
        $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($hit).FileVersion
        Report ('已找到钉钉客户端  '+$version)
    } else { Report '找不到钉钉，请安装客户端或点击「选择钉钉」。' '异常' }
} catch { Report '自动查找失败，请手动选择 DingTalk.exe。' '异常' }
if (Get-Process -Name DingTalk -ErrorAction SilentlyContinue) { Report '检测到钉钉进程，请自行确认登录状态。' '提示' }
else { Report '钉钉未运行，开启打卡前请先登录。' '提示' }
try {
    $service=New-Object -ComObject Schedule.Service
    $service.Connect()
    $folder=$service.GetFolder('\')
    if ($null -eq $folder) { throw 'task' }
    Report 'Windows 计划任务服务可连接，安装时将核对写入权限。'
} catch { Report '无法连接计划任务服务，请检查服务及当前账户权限。' '异常' }
try {
    $shell=New-Object -ComObject WScript.Shell
    if (-not [Environment]::GetFolderPath('DesktopDirectory')) { throw 'desktop' }
    Report '当前账户可使用桌面快捷方式组件'
} catch { Report '无法创建桌面快捷方式，请检查 Windows 脚本宿主和桌面路径。' '异常' }
[IO.File]::WriteAllText($ResultPath,($report | ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
