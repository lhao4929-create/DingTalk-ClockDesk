#requires -Version 5.1
# Notify.ps1 - 托盘气泡通知（独立进程运行，不阻塞主程序）
param(
    [string]$Title = '钉钉自动打卡',
    [string]$Message = '',
    [ValidateSet('info', 'warn', 'error')][string]$Kind = 'info',
    [int]$Seconds = 15
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$icon = [System.Drawing.SystemIcons]::Information
switch ($Kind) {
    'warn' { $icon = [System.Drawing.SystemIcons]::Warning }
    'error' { $icon = [System.Drawing.SystemIcons]::Error }
}

$ni = New-Object System.Windows.Forms.NotifyIcon
try {
    $ni.Icon = $icon
    $ni.Text = $Title
    $ni.BalloonTipTitle = $Title
    $ni.BalloonTipText = $Message
    $ni.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::Info
    $ni.Visible = $true
    $ni.ShowBalloonTip([Math]::Max(5, $Seconds) * 1000)
    Start-Sleep -Seconds ([Math]::Max(5, $Seconds))
}
finally {
    $ni.Visible = $false
    $ni.Dispose()
}
