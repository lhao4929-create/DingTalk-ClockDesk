#requires -Version 5.1
# 手动窗口测试。独立进程，只加载窗口库，不执行排班或写入打卡状态。
param([Parameter(Mandatory)][guid]$RunId)

$ErrorActionPreference = 'Stop'
$stream = [IO.StreamWriter]::new([Console]::OpenStandardOutput(),[Text.UTF8Encoding]::new($false))
$stream.AutoFlush = $true
$stage = 1
$cancel = $null
$lock = $null
$ownsLock = $false
$original = [IntPtr]::Zero
$target = [IntPtr]::Zero
$result = 1

function Report-Step([int]$Index, [string]$Status, [string]$Detail) {
    $script:stage = $Index
    $stream.WriteLine(('TEST|{0}|{1}|{2}' -f $Index,$Status,($Detail -replace '[\r\n|]+',' ')))
}

function Confirm-TestActive {
    if ($cancel.WaitOne(0)) { throw '已取消测试' }
    if (Test-SessionLocked) { throw '屏幕已锁定，请解锁后重试' }
    if ($script:target -ne [IntPtr]::Zero -and [ClockNative]::GetForegroundWindow() -ne $script:target) {
        throw '钉钉已离开前台，请保持主窗口可见后重试'
    }
}

