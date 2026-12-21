#requires -Version 5.1
param([switch]$Check)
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
    $wpf = @('/r:System.Xaml.dll','/resource:src\Layout.xaml,Layout.xaml','/resource:src\WindowTest.xaml,WindowTest.xaml')
    foreach ($ref in 'WindowsBase','PresentationCore','PresentationFramework','UIAutomationTypes','UIAutomationClient') {
        $wpf += "/r:$fx\WPF\$ref.dll"
    }
    $model = @('src\Model.cs','src\TaskRegistration.cs')
    $ui = $model + @('src\App.cs','src\Overview.cs','src\Status.cs','src\WindowTest.cs')
    Compile-Desk ($common + $wpf + @('/target:winexe','/main:ClockDesk.App','/out:build\ClockDesk.exe',
        '/win32icon:src\Clock.ico','/win32manifest:src\clock.manifest') + $ui)
    Compile-Desk ($common + @('/target:exe','/out:build\ClockDesk.Tasks.exe') + $model + @('src\TaskCommand.cs'))
    foreach ($file in 'Start-AutoClock.ps1','Test-ClockWindow.ps1','lib\ClockCore.ps1','lib\Client.ps1','lib\Notify.ps1') {
        $source = Join-Path $PSScriptRoot "engine\$file"
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$errors)
        if ($errors) { throw "脚本语法检查失败 $file" }
        [IO.File]::Copy($source,(Join-Path $out $file),$true)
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
        Compile-Desk ($common + $wpf + @('/target:exe','/main:ClockDesk.Desk',"/out:$test\Check.exe") +
            $ui + @('tests\WindowCheck.cs','tests\SchedulerCheck.cs'))
        & "$test\Check.exe"
        if ($LASTEXITCODE -ne 0) { throw '模拟测试失败。' }
        Write-Host "模拟测试已通过。测试输出位于 $test"
    }
} finally { Pop-Location }
