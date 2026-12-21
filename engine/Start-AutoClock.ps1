#requires -Version 5.1
<#
  Start-AutoClock.ps1 - 钉钉自动打卡执行器（每次只处理一个打卡点）

  两阶段执行：
    阶段一（轻打扰模式在临近目标时准备）：启动钉钉 → 打开打卡面板 → 确认 Wi-Fi 考勤范围 → 预定位按钮
    阶段二（按随机或固定偏移执行）：抓图复核 → 点击打卡 → 校验结果 → 截图留证

  常用命令：
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Start-AutoClock.ps1 -Preflight
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Start-AutoClock.ps1 -Slot am-in -DryRun
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Start-AutoClock.ps1 -Slot pm-out -Manual -Force
#>
param(
    [string]$Slot = '',
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Manual,
    [switch]$Preflight,
    [switch]$NoNotify
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = $PSScriptRoot
. (Join-Path $ProjectRoot 'lib\ClockCore.ps1')
Initialize-ClockEnvironment

function Send-Alert {
    param([string]$Message, [ValidateSet('info', 'warn', 'error')][string]$Kind = 'info')
    if ($NoNotify) { return }
    Send-ClockNotification -Title '钉钉自动打卡' -Message $Message -Kind $Kind
}

function Fail-Slot {
    param([string]$Note, [string]$Alert)
    Write-ClockLog ('打卡失败：' + $Note) 'ERROR'
    if ($Alert) { Send-Alert $Alert 'error' }
    Set-SlotDone -State $state -DateKey $dateKey -SlotId $punch.Id -Status 'fail' -Note $Note
    exit 1
}

function Complete-ClockSlot {
    param([string]$Note)
    Set-SlotDone -State $state -DateKey $dateKey -SlotId $punch.Id -Status 'ok' -Note $Note
    if ($cfg.notifyOnSuccess) { Send-Alert ('{0} 已确认打卡。' -f $punch.Label) 'info' }
    if ($cfg.closeAfterPunch -ne $false) {
        try { Close-ClockUi -Cleanup -Minimize:([bool]$cfg.minimizeAfterPunch) }
        catch { Write-ClockLog '已保留当前钉钉窗口' 'INFO' }
    }
    exit 0
}

try { $cfg = Get-ClockConfig }
catch {
    Write-ClockLog ('配置读取失败：' + $_.Exception.Message) 'ERROR'
    Send-Alert ('配置读取失败：' + $_.Exception.Message) 'error'
    exit 1
}

$script:QuietMode = $cfg.quietMode -ne $false
$script:AllowFocus = $cfg.bringToFront -ne $false
$now = Get-Date
$dateKey = $now.ToString('yyyy-MM-dd')
$isDry = [bool]($DryRun -or $cfg.dryRun)
$captureMode = if ($cfg.captureMode) { [string]$cfg.captureMode } else { 'auto' }
$leadSeconds = if ($null -ne $cfg.prepLeadSeconds) { [int]$cfg.prepLeadSeconds } else { 90 }
$offsetSeconds = if ($null -ne $cfg.offsetSeconds) { [int]$cfg.offsetSeconds } else { 2 }
$windowSeconds = if ($cfg.windowSeconds) { [int]$cfg.windowSeconds } else { 300 }

Write-ClockLog ('=== 启动 Slot="{0}" DryRun={1} Manual={2} Preflight={3} 准备提前={4}s 准点偏移=+{5}s ===' -f $Slot, $isDry, $Manual, $Preflight, $leadSeconds, $offsetSeconds)

# ---------------------------------------------------------------- 预检模式
if (-not $cfg.enabled -or (Get-DayKind -Config $cfg -Day $now) -ne 'workday') {
    Write-ClockLog '自动打卡已暂停或今天休息，跳过' 'INFO'
    exit 0
}
if ($isDry) {
    $view = Get-DingTalkMainWindow
    $probe = if ($view) { Get-ClockPanelState -Win $view -CaptureMode $captureMode }
    Write-ClockLog $(if ($probe) { '只读试运行：已识别面板，未点击' } else { '只读试运行：面板未打开或不可读，未点击' }) 'DRYRUN'
    exit 0
}
if ($Preflight -and $script:QuietMode) {
    # 静默检查不启动客户端、不点导航、不改变窗口。
    if (Test-SessionLocked) { Send-Alert '屏幕已锁定，请在打卡前解锁。' 'warn' }
    elseif (-not (Get-Process -Name DingTalk -ErrorAction SilentlyContinue)) {
        Send-Alert '钉钉尚未运行，请提前打开并确认已登录。' 'warn'
    }
    Write-ClockLog '轻打扰预检结束' 'INFO'
    exit 0
}
if ($Preflight) {
    $win = Get-DingTalkMainWindow
    if (-not $win) {
        Write-ClockLog '预检：未找到钉钉主窗口（未运行或收在托盘），启动并等待' 'WARN'
        if (Start-DingTalkProcess) { Write-ClockLog '预检：钉钉窗口已就绪' 'OK' }
        $win = Get-DingTalkMainWindow
    }
    if (-not $win) {
        Write-ClockLog '预检：钉钉窗口起不来（可能需要扫码登录）' 'ERROR'
        Send-Alert '钉钉没能启动或需要重新登录，自动打卡会失败，请手动打开钉钉登录一次。' 'error'
        exit 1
    }
    $win = Confirm-WindowUsable -Win $win
    if (-not (Find-ClockPanel -Win $win)) {
        Write-ClockLog '预检：打卡面板未打开，尝试自动打开' 'WARN'
        if (Open-ClockPage -Win $win) { Write-ClockLog '预检：打卡面板已打开' 'OK' }
        else {
            Write-ClockLog '预检：无法自动打开打卡面板' 'ERROR'
            Send-Alert '钉钉「考勤打卡」页面没打开，请手动打开一次钉钉的电脑端打卡，否则到点无法自动打卡。' 'error'
            exit 1
        }
    }
    else { Write-ClockLog '预检：打卡面板正常' 'OK' }

    if (Test-SessionLocked) {
        Write-ClockLog '预检：屏幕已锁定（锁屏时无法模拟点击）' 'WARN'
        Send-Alert '电脑处于锁屏状态，锁屏时无法自动打卡，请保持解锁。' 'warn'
    }
    exit 0
}

# ---------------------------------------------------------------- 选打卡点
$punches = @(Get-TodayPunches -Config $cfg -Now $now)
if ($punches.Count -eq 0) {
    Write-ClockLog ('{0} 不在工作日排班内（周末/节假日/未启用），跳过' -f $dateKey)
    exit 0
}
if ([string]::IsNullOrEmpty($Slot)) {
    $Slot = (@($punches | Sort-Object -Property @{ Expression = { [Math]::Abs(($_.Time - $now).TotalSeconds) } })[0]).Id
    Write-ClockLog ('未指定 -Slot，自动选中最近打卡点：' + $Slot)
}
$punch = @($punches | Where-Object { $_.Id -eq $Slot })[0]
if (-not $punch) {
    Write-ClockLog ('配置里没有打卡点：' + $Slot) 'ERROR'
    exit 1
}

$advance = if ($null -ne $punch.Advance) { [int]$punch.Advance } else { 0 }
# 随机偏移：上班卡在上班前随机提前，下班卡在下班后随机延后（避免每天固定时间点）
$rand = $cfg.randomize
if ($rand -and $rand.enabled) {
    if ($punch.Expect -eq 'in') {
        $maxEarly = if ($rand.inEarlyMaxSeconds) { [int]$rand.inEarlyMaxSeconds } else { 300 }
        # 留 5 秒余量，避免恰好随机到 0 秒时因操作耗时打成迟到
        $minEarly = [Math]::Min(5, $maxEarly)
        $early = Get-Random -Minimum $minEarly -Maximum ($maxEarly + 1)
        $punchAt = $punch.Time.AddSeconds(-$early)
        $punchDesc = ('随机提前 {0} 秒（{1}~{2}）' -f $early, $minEarly, $maxEarly)
    }
    else {
        $maxLate = if ($rand.outLateMaxSeconds) { [int]$rand.outLateMaxSeconds } else { 300 }
        $late = Get-Random -Minimum 0 -Maximum ($maxLate + 1)
        $punchAt = $punch.Time.AddSeconds($late)
        $punchDesc = ('随机延后 {0} 秒（0~{1}）' -f $late, $maxLate)
    }
}
else {
    $punchAt = $punch.Time.AddSeconds(-$advance).AddSeconds($offsetSeconds)
    $punchDesc = if ($advance -gt 0) { '提前 {0} 秒' -f $advance } else { '准点' }
}
$warmup = $leadSeconds
if ($script:QuietMode) {
    $cold = -not (Get-Process -Name DingTalk -ErrorAction SilentlyContinue)
    $warmup = [Math]::Max($leadSeconds, $(if ($cold) { 90 } else { 65 }))
}
$prepAt = $punchAt.AddSeconds(-$warmup)
$deadline = $punch.Time.AddSeconds($windowSeconds)
Write-ClockLog ('本打卡点：计划 {0:HH:mm}，{1}，目标时刻 {2:HH:mm:ss}，计划准备 {3:HH:mm:ss}' -f $punch.Time, $punchDesc, $punchAt, $prepAt) 'INFO'

$state = Read-ClockState
if ((Test-SlotDone -State $state -DateKey $dateKey -SlotId $punch.Id) -and -not $Force) {
    Write-ClockLog ('{0}（{1:HH:mm}）今天已成功打卡，跳过；要重打请加 -Force' -f $punch.Label, $punch.Time) 'OK'
    exit 0
}
if (-not $Manual) {
    if ((Get-Date) -gt $deadline) {
        Write-ClockLog ('已过打卡窗口（截止 {0:HH:mm:ss}），为避免打出异常卡不自动执行' -f $deadline) 'WARN'
        Send-Alert ('{0} 已错过自动打卡窗口（截止 {1:HH:mm}），请手动补卡。' -f $punch.Label, $deadline) 'warn'
        exit 2
    }
}

# 按目标准备时刻唤醒，冷启动和 OCR 额外留出时间。等待期间不占用鼠标或互斥锁。
if (-not $Manual -and $script:QuietMode) {
    $delay = ($prepAt - (Get-Date)).TotalSeconds
    if ($delay -gt 0) { Start-Sleep -Seconds ([int][Math]::Ceiling($delay)) }
}

# 多个计划任务可能同时被唤醒（例如睡眠期间错过多次触发，开机一起补偿），
# 同时抢钉钉窗口会互相踩掉，这里保证同一时刻只有一个打卡进程在操作界面
try {
    $script:PunchMutex = New-Object System.Threading.Mutex($false, 'Global\DingTalkAutoClockPunch')
    $hasLock = $false
    try { $hasLock = $script:PunchMutex.WaitOne(30000) }
    catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
    if (-not $hasLock) {
        Write-ClockLog '等待 30 秒仍未取得执行权（另一个打卡进程占着），本次跳过' 'WARN'
        exit 2
    }
    Write-ClockLog '已取得执行权，开始操作界面' 'INFO'
}
catch { Write-ClockLog ('执行锁不可用：' + $_.Exception.Message) 'ERROR'; exit 2 }

$script:CheckPlan = {
    $current = Get-Date
    $saved = Get-ClockConfig
    $slotNow = @($saved.punches | Where-Object { $_.id -eq $punch.Id })[0]
    if ($current.Date -ne $script:now.Date -or (-not $script:Manual -and $current -gt $script:deadline) -or
        -not $saved.enabled -or $saved.dryRun -or
        (Get-DayKind -Config $saved -Day $current) -ne 'workday' -or
        -not $slotNow -or $slotNow.time -ne $punch.Time.ToString('HH:mm') -or $slotNow.expect -ne $punch.Expect) {
        Write-ClockLog '排班已修改、自动打卡已暂停或已过执行时间，取消本次操作' 'WARN'
        exit 0
    }
    $script:QuietMode = $saved.quietMode -ne $false
    $script:AllowFocus = $saved.bringToFront -ne $false
    if (-not $Force -and (Test-SlotDone -State (Read-ClockState) -DateKey $dateKey -SlotId $punch.Id)) {
        Write-ClockLog '记录已更新，避免重复操作' 'OK'
        exit 0
    }
}
$fgBeforePrep = [ClockNative]::GetForegroundWindow()
$preparing = $true
try {
& $script:CheckPlan
if (Test-SessionLocked) { Fail-Slot '屏幕已锁定' '无法操作钉钉，请在解锁后核实打卡状态。' }

# ================================================================ 阶段一：提前准备
Write-ClockLog ('--- 阶段一 · 提前准备（{0:HH:mm:ss} 点击，现在开始就位）---' -f $punchAt) 'INFO'

# 钉钉没运行、或只有进程没有窗口（收在托盘），统一走“启动并等窗口出现”
$win = Get-DingTalkMainWindow
$script:OpenedByClock = -not $win -or [ClockNative]::IsIconic($win.Handle)
if (-not $win) {
    if ($script:QuietMode -and -not (Wait-ClockIdle -Seconds 15)) { throw '键鼠持续占用，未能打开钉钉' }
    & $script:CheckPlan
    Write-ClockLog '未找到钉钉主窗口（未运行或收在托盘），尝试启动并等待窗口' 'WARN'
    if (-not (Start-DingTalkProcess)) {
        Fail-Slot '钉钉未能启动或未登录' ('{0} 打卡失败：钉钉没有起来（可能需要手动扫码登录），请手动打开钉钉后补卡。' -f $punch.Label)
    }
    $win = Get-DingTalkMainWindow
}
if (-not $win) { Fail-Slot '未找到钉钉主窗口' ('{0} 打卡失败：未找到钉钉窗口。' -f $punch.Label) }
$win = Confirm-WindowUsable -Win $win
if (-not $win) { Fail-Slot '未找到钉钉主窗口' ('{0} 打卡失败：未找到钉钉窗口。' -f $punch.Label) }

if (-not (Find-ClockPanel -Win $win)) {
    Write-ClockLog '打卡面板未打开，自动打开' 'WARN'
    if (-not (Open-ClockPage -Win $win)) {
        $why = if ($script:PanelError) { $script:PanelError } else { '未找到电脑端打卡面板' }
        Fail-Slot ('打开面板失败：'+$why) ('{0} 打卡面板未打开，请在钉钉核实。' -f $punch.Label)
    }
    $win = Confirm-WindowUsable -Win (Get-DingTalkMainWindow)
}
# 上一次打卡后钉钉会弹「打卡成功」模态卡片挡住打卡按钮；实测点卡片上的 × 无效，
# 可靠做法是关掉整个打卡面板再重新打开（新面板直接落在打卡页）
try {
    $probe0 = Get-ClockPanelState -Win $win -CaptureMode $captureMode
    if ($probe0 -and $probe0.Text -match '打卡成功') {
        Write-ClockLog '检测到「打卡成功」结果卡片挡住按钮，关闭面板并重新打开' 'INFO'
        $cx = [int]($probe0.Rect.X + $probe0.Rect.Width - 46)
        $cy = [int]($probe0.Rect.Y + 48)
        Invoke-ClickAt -X $cx -Y $cy -Handle $probe0.Handle -Bounds $probe0.Bounds -PanelRect $probe0.Rect
        Start-Sleep -Milliseconds 1500
        $win = Get-DingTalkMainWindow
        if ($win -and -not (Find-ClockPanel -Win $win)) {
            [void](Open-ClockPage -Win $win)
            Start-Sleep -Seconds 1
        }
        $win = Get-DingTalkMainWindow
        if (-not $win) { Fail-Slot '重开面板后窗口丢失' ('{0} 打卡失败：钉钉窗口丢失。' -f $punch.Label) }
    }
}
catch { Write-ClockLog $_.Exception.Message 'WARN'; $probe0 = $null }

# 复用刚才的识别结果，避免对同一帧重复执行 OCR。
try {
    $pre = if ($probe0 -and $probe0.Text -notmatch '打卡成功') { $probe0 }
           else { Get-ClockPanelState -Win $win -CaptureMode $captureMode }
    if ($pre) {
        # 先看钉钉上这个打卡点是不是已经打过了（比如手机上急速打卡），已经打过就完全不点
        $preSlot = Get-SlotPunchState -PanelState $pre -SlotTime $punch.Time.ToString('HH:mm')
        Write-ClockLog ('准备体检：「{0:HH:mm}」卡片状态 = {1}' -f $punch.Time, $(if ($preSlot) { $preSlot } else { '未识别' })) 'INFO'
        if ($preSlot -eq 'done' -and -not $Force) {
            Write-ClockLog ('钉钉上「{0} {1:HH:mm}」已打卡（可能是手机急速打卡），本次不再点击' -f $punch.Label, $punch.Time) 'OK'
            Complete-ClockSlot '钉钉已显示已打卡，未点击'
        }
        if ($cfg.requireWifiRange -and (Test-WifiInRange -Text $pre.Text) -ne $true) {
            Write-ClockLog '准备体检：未检测到「已进入 Wi-Fi 考勤范围」' 'WARN'
            Send-Alert ('{0} 即将打卡，但没检测到公司 Wi-Fi 考勤范围，请检查网络。' -f $punch.Label) 'warn'
        }
        else { Write-ClockLog '准备体检：Wi-Fi 考勤范围正常' 'OK' }

        $preHit = $null
        foreach ($tk in $punch.Tokens) {
            $preHit = Find-OcrKeyword -Ocr $pre -Keywords @($tk)
            if ($preHit) { break }
        }
        if ($preHit) {
            Write-ClockLog ('准备体检：已定位按钮「{0}」，到点即可点击' -f $preHit.Text) 'OK'
        }
        else {
            Write-ClockLog '准备体检：页面上看不到目标按钮，关闭并重开打卡面板' 'WARN'
            if ($win) { Close-ClockUi -Win $win }
            $win = Confirm-WindowUsable -Win (Get-DingTalkMainWindow)
            if ($win -and -not (Find-ClockPanel -Win $win)) { [void](Open-ClockPage -Win $win) }
            Start-Sleep -Seconds 1
        }
    }
}
catch { Write-ClockLog ('准备体检异常：' + $_.Exception.Message) 'WARN' }

# 准备阶段借用了前台，立刻把焦点还给用户，让其在等待期间照常用电脑
if ([ClockNative]::Idle(300)) { Restore-Foreground $fgBeforePrep }
$preparing = $false

# ================================================================ 阶段二：准点打卡
if (-not $Manual) {
    # 预打卡提示：提前 N 秒弹托盘气泡，提醒你别碰鼠标（气泡不抢焦点）
    $prewarn = if ($null -ne $cfg.prewarnSeconds) { [int]$cfg.prewarnSeconds } else { 20 }
    if ($prewarn -gt 0) {
        $warnAt = $punchAt.AddSeconds(-$prewarn)
        $nowWarn = Get-Date
        if ($nowWarn -lt $warnAt) {
            $w2 = ($warnAt - $nowWarn).TotalSeconds
            Write-ClockLog ('将在 {0:HH:mm:ss} 弹出预打卡提示（提前 {1} 秒）' -f $warnAt, $prewarn)
            Start-Sleep -Seconds ([int][Math]::Ceiling($w2))
        }
        if ($punchAt -gt (Get-Date).AddSeconds(3)) {
            Send-Alert ('即将执行{0}，请短暂留出鼠标。' -f $punch.Label) 'info'
        }
    }

    # 仅提前取图，最终点击仍要等到目标时刻。
    $aimAt = $punchAt.AddMilliseconds(-400)
    $wait2 = ($aimAt - (Get-Date)).TotalMilliseconds
    if ($wait2 -gt 0) {
        Write-ClockLog ('等待目标时刻 {0:HH:mm:ss}' -f $punchAt)
        Start-Sleep -Milliseconds ([int][Math]::Ceiling($wait2))
    }
}
Write-ClockLog ('--- 阶段二 · 执行打卡 {0:HH:mm:ss} ---' -f (Get-Date)) 'INFO'

# ---------------------------------------------------------------- 执行
$evidenceDir = Join-Path $ProjectRoot 'evidence'
if ($cfg.saveEvidence -and -not (Test-Path -LiteralPath $evidenceDir)) {
    New-Item -ItemType Directory -Path $evidenceDir -Force | Out-Null
}

function Save-Shot {
    param($Bitmap, [string]$Tag)
    if (-not $Bitmap -or -not $cfg.saveEvidence) { return $null }
    $path = Join-Path $evidenceDir ('{0}_{1}_{2}.png' -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $punch.Id, $Tag)
    try { $Bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); return $path }
    catch { return $null }
}

$attempt = 0
$maxAttempts = [Math]::Max(1, [int]$cfg.maxAttempts)
$ok = $false
$lastNote = ''
$reopened = $false

while ($attempt -lt $maxAttempts -and -not $ok) {
    & $script:CheckPlan
    $attempt++
    Write-ClockLog ('--- 第 {0}/{1} 次尝试（{2}）---' -f $attempt, $maxAttempts, $punch.Label)

    if (Test-SessionLocked) { $lastNote='屏幕已锁定'; break }
    if (-not (Wait-ClockIdle -Seconds 6)) {
        $lastNote='键鼠持续占用'
        Write-ClockLog '暂不移动鼠标，稍后重新检查面板' 'WARN'
        continue
    }
    $win = Get-DingTalkMainWindow
    if (-not $win) { $lastNote = '窗口丢失'; Start-Sleep -Seconds 5; continue }

    if ([ClockNative]::IsIconic($win.Handle)) {
        $win = Confirm-WindowUsable -Win $win
        if (-not $win) { $lastNote = '键鼠正在使用'; continue }
    }
    $before = Get-ClockPanelState -Win $win -CaptureMode $captureMode -KeepBitmap
    if (-not $before) {
        if (-not $reopened -and -not (Find-ClockPanel -Win $win)) {
            $reopened=$true
            Write-ClockLog '等待时面板已关闭，重新定位打卡入口' 'WARN'
            if (Open-ClockPage -Win $win -TimeoutSeconds 30) {
                $win=Get-DingTalkMainWindow
                $before=Get-ClockPanelState -Win $win -CaptureMode $captureMode -KeepBitmap
            }
        }
        if (-not $before) {
            $lastNote = '无法读取打卡面板'
            Write-ClockLog '面板尚未就绪，重新定位窗口' 'WARN'
            if ($attempt -lt $maxAttempts) { Start-Sleep -Seconds 3 }
            continue
        }
    }
    if ($before.Text -match '打卡成功') {
        if ($before.Bitmap) { $before.Bitmap.Dispose() }
        $lastNote = '上次打卡结果仍在显示，请核对钉钉'
        break
    }
    $countBefore = Get-PunchedCount -Text $before.Text
    Write-ClockLog ('面板：已打卡计数={0}' -f $countBefore)

    # 点击前最后一道确认：这个打卡点在钉钉卡片上已经是「已打卡」就取消点击
    $slotState = Get-SlotPunchState -PanelState $before -SlotTime $punch.Time.ToString('HH:mm')
    Write-ClockLog ('执行复核：本节点状态={0}' -f $(if ($slotState) { $slotState } else { '未识别' }))
    if ($slotState -eq 'done' -and -not $Force) {
        Write-ClockLog ('钉钉上「{0:HH:mm}」卡片已显示已打卡，取消点击' -f $punch.Time) 'OK'
        [void](Save-Shot -Bitmap $before.Bitmap -Tag 'already')
        if ($before.Bitmap) { $before.Bitmap.Dispose() }
        Complete-ClockSlot '钉钉已显示已打卡，未点击'
    }

    $wifiRetry = 0
    if ($cfg.requireWifiRange) {
        $wifiState = Test-WifiInRange -Text $before.Text
        # 页面刚重开/刚刷新时可能只渲染了一半（漏掉 Wi-Fi 那行），重抓两次再判断
        while ($wifiState -ne $true -and $wifiRetry -lt 2) {
            $wifiRetry++
            Start-Sleep -Milliseconds 1500
            $retryWin = Get-DingTalkMainWindow
            $retryState = if ($retryWin) { Get-ClockPanelState -Win $retryWin -CaptureMode $captureMode -KeepBitmap } else { $null }
            if ($retryState) {
                if ($before.Bitmap) { $before.Bitmap.Dispose() }
                $before = $retryState
                $wifiState = Test-WifiInRange -Text $before.Text
                $countBefore = Get-PunchedCount -Text $before.Text
            }
        }
        if ($wifiState -ne $true) {
            $lastNote = '不在考勤范围（Wi-Fi）'
            if ($wifiState -eq $false) {
                Write-ClockLog '钉钉提示不在考勤范围，跳过点击' 'WARN'
                $alert = '{0} 未打卡：钉钉提示不在考勤范围，请连接公司 Wi-Fi。' -f $punch.Label
            }
            else {
                Write-ClockLog '未检测到「考勤范围」提示：可能不在公司 Wi-Fi 范围内' 'WARN'
                $alert = '{0} 未打卡：未检测到「已进入 Wi-Fi 考勤范围」，请检查是否连着公司 Wi-Fi。' -f $punch.Label
            }
            [void](Save-Shot -Bitmap $before.Bitmap -Tag 'nowifi')
            if ($before.Bitmap) { $before.Bitmap.Dispose() }
            Fail-Slot $lastNote $alert
        }
    }

    if ($wifiRetry -gt 0 -and -not $Force -and
        (Get-SlotPunchState -PanelState $before -SlotTime $punch.Time.ToString('HH:mm')) -eq 'done') {
        if ($before.Bitmap) { $before.Bitmap.Dispose() }
        Complete-ClockSlot '钉钉已显示已打卡，未点击'
    }
    $hit = $null
    foreach ($tk in $punch.Tokens) {
        $hit = Find-OcrKeyword -Ocr $before -Keywords @($tk)
        if ($hit) { break }
    }
    if (-not $hit) {
        $other = if ($punch.Expect -eq 'in') { '下班打卡' } else { '上班打卡' }
        $otherHit = Find-OcrKeyword -Ocr $before -Keywords @($other)
        if ($otherHit) {
            Write-ClockLog ('当前页面显示的是「{0}」，与本打卡点期望的「{1}」不符，先不点击' -f $other, ($punch.Tokens -join '/')) 'WARN'
            $lastNote = '按钮与计划不符'
            if ($before.Bitmap) { $before.Bitmap.Dispose() }
            Fail-Slot $lastNote ('{0}未确认：页面显示「{1}」，请检查上一次打卡。' -f $punch.Label, $other)
        }
        # 留证据 + 页面文字快照，方便事后判断页面处在什么状态
        [void](Save-Shot -Bitmap $before.Bitmap -Tag 'nobutton')
        Write-ClockLog ('未找到打卡按钮。页面文字：' + (($before.Lines | ForEach-Object { $_.Text }) -join ' | ')) 'WARN'
        if ($before.Bitmap) { $before.Bitmap.Dispose() }
        # 面板可能停在"半坏"状态（页面缓存了卡片但没有渲染按钮），关掉重开一次
        if ($attempt -eq 1) {
            Write-ClockLog '关闭并重开打卡面板后重试' 'WARN'
            if ($win) { Close-ClockUi -Win $win }
            $win = Confirm-WindowUsable -Win (Get-DingTalkMainWindow)
            if ($win -and -not (Find-ClockPanel -Win $win)) { [void](Open-ClockPage -Win $win) }
            Start-Sleep -Seconds 1
            continue
        }
        $lastNote = '未找到打卡按钮'
        Start-Sleep -Seconds ([int]$cfg.retryDelaySeconds)
        continue
    }

    [void](Save-Shot -Bitmap $before.Bitmap -Tag 'before')
    Write-ClockLog ('找到按钮「{0}」@ 面板内({1},{2})，对应屏幕({3},{4})' -f $hit.Text, $hit.CX, $hit.CY, ($before.Rect.X + $hit.CX), ($before.Rect.Y + $hit.CY)) 'OK'

    if ($before.Bitmap) { $before.Bitmap.Dispose() }
    $clickX = [int]($before.Rect.X + $hit.CX)
    $clickY = [int]($before.Rect.Y + $hit.CY)
    try {
        $remaining = ($punchAt - (Get-Date)).TotalMilliseconds
        if (-not $Manual -and $remaining -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($remaining)) }
        Invoke-ClickAt -X $clickX -Y $clickY -Handle $before.Handle -Bounds $before.Bounds -PanelRect $before.Rect
    }
    catch {
        $lastNote = $_.Exception.Message
        if ($attempt -lt $maxAttempts) {
            Write-ClockLog ('未发出点击，将重新识别：'+$lastNote) 'WARN'
            if ($attempt -eq 1 -and $lastNote -match '遮挡|前台') { Send-Alert '请将钉钉切到前台并留出鼠标，助手会重新检查。' 'warn' }
            Start-Sleep -Seconds 3
        }
        continue
    }
    Write-ClockLog ('已点击 ({0},{1})，开始轮询校验（最多 20 秒）' -f $clickX, $clickY)

    $confirmedLate = $false
    # 点完钉钉会切到「下班打卡成功 / 打卡时间 13:30」的成功页，计数不一定立刻更新，
    # 所以不能只拍一帧，要在 20 秒内轮询「打卡成功」或已打卡计数增长
    $after = $null
    $pollDeadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $pollDeadline) {
        Start-Sleep -Seconds 2
        $win = Get-DingTalkMainWindow
        $probe = Get-ClockPanelState -Win $win -CaptureMode $captureMode -KeepBitmap
        if (-not $probe) { continue }
        $probeCount = Get-PunchedCount -Text $probe.Text
        $probeToast = ($probe.Text -match '打卡成功')
        # 迟到打卡时钉钉会弹「迟到打卡备注」二次确认框，需要再点一次「迟到打卡」
        if (-not $confirmedLate -and -not $probeToast -and $probe.Text -match '迟到打卡') {
            $confirmLine = $null
            foreach ($ln in $probe.Lines) {
                if ($ln.Text.Trim() -eq '迟到打卡') { $confirmLine = $ln; break }
            }
            if ($confirmLine) {
                $cx = [int]($probe.Rect.X + $confirmLine.CX)
                $cy = [int]($probe.Rect.Y + $confirmLine.CY)
                Write-ClockLog ('检测到「迟到打卡备注」弹窗，点击「迟到打卡」确认 ({0},{1})' -f $cx, $cy) 'INFO'
                Invoke-ClickAt -X $cx -Y $cy -Handle $probe.Handle -Bounds $probe.Bounds -PanelRect $probe.Rect
                $confirmedLate = $true
                Start-Sleep -Seconds 2
                if ($probe.Bitmap) { $probe.Bitmap.Dispose() }
                continue
            }
        }
        if ($probeToast -or ($countBefore -ge 0 -and $probeCount -ge 0 -and $probeCount -gt $countBefore)) {
            $after = $probe
            Write-ClockLog ('检测到成功标志（{0}）' -f ($(if ($probeToast) { '打卡成功' } else { '计数增长' }))) 'OK'
            break
        }
        if ($probe.Bitmap) { $probe.Bitmap.Dispose() }
    }
    if (-not $after) {
        $win = Get-DingTalkMainWindow
        $after = Get-ClockPanelState -Win $win -CaptureMode $captureMode -KeepBitmap
    }
    if (-not $after) {
        $lastNote = '已点击，结果待核实'
        Write-ClockLog '点击后无有效画面，停止重复点击' 'WARN'
        break
    }
    $countAfter = Get-PunchedCount -Text $after.Text
    $shotAfter = Save-Shot -Bitmap $after.Bitmap -Tag 'after'
    if ($after.Bitmap) { $after.Bitmap.Dispose() }

    $toast = ($after.Text -match '打卡成功')
    $countUp = ($countBefore -ge 0 -and $countAfter -ge 0 -and $countAfter -gt $countBefore)
    $markUp = (([regex]::Matches($after.Text, '已打卡')).Count -gt ([regex]::Matches($before.Text, '已打卡')).Count)

    if ($toast -or $countUp -or ($countBefore -eq -1 -and $markUp)) {
        $ok = $true
        Write-ClockLog ('打卡成功：已打卡计数 {0} -> {1}，证据 {2}' -f $countBefore, $countAfter, $shotAfter) 'OK'
    }
    else {
        $lastNote = '已点击，结果待核实'
        Write-ClockLog ('未确认成功：已打卡计数 {0} -> {1}，证据 {2}' -f $countBefore, $countAfter, $shotAfter) 'WARN'
        break
    }
}

if ($ok) { Complete-ClockSlot ('第{0}次成功' -f $attempt) }
$alert = if ($cfg.notifyOnFailure -ne $false) { '{0}自动打卡未确认：{1}。请在钉钉核实。' -f $punch.Label, $lastNote }
Fail-Slot $lastNote $alert
}
catch {
    $err = $_.Exception.Message
    Write-ClockLog ('自动打卡异常：' + $err) 'ERROR'
    try { Set-SlotDone -State $state -DateKey $dateKey -SlotId $punch.Id -Status 'fail' -Note $err }
    catch { Write-ClockLog '状态未写入，请核实原记录' 'ERROR' }
    if ($cfg.notifyOnFailure -ne $false) { Send-Alert ($punch.Label + '未确认结果，请查看钉钉。') 'warn' }
    exit 1
}
finally {
    if ($preparing -and [ClockNative]::Idle(300)) { Restore-Foreground $fgBeforePrep }
    if ($hasLock) { $script:PunchMutex.ReleaseMutex() }
    $script:PunchMutex.Dispose()
}

