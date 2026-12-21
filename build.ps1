#requires -Version 5.1
param([switch]$Check,[switch]$Release)
$ErrorActionPreference = 'Stop'
$fx = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
if (-not (Test-Path -LiteralPath "$fx\csc.exe")) { $fx = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319' }
if (-not (Test-Path -LiteralPath "$fx\csc.exe")) { throw '未找到 .NET Framework C# 编译器。' }
$out = Join-Path $PSScriptRoot 'build'
$config = Join-Path $out 'config\settings.json'
if ((Test-Path -LiteralPath $config) -and (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($config))).enabled) {
    throw '请先在今日概览暂停自动打卡，再更新程序。'
}
function Compile-Desk([string[]]$Options) {
    & "$fx\csc.exe" @Options
    if ($LASTEXITCODE -ne 0) { throw '编译失败。更新前请退出已打开的助手。' }
}
Push-Location -LiteralPath $PSScriptRoot
try {
    foreach ($dir in @("$out\lib","$out\config")) { [void][IO.Directory]::CreateDirectory($dir) }
    $common = @('/nologo','/codepage:65001','/optimize+','/platform:anycpu','/r:Microsoft.CSharp.dll',
        '/r:System.Web.Extensions.dll','/r:System.Xml.Linq.dll')
    $wpf = @('/r:System.Xaml.dll','/r:System.Windows.Forms.dll','/r:System.Drawing.dll',
        '/resource:src\Layout.xaml,Layout.xaml','/resource:src\WindowTest.xaml,WindowTest.xaml')
    foreach ($ref in 'WindowsBase','PresentationCore','PresentationFramework','UIAutomationTypes','UIAutomationClient') {
        $wpf += "/r:$fx\WPF\$ref.dll"
    }
    $model = @('src\Model.cs','src\TaskRegistration.cs')
    $ui = $model + @('src\App.cs','src\Overview.cs','src\Status.cs','src\WindowTest.cs','src\Tray.cs')
    $runtime = @('Start-AutoClock.ps1','Test-ClockWindow.ps1','lib\ClockCore.ps1','lib\Client.ps1','lib\Notify.ps1')
    $embedded = @('/resource:src\Installer.xaml,Installer.xaml','/resource:settings.example.json,defaults.json')
    foreach ($file in ($runtime + 'Probe.ps1')) {
        $name = [IO.Path]::GetFileName($file)
        $embedded += "/resource:engine\$file,$name"
        $source = Join-Path $PSScriptRoot "engine\$file"
        if ([BitConverter]::ToString([IO.File]::ReadAllBytes($source),0,3) -ne 'EF-BB-BF') {
            throw "Windows PowerShell 5.1 需要带 BOM 的 UTF-8 文件。请检查 $file"
        }
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$errors)
        if ($errors) { throw "脚本语法检查失败 $file" }
    }
    Compile-Desk ($common + $wpf + @('/target:winexe','/main:ClockDesk.App','/out:build\ClockDesk.exe',
        '/win32icon:src\Clock.ico','/win32manifest:src\clock.manifest') + $ui)
    Compile-Desk ($common + @('/target:exe','/out:build\ClockDesk.Tasks.exe') + $model + @('src\TaskCommand.cs'))
    foreach ($file in $runtime) {
        [IO.File]::Copy((Join-Path $PSScriptRoot "engine\$file"),(Join-Path $out $file),$true)
    }
    if (-not (Test-Path -LiteralPath $config)) {
        [IO.File]::Copy((Join-Path $PSScriptRoot 'settings.example.json'),$config)
    }
    if (-not (Test-Path -LiteralPath "$out\state.json")) { [IO.File]::WriteAllText("$out\state.json",'{}') }
    Write-Host '构建完成。程序位于 build\ClockDesk.exe，本次构建未注册计划任务。'
    if ($Check) {
        $test = Join-Path $out ('tests\' + [guid]::NewGuid().ToString('N'))
        foreach ($dir in @("$test\lib","$test\config")) { [void][IO.Directory]::CreateDirectory($dir) }
        [IO.File]::Copy((Join-Path $PSScriptRoot 'tests\FakeWindow.ps1'),"$test\lib\ClockCore.ps1")
        [IO.File]::Copy((Join-Path $PSScriptRoot 'settings.example.json'),"$test\config\settings.json")
        [IO.File]::Copy("$out\Test-ClockWindow.ps1","$test\Test-ClockWindow.ps1")
        [IO.File]::WriteAllText("$test\state.json",'{}')
        Compile-Desk ($common + $wpf + $embedded + @('/target:exe','/main:ClockDesk.Desk',"/out:$test\Check.exe") +
            $ui + @('src\Installer.cs','tests\WindowCheck.cs','tests\SchedulerCheck.cs','tests\TrayCheck.cs','tests\PackageCheck.cs'))
        & "$test\Check.exe"
        if ($LASTEXITCODE -ne 0) { throw '模拟测试失败。' }
        Write-Host "模拟测试已通过。测试输出位于 $test"
    }
    if ($Release) {
        $releaseDir=Join-Path $out 'release'
        [void][IO.Directory]::CreateDirectory($releaseDir)
        Compile-Desk ($common + $wpf + $embedded +
            @('/target:winexe','/main:ClockDesk.Portable','/win32icon:src\Clock.ico','/win32manifest:src\clock.manifest',
            '/out:build\release\DingTalk-ClockDesk-Setup.exe') + $ui + 'src\Installer.cs')
        Write-Host "单文件安装程序已生成。目录为 $releaseDir"
    }
} finally { Pop-Location }
