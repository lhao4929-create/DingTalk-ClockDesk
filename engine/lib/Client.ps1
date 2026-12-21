#requires -Version 5.1
# 只匹配本机钉钉客户端，查找过程不会启动任何程序。
function Get-ClockClientFile {
    param([string]$File)
    try {
        if (-not $File -or $File -notmatch '^[A-Za-z]:\\' -or [IO.Path]::GetFileName($File) -ine 'DingTalk.exe') { return }
        if (-not [IO.File]::Exists($File)) { return }
        $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($File)
        if (($v.ProductName -match 'DingTalk|钉钉' -or $v.FileDescription -match 'DingTalk|钉钉') -and
            $v.OriginalFilename -in @('DingTalk.exe','','DingTalk',$null)) {
            return [IO.Path]::GetFullPath($File)
        }
    } catch {}
}

function Resolve-ClockClient {
    param([string]$Preferred='')
    $hit = Get-ClockClientFile $Preferred
    if ($hit) { return $hit }
    foreach ($proc in @(Get-Process -Name DingTalk -ErrorAction SilentlyContinue)) {
        $hit = Get-ClockClientFile $proc.Path
        if ($hit) { return $hit }
    }
    $dirs = [Collections.Generic.List[string]]::new()
    foreach ($base in @('HKCU:\Software','HKLM:\Software','HKLM:\Software\WOW6432Node')) {
        $key = $base + '\Microsoft\Windows\CurrentVersion'
        $app = Get-Item -LiteralPath ($key + '\App Paths\DingTalk.exe') -ErrorAction SilentlyContinue
        if ($app) {
            $hit = Get-ClockClientFile ([string]$app.GetValue('')).Trim('"')
            if ($hit) { return $hit }
        }
        $products = Get-ItemProperty -Path ($key+'\Uninstall\*') -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -match '^(钉钉|DingTalk)' }
        foreach ($product in $products) {
            $hit = Get-ClockClientFile (([string]$product.DisplayIcon -replace ',\s*-?\d+$','').Trim('"'))
            if ($hit) { return $hit }
            if ($product.InstallLocation) { $dirs.Add(([string]$product.InstallLocation).Trim('"')) }
        }
    }
    $parents = @($env:ProgramFiles,[Environment]::GetEnvironmentVariable('ProgramFiles(x86)'),$env:LOCALAPPDATA)
    $parents += @([IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady } | ForEach-Object { $_.Name })
    foreach ($parent in $parents) {
        if (-not $parent) { continue }
        foreach ($name in @('DingDing','DingTalk')) { $dirs.Add([IO.Path]::Combine($parent,$name)) }
    }
    foreach ($dir in $dirs) {
        if ($dir -notmatch '^[A-Za-z]:\\') { continue }
        foreach ($tail in @('main\current_new\DingTalk.exe','main\current\DingTalk.exe','DingTalk.exe')) {
            $hit = Get-ClockClientFile ([IO.Path]::Combine($dir,$tail))
            if ($hit) { return $hit }
        }
    }
    return ''
}