try {
    $cancel = [Threading.EventWaitHandle]::OpenExisting('Local\ClockDeskTest-' + $RunId.ToString('N'))
    Report-Step 1 run '正在查找钉钉主窗口…'
    . (Join-Path $PSScriptRoot 'lib\ClockCore.ps1')
    Initialize-ClockEnvironment
    $script:isDry = $true
    $script:QuietMode = $true
    $script:entries = @()

    # 测试进度只发给当前界面，不混入正式日志。
    function Write-ClockLog([string]$Message, [string]$Level) {
        if ($script:stage -eq 3 -and $Message -match '^导航已点击「(工作台|考勤打卡|电脑端打卡)」') {
            $script:entries += $Matches[1]
        } elseif ($script:stage -eq 3 -and $Message -match '^打开面板：(.+)$') {
            Report-Step 3 run $Matches[1]
        } elseif ($script:stage -eq 4 -and $Message -match '^识别面板失败') {
            $script:readError = $Message
        }
    }

    # 只有导航函数能使用原有的受保护点击。禁止面板内的任何操作，包括关闭和确认。
    $script:guardedNavigation = (Get-Command Invoke-ClickAt -CommandType Function).ScriptBlock
    function Invoke-ClickAt {
        param([int]$X, [int]$Y, [IntPtr]$Handle, $Bounds, [switch]$Optional, [switch]$RequireFront, $PanelRect)
        $caller = (Get-PSCallStack)[1]
        $argsIn = $caller.InvocationInfo.BoundParameters
        if ($script:stage -ne 3 -or $caller.Command -ne 'Invoke-OcrClick' -or
            $argsIn['Keyword'] -notin @('工作台','考勤打卡','电脑端打卡') -or
            -not $RequireFront -or $Optional -or $PanelRect -or $Handle -ne $script:target -or
            -not $argsIn['Rect'].Contains($X,$Y)) { throw '测试只允许打开考勤导航入口' }
        $script:checkingEntry = $true
        try { & $script:guardedNavigation @PSBoundParameters }
        finally { $script:checkingEntry = $false }
    }
    $script:CheckPlan = {
        Confirm-TestActive
        if ($script:checkingEntry) {
            $current = Get-DingTalkMainWindow
            if (-not $current -or $current.Handle -ne $script:target -or (Find-ClockPanel -Win $current)) {
                throw '窗口或面板已变化，已停止导航'
            }
        }
    }

    $lock = [Threading.Mutex]::new($false,'Global\DingTalkAutoClockPunch')
    try { $ownsLock = $lock.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $ownsLock = $true }
    if (-not $ownsLock) { throw '打卡任务或其他测试正在运行，请稍后再试' }
    Confirm-TestActive
    $cfg = Get-ClockConfig
    $capture = if ($cfg.captureMode) { [string]$cfg.captureMode } else { 'auto' }
    $original = [ClockNative]::GetForegroundWindow()
    $win = Get-DingTalkMainWindow
    $action = '已找到钉钉主窗口'
    if (-not $win) {
        Report-Step 1 run '正在唤起钉钉，请确认已登录…'
        if (-not (Wait-ClockIdle -Seconds 4)) { throw '键鼠正在使用，请短暂留出鼠标后重试' }
        Confirm-TestActive
        [void](Start-DingTalkProcess -WaitSeconds 3)
        for ($i=0; $i -lt 30; $i++) {
            Confirm-TestActive
            $win = Get-DingTalkMainWindow
            if ($win) { break }
            Start-Sleep -Milliseconds 500
        }
        $action = '已唤起钉钉主窗口'
    } elseif ([ClockNative]::IsIconic($win.Handle)) { $action = '已找到最小化的主窗口' }
    if (-not $win) { throw '找不到主窗口，请打开钉钉并确认已登录' }
    Report-Step 1 pass $action

    Report-Step 2 run '正在还原窗口并验证前台焦点…'
    Confirm-TestActive
    $win = Confirm-WindowUsable -Win $win
    if (-not $win) { throw '无法还原钉钉主窗口，请检查窗口大小或键鼠占用' }
    Confirm-TestActive
    if (-not (Show-DingTalkWindow -Win $win)) { throw '未能切到前台，请检查弹窗和键鼠占用' }
    $target = $win.Handle
    $script:AllowFocus = $false
    Confirm-TestActive
    $bounds = Get-WindowRectInfo -Handle $target
    if (-not $bounds) { throw '无法读取钉钉窗口尺寸' }
    Report-Step 2 pass ('钉钉已在前台  ·  {0} × {1}' -f $bounds.Width,$bounds.Height)

    Report-Step 3 run '正在查找考勤面板…'
    $panelInfo = '面板已打开，跳过导航'
    if (-not (Find-ClockPanel -Win $win)) {
        Report-Step 3 run '正在识别工作台和考勤入口…'
        $script:isDry = $false
        try { $opened = Open-ClockPage -Win $win -TimeoutSeconds 40 }
        finally { $script:isDry = $true }
        Confirm-TestActive
        if (-not $opened) { throw ('未打开考勤面板。' + $script:PanelError) }
        if ($script:entries.Count) { $panelInfo = $script:entries -join ' → ' }
    }
    Confirm-TestActive
    Report-Step 3 pass $panelInfo

    Report-Step 4 run '正在截取面板并识别中文…'
    [void](Initialize-Ocr)
    $state = $null
    $script:readError = ''
    for ($i=0; $i -lt 6; $i++) {
        if ($i) { Start-Sleep -Milliseconds 900 }
        Confirm-TestActive
        $win = Get-DingTalkMainWindow
        if (-not $win -or $win.Handle -ne $target) { throw '主窗口已改变，请重试' }
        $state = Get-ClockPanelState -Win $win -CaptureMode $capture
        if (-not $state) { continue }
        $wifi = Test-WifiInRange -Text $state.Text
        $hit = Find-OcrKeyword -Ocr $state -Keywords @('上班打卡','下班打卡')
        if ($state.Text -match '打卡成功|迟到打卡' -or ($hit -and ($null -ne $wifi -or -not $cfg.requireWifiRange))) { break }
    }
    Confirm-TestActive
    if (-not $state) {
        if ($script:readError) { throw $script:readError }
        throw '未读到打卡页，请确认面板已加载且没有遮挡'
    }
    Report-Step 4 pass ('{0} × {1}  ·  已识别 {2} 行文字' -f $state.Rect.Width,$state.Rect.Height,$state.Lines.Count)
    if ($wifi -eq $true) { Report-Step 5 pass '钉钉显示已进入考勤范围' }
    elseif ($wifi -eq $false) { Report-Step 5 warn '当前不在考勤范围内，请检查 Wi-Fi' }
    elseif (-not $cfg.requireWifiRange) { Report-Step 5 skip '当前设置不要求验证考勤范围' }
    else { Report-Step 5 warn '页面未显示明确的 Wi-Fi 范围提示' }

    # 到此仅检查文字、坐标、可见性，绝不把按钮位置交给鼠标操作。
    Report-Step 6 run '正在核对按钮位置和遮挡…'
    if ($state.Text -match '打卡成功|迟到打卡') { Report-Step 6 warn '页面有结果或确认弹窗，请关闭后重试' }
    elseif (-not $hit) { Report-Step 6 warn '未显示上下班按钮，可能已打卡或尚未开放' }
    else {
        $x = [int]($state.Rect.X + $hit.CX)
        $y = [int]($state.Rect.Y + $hit.CY)
        $panel = Find-ClockPanel -Win $win
        Confirm-TestActive
        if (-not $panel -or $state.Handle -ne $target -or (Get-WindowRectInfo -Handle $target) -ne $state.Bounds -or
            [int]$panel.Rect.X -ne $state.Rect.X -or [int]$panel.Rect.Y -ne $state.Rect.Y -or
            [int]$panel.Rect.Width -ne $state.Rect.Width -or [int]$panel.Rect.Height -ne $state.Rect.Height -or
            -not $state.Rect.Contains($x,$y) -or -not $state.Bounds.Contains($x,$y)) { throw '窗口或按钮位置已改变，请重试' }
        if (-not [ClockNative]::VisibleArea($target,$x-8,$y-8,17,17)) { throw '按钮被遮挡，请移开其他窗口再试' }
        Report-Step 6 pass ('已定位「{0}」  ·  坐标 ({1}, {2})' -f $hit.Text,$x,$y)
    }
    $result = 0
} catch {
    Report-Step $stage fail $_.Exception.Message
} finally {
    if ($ownsLock) {
        try {
            if ($target -ne [IntPtr]::Zero -and [ClockNative]::GetForegroundWindow() -eq $target -and [ClockNative]::Idle(300)) {
                Restore-Foreground $original
            }
        } finally { $lock.ReleaseMutex() }
    }
    if ($lock) { $lock.Dispose() }
    if ($cancel) { $cancel.Dispose() }
    $stream.Dispose()
}
exit $result
