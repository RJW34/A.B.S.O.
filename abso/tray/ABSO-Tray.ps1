# ABSO-Tray.ps1 - System tray for computa with Dark Theme (Modernized)
# Resource use depends on enabled panels and runtime tasks; measure the live process.
# Left-click shows profile menu, applies via CLI, monitors game lifecycle
# Features: Dynamic icons, favorites, search, progress overlay, hotkeys, settings

param(
    [switch]$Hidden,
    [string]$RestartToken = ""
)

# Cold-start wall clock: started at script entry, stopped right before
# Application.Run so we can log total time-to-ready and catch regressions.
$script:ColdStartStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

# ============================================================================
# ADMIN ELEVATION CHECK
# ============================================================================

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    $scriptPath = $PSCommandPath
    try {
        $elevationArgs = @(
            "-NoProfile",
            "-ExecutionPolicy", "Bypass",
            "-File", "`"$scriptPath`"",
            "-Hidden"
        )
        if (-not [string]::IsNullOrWhiteSpace($RestartToken) -and $RestartToken.Trim() -match '^[A-Za-z0-9_-]{1,64}$') {
            $safeToken = $RestartToken.Trim()
            $elevationArgs += @("-RestartToken", "`"$safeToken`"")
        }
        Start-Process powershell.exe -ArgumentList ($elevationArgs -join " ") -Verb RunAs -WindowStyle Hidden
    }
    catch {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show(
            "computa Tray requires administrator privileges to apply profiles.`n`nPlease run as Administrator.",
            "computa",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
    }
    exit 0
}

# A task registered with Task Scheduler's default priority starts the tray at
# below-normal CPU priority, and a tray restarted from that one inherits it, so
# on a busy PC its startup, clicks and hover queued behind everything else.
# The tray is interactive and idle almost all the time (about 0.2% of one core
# at rest), so it runs one step above normal. Processes it starts get normal
# priority, not this one (Windows passes on only below-normal and idle), and a
# game that a profile runs at high priority still outranks it.
[System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::AboveNormal

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName presentationCore

# Load pre-compiled native interop assembly (ComputaTray.dll) when present so
# cold startup avoids spawning csc.exe repeatedly for Win32 P/Invoke helpers.
$script:NativeTrayDll = Join-Path $PSScriptRoot "ComputaTray.dll"
if (Test-Path -LiteralPath $script:NativeTrayDll) {
    try { Add-Type -Path $script:NativeTrayDll -ErrorAction Stop } catch {}
}

# Enable Per-Monitor V2 DPI awareness so tray menus/panels render crisply across
# mixed-DPI multi-monitor setups (falls back to system DPI awareness on older builds).
try {
    if (-not ("ABSO.TrayDpi" -as [type])) {
        Add-Type -Namespace "ABSO" -Name "TrayDpi" -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDpiAwarenessContext(System.IntPtr dpiContext);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
'@
    }
    if (-not [ABSO.TrayDpi]::SetProcessDpiAwarenessContext([IntPtr]::new(-4))) {
        [void][ABSO.TrayDpi]::SetProcessDPIAware()
    }
} catch {}

# Catch WinForms thread exceptions (e.g. renderer GDI+ errors) — log instead of showing .NET dialog
# MUST be called before any Controls are created
[System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
$script:ThreadExceptionCount = 0
$script:ThreadExceptionThrottle = $null
[System.Windows.Forms.Application]::add_ThreadException({
    param($sender, $eventArgs)
    $script:ThreadExceptionCount++
    # Throttle: log first 5 fully, then only every 100th, to prevent log spam
    if ($script:ThreadExceptionCount -le 5 -or ($script:ThreadExceptionCount % 100) -eq 0) {
        $ex = $eventArgs.Exception
        $msg = "WinForms ThreadException #$($script:ThreadExceptionCount): $($ex.GetType().Name): $($ex.Message)"
        if ($ex.StackTrace) { $msg += "`n$($ex.StackTrace)" }
        if ($ex.InnerException) { $msg += "`nInner: $($ex.InnerException.Message)" }
        try { Write-TrayLog $msg -Level "ERROR" } catch {
            $logPath = Join-Path $env:TEMP "abso_tray.log"
            "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [ERROR] $msg" | Out-File -FilePath $logPath -Append -Encoding UTF8
        }
    }
})

# ============================================================================
# DWM INTEROP - Modern Windows 11 Window Effects
# ============================================================================

if (-not ("DwmHelper" -as [type]) -or -not ("TrayProcessPriority" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class DwmHelper {
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    [DllImport("dwmapi.dll")]
    public static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref MARGINS pMarInset);

    [StructLayout(LayoutKind.Sequential)]
    public struct MARGINS {
        public int cxLeftWidth;
        public int cxRightWidth;
        public int cyTopHeight;
        public int cyBottomHeight;
    }

    // DWMWA_WINDOW_CORNER_PREFERENCE = 33  |  DWMWCP_ROUND = 2, DWMWCP_ROUNDSMALL = 3
    public static void SetRoundedCorners(IntPtr hwnd, int preference) {
        DwmSetWindowAttribute(hwnd, 33, ref preference, sizeof(int));
    }

    // DWMWA_USE_IMMERSIVE_DARK_MODE = 20
    public static void SetDarkMode(IntPtr hwnd) {
        int value = 1;
        DwmSetWindowAttribute(hwnd, 20, ref value, sizeof(int));
    }

    // DWMWA_BORDER_COLOR = 34  (COLORREF: 0x00BBGGRR)
    public static void SetBorderColor(IntPtr hwnd, int colorRef) {
        DwmSetWindowAttribute(hwnd, 34, ref colorRef, sizeof(int));
    }

    // Enable drop shadow via frame extension
    public static void EnableShadow(IntPtr hwnd) {
        MARGINS margins = new MARGINS {
            cxLeftWidth = 1, cxRightWidth = 1,
            cyTopHeight = 1, cyBottomHeight = 1
        };
        DwmExtendFrameIntoClientArea(hwnd, ref margins);
    }
}

// The same default task priority also starts the tray with low disk priority
// and low memory priority, and those are inherited across restarts too:
// Windows trims the tray's memory first and queues its disk reads last, which
// is slow to come back from. Both go back to what every normal program has.
public static class TrayProcessPriority {
    [DllImport("ntdll.dll")]
    private static extern int NtSetInformationProcess(IntPtr process, int infoClass, ref int value, int length);

    public static void RestoreNormalDiskAndMemory() {
        IntPtr self = new IntPtr(-1);
        int normalDisk = 2, normalMemory = 5;
        NtSetInformationProcess(self, 33, ref normalDisk, sizeof(int));    // ProcessIoPriority
        NtSetInformationProcess(self, 39, ref normalMemory, sizeof(int));  // ProcessPagePriority
    }
}
"@ -ErrorAction SilentlyContinue
}
[TrayProcessPriority]::RestoreNormalDiskAndMemory()

function Apply-DwmWindowEffects {
    <#
    .SYNOPSIS
    Applies modern Windows 11 DWM effects (rounded corners, dark mode, shadow) to a form.
    Falls back silently on older builds.
    .PARAMETER Form
    The WinForms Form to style.
    .PARAMETER CornerStyle
    2 = round (default), 3 = round small.
    .PARAMETER BorderColorRGB
    Optional border color as [R,G,B] array. Converted to COLORREF internally.
    #>
    param(
        [System.Windows.Forms.Form]$Form,
        [int]$CornerStyle = 2,
        [int[]]$BorderColorRGB = $null
    )

    if (-not $Form -or $Form.IsDisposed) { return }

    try {
        $handle = $Form.Handle
        [DwmHelper]::SetRoundedCorners($handle, $CornerStyle)
        [DwmHelper]::SetDarkMode($handle)
        [DwmHelper]::EnableShadow($handle)

        if ($BorderColorRGB -and $BorderColorRGB.Count -ge 3) {
            # COLORREF = 0x00BBGGRR
            $colorRef = $BorderColorRGB[2] -shl 16 -bor $BorderColorRGB[1] -shl 8 -bor $BorderColorRGB[0]
            [DwmHelper]::SetBorderColor($handle, $colorRef)
        }
    }
    catch {
        # Silently ignore on unsupported Windows builds
    }
}

# ============================================================================
# LOAD MODULES
# ============================================================================

$script:ScriptDir = $PSScriptRoot
. (Join-Path $script:ScriptDir "ABSO-Theme.ps1")
. (Join-Path $script:ScriptDir "ABSO-ThemePack.ps1")
. (Join-Path $script:ScriptDir "ABSO-Icons.ps1")
. (Join-Path $script:ScriptDir "ABSO-Notifications.ps1")
. (Join-Path $script:ScriptDir "ABSO-Settings.ps1")
. (Join-Path $script:ScriptDir "ABSO-StartupState.ps1")
. (Join-Path $script:ScriptDir "ABSO-QuickPanel.ps1")

# ============================================================================
# SOUND EFFECTS
# ============================================================================

# Sound cues resolve through the active theme pack (ABSO-ThemePack.ps1):
# each event maps to a media file, a Windows system sound, or silence. The
# built-in defaults are system sounds, so no media files need to ship.
$script:MediaPlayer = $null
$script:RestartSoundMarkerMaxAgeSeconds = 180
try {
    $restartMarkerRoot = Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "AdaptiveBattleStationOptimizer"
}
catch {
    $restartMarkerRoot = $env:TEMP
}
$script:RestartSoundMarkerFile = Join-Path $restartMarkerRoot "tray-restart-pending.json"
$script:RestartToken = if ([string]::IsNullOrWhiteSpace($RestartToken)) { "" } elseif ($RestartToken.Trim() -match '^[A-Za-z0-9_-]{1,64}$') { $RestartToken.Trim() } else { "" }

function Get-MediaPlayer {
    if ($null -eq $script:MediaPlayer) {
        $script:MediaPlayer = New-Object System.Windows.Media.MediaPlayer
        $script:MediaEndedSub = Register-ObjectEvent -InputObject $script:MediaPlayer -EventName MediaEnded -Action {
            $script:MediaPlayer.Close()
        }
    }
    return $script:MediaPlayer
}

function Play-SoundFile {
    <#
    .SYNOPSIS
    Plays a sound file via the shared MediaPlayer. Stops any current playback first.
    #>
    param([string]$FilePath, [double]$Volume = 0.2)

    $player = Get-MediaPlayer
    # Stop current playback before opening new file
    $player.Stop()
    $player.Open([Uri]$FilePath)
    $player.Volume = $Volume
    $player.Play()
}

function Play-SuccessSound {
    try {
        if (-not $script:TrayConfig.soundEnabled) { return }
        $cue = Get-ThemeSoundCue -SoundEvent "success"
        if ($cue.Type -eq "file") {
            Play-SoundFile -FilePath $cue.Path -Volume $script:TrayConfig.soundVolume
            Write-TrayLog "Playing success sound"
        }
        elseif ($cue.Type -eq "system") {
            Play-SystemSoundCue -Name $cue.Name | Out-Null
            Write-TrayLog "Playing success system cue ($($cue.Name))"
        }
    }
    catch {
        Write-TrayLog "Failed to play sound: $($_.Exception.Message)" -Level "WARN"
    }
}

function Play-FailSound {
    try {
        if (-not $script:TrayConfig.soundEnabled) { return }
        $cue = Get-ThemeSoundCue -SoundEvent "fail"
        if ($cue.Type -eq "file") {
            Play-SoundFile -FilePath $cue.Path -Volume ([Math]::Min(1.0, $script:TrayConfig.soundVolume * 3))
            Write-TrayLog "Playing fail sound"
        }
        elseif ($cue.Type -eq "system") {
            Play-SystemSoundCue -Name $cue.Name | Out-Null
            Write-TrayLog "Playing fail system cue ($($cue.Name))"
        }
    }
    catch {
        Write-TrayLog "Failed to play fail sound: $($_.Exception.Message)" -Level "WARN"
    }
}

function Play-VrrWarningSound {
    try {
        if (-not $script:TrayConfig.soundEnabled) { return }
        $cue = Get-ThemeSoundCue -SoundEvent "vrrWarning"
        if ($cue.Type -eq "file") {
            Play-SoundFile -FilePath $cue.Path -Volume ([Math]::Min(1.0, $script:TrayConfig.soundVolume * 2.5))
            Write-TrayLog "Playing VRR warning sound"
        }
        elseif ($cue.Type -eq "system") {
            Play-SystemSoundCue -Name $cue.Name | Out-Null
            Write-TrayLog "Playing VRR warning system cue ($($cue.Name))"
        }
    }
    catch {
        Write-TrayLog "Failed to play VRR warning sound: $($_.Exception.Message)" -Level "WARN"
        Play-FailSound
    }
}

function Play-RestartSound {
    try {
        if (-not $script:TrayConfig.soundEnabled) {
            Write-TrayLog "Restart sound skipped (tray audio cues disabled)"
            return
        }

        $cue = Get-ThemeSoundCue -SoundEvent "restart"
        if ($cue.Type -eq "none") {
            Write-TrayLog "Restart sound skipped (theme silences it)"
            return
        }
        if ($cue.Type -eq "system") {
            Play-SystemSoundCue -Name $cue.Name | Out-Null
            Write-TrayLog "Playing restart system cue ($($cue.Name))"
            return
        }
        $restartSoundPath = $cue.Path

        if (-not ("AbsoMci" -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class AbsoMci {
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    public static extern int mciSendStringW(string command, StringBuilder buffer, int bufferSize, IntPtr callback);
}
"@
        }

        $volume = [Math]::Max(0, [Math]::Min(1000, [int]([Math]::Round($script:TrayConfig.soundVolume * 1000))))
        $alias = "abso_restart_$PID"

        if ([string]::IsNullOrWhiteSpace($restartSoundPath) -or $restartSoundPath -match '["\r\n]') {
            throw "Invalid restart sound path for MCI"
        }

        $errBuf = New-Object System.Text.StringBuilder 260
        $openRc = [AbsoMci]::mciSendStringW("open `"$restartSoundPath`" type mpegvideo alias $alias", $errBuf, $errBuf.Capacity, [IntPtr]::Zero)
        if ($openRc -ne 0) {
            throw "MCI open failed (code=$openRc, detail='$($errBuf.ToString())')"
        }

        [void][AbsoMci]::mciSendStringW("setaudio $alias volume to $volume", $null, 0, [IntPtr]::Zero)

        # No "wait": the clip plays on MCI's own threads while startup carries
        # on (waiting held the tray's startup for the length of the clip).
        $playBuf = New-Object System.Text.StringBuilder 260
        $playRc = [AbsoMci]::mciSendStringW("play $alias", $playBuf, $playBuf.Capacity, [IntPtr]::Zero)
        if ($playRc -ne 0) {
            [void][AbsoMci]::mciSendStringW("close $alias", $null, 0, [IntPtr]::Zero)
            throw "MCI play failed (code=$playRc, detail='$($playBuf.ToString())')"
        }

        # MCI wants the device closed by the thread that opened it, after the
        # clip has ended: a one-shot timer on this thread does that.
        $lengthBuf = New-Object System.Text.StringBuilder 64
        [void][AbsoMci]::mciSendStringW("status $alias length", $lengthBuf, $lengthBuf.Capacity, [IntPtr]::Zero)
        $lengthMs = 0
        if (-not [int]::TryParse($lengthBuf.ToString(), [ref]$lengthMs) -or $lengthMs -le 0) { $lengthMs = 15000 }
        $closeTimer = New-Object System.Windows.Forms.Timer
        $closeTimer.Interval = $lengthMs + 500
        $closeTimer.Tag = $alias
        $closeTimer.Add_Tick({
            $this.Stop()
            [void][AbsoMci]::mciSendStringW("close $($this.Tag)", $null, 0, [IntPtr]::Zero)
            $this.Dispose()
        })
        $closeTimer.Start()

        Write-TrayLog "Playing restart sound (not blocking, mciSendString)"
    }
    catch {
        Write-TrayLog "Failed to play restart sound via MCI: $($_.Exception.Message)" -Level "WARN"
        # Fallback to shared MediaPlayer to keep behavior resilient on systems where MCI MP3 is unavailable.
        try {
            $fallbackCue = Get-ThemeSoundCue -SoundEvent "restart"
            if ($fallbackCue.Type -ne "file") { return }
            Play-SoundFile -FilePath $fallbackCue.Path -Volume $script:TrayConfig.soundVolume
            Start-Sleep -Milliseconds 350
            Write-TrayLog "Restart sound fallback played via MediaPlayer"
        }
        catch {
            Write-TrayLog "Restart sound fallback failed: $($_.Exception.Message)" -Level "WARN"
        }
    }
}

function Set-RestartSuccessSoundMarker {
    param([string]$RestartToken)

    try {
        if (-not $script:RestartSoundMarkerFile) { return }
        if ([string]::IsNullOrWhiteSpace($RestartToken)) {
            Write-TrayLog "Restart success-sound marker skipped: missing restart token" -Level "WARN"
            return
        }

        $dir = Split-Path -Parent $script:RestartSoundMarkerFile
        if ($dir -and -not (Test-Path $dir)) {
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }

        $payload = [ordered]@{
            requested_at = (Get-Date).ToString("o")
            requested_pid = $PID
            source = "restart_menu"
            restart_token = $RestartToken.Trim()
        }
        $payload | ConvertTo-Json -Depth 3 | Set-Content -Path $script:RestartSoundMarkerFile -Encoding UTF8
        Write-TrayLog "Restart success-sound marker written"
    }
    catch {
        Write-TrayLog "Failed to write restart success-sound marker: $($_.Exception.Message)" -Level "WARN"
    }
}

function Clear-RestartSuccessSoundMarker {
    try {
        if ($script:RestartSoundMarkerFile -and (Test-Path $script:RestartSoundMarkerFile)) {
            Remove-Item -Path $script:RestartSoundMarkerFile -Force -ErrorAction SilentlyContinue
        }
    }
    catch {
        Write-TrayLog "Failed to clear restart success-sound marker: $($_.Exception.Message)" -Level "WARN"
    }
}

function Invoke-RestartSuccessSoundIfPending {
    if (-not $script:RestartSoundMarkerFile -or -not (Test-Path $script:RestartSoundMarkerFile)) {
        return
    }

    try {
        $raw = Get-Content -Path $script:RestartSoundMarkerFile -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            Remove-Item -Path $script:RestartSoundMarkerFile -Force -ErrorAction SilentlyContinue
            return
        }

        $marker = $raw | ConvertFrom-Json
        [datetime]$requestedAt = [datetime]::MinValue
        $hasTimestamp = $false
        if ($marker -and $marker.requested_at) {
            $hasTimestamp = [datetime]::TryParse("$($marker.requested_at)", [ref]$requestedAt)
        }

        if ($hasTimestamp) {
            $ageSeconds = [Math]::Abs(((Get-Date).ToUniversalTime() - $requestedAt.ToUniversalTime()).TotalSeconds)
            if ($ageSeconds -gt $script:RestartSoundMarkerMaxAgeSeconds) {
                Write-TrayLog "Restart success-sound marker expired ($([int]$ageSeconds)s old) - skipping sound" -Level "INFO"
                Remove-Item -Path $script:RestartSoundMarkerFile -Force -ErrorAction SilentlyContinue
                return
            }
        }

        $markerToken = if ($marker -and $marker.restart_token) { "$($marker.restart_token)".Trim() } else { "" }
        if (
            [string]::IsNullOrWhiteSpace($markerToken) -or
            [string]::IsNullOrWhiteSpace($script:RestartToken) -or
            $markerToken -ne $script:RestartToken
        ) {
            Write-TrayLog "Restart success-sound marker ignored: token mismatch or missing"
            Remove-Item -Path $script:RestartSoundMarkerFile -Force -ErrorAction SilentlyContinue
            return
        }

        # Consume marker first to avoid replay if audio fails.
        Remove-Item -Path $script:RestartSoundMarkerFile -Force -ErrorAction SilentlyContinue
        Write-TrayLog "Restart marker consumed; playing restart success sound"
        $script:RestartToken = ""
        Play-RestartSound
    }
    catch {
        Write-TrayLog "Failed processing restart success-sound marker: $($_.Exception.Message)" -Level "WARN"
        Remove-Item -Path $script:RestartSoundMarkerFile -Force -ErrorAction SilentlyContinue
    }
}


$script:SoundFilesChecked = $false

function Test-SoundFilesExist {
    # Only log warnings once per session
    if ($script:SoundFilesChecked) { return ($script:SoundFilesValid) }
    $script:SoundFilesChecked = $true
    $script:SoundFilesValid = $true

    foreach ($soundEvent in @("success", "fail", "vrrWarning", "restart")) {
        $cue = Get-ThemeSoundCue -SoundEvent $soundEvent
        if ($cue.Type -eq "file" -and -not (Test-Path $cue.Path)) {
            Write-TrayLog "THEME SOUND FILE MISSING ($soundEvent): $($cue.Path)" -Level "WARN"
            $script:SoundFilesValid = $false
        }
    }
    if ($script:SoundFilesValid) { Write-TrayLog "Theme sound cues validated" }
    return $script:SoundFilesValid
}

# ============================================================================
# DARK THEME COLORS
# ============================================================================

# Shared Penumbra palette. Key names are kept stable for existing callsites,
# but all values come from ABSO-Theme.ps1 so every tray surface stays aligned.
if (Get-Command Get-TrayThemePalette -ErrorAction SilentlyContinue) {
    $script:Colors = Get-TrayThemePalette
}
else {
    $script:Colors = @{
        Background      = [System.Drawing.Color]::FromArgb(255, 7, 24, 29)
        BackgroundDark  = [System.Drawing.Color]::FromArgb(255, 4, 15, 18)
        BackgroundLight = [System.Drawing.Color]::FromArgb(255, 16, 52, 60)
        Hover           = [System.Drawing.Color]::FromArgb(255, 20, 66, 74)
        HoverBright     = [System.Drawing.Color]::FromArgb(255, 25, 82, 90)
        Text            = [System.Drawing.Color]::FromArgb(255, 225, 244, 240)
        TextDim         = [System.Drawing.Color]::FromArgb(255, 148, 183, 182)
        TextDisabled    = [System.Drawing.Color]::FromArgb(255, 95, 127, 127)
        Border          = [System.Drawing.Color]::FromArgb(255, 26, 88, 90)
        Separator       = [System.Drawing.Color]::FromArgb(255, 12, 44, 49)
        AccentGold      = [System.Drawing.Color]::FromArgb(255, 0, 245, 212)
        AccentGreen     = [System.Drawing.Color]::FromArgb(255, 61, 222, 147)
        AccentBlue      = [System.Drawing.Color]::FromArgb(255, 82, 199, 244)
        AccentPurple    = [System.Drawing.Color]::FromArgb(255, 183, 156, 255)
        AccentAmber     = [System.Drawing.Color]::FromArgb(255, 245, 184, 64)
        AccentRed       = [System.Drawing.Color]::FromArgb(255, 255, 92, 120)
        AccentTeal      = [System.Drawing.Color]::FromArgb(255, 64, 201, 181)
        FavoriteStar    = [System.Drawing.Color]::FromArgb(255, 245, 184, 64)
        CategoryDesktop = [System.Drawing.Color]::FromArgb(255, 0, 245, 212)
        CategoryFighting = [System.Drawing.Color]::FromArgb(255, 255, 110, 122)
        CategoryShooter = [System.Drawing.Color]::FromArgb(255, 82, 199, 244)
        CategoryRpg     = [System.Drawing.Color]::FromArgb(255, 183, 156, 255)
        CategoryOther   = [System.Drawing.Color]::FromArgb(255, 61, 222, 147)
        CatFighting     = [System.Drawing.Color]::FromArgb(255, 255, 110, 122)
        CatARPG         = [System.Drawing.Color]::FromArgb(255, 183, 156, 255)
        CatShooter      = [System.Drawing.Color]::FromArgb(255, 82, 199, 244)
        CatStreaming    = [System.Drawing.Color]::FromArgb(255, 64, 201, 181)
        CatOther        = [System.Drawing.Color]::FromArgb(255, 61, 222, 147)
        CatProd         = [System.Drawing.Color]::FromArgb(255, 245, 184, 64)
    }
}

# ============================================================================
# LOGGING
# ============================================================================

$script:LogFile = Join-Path $env:TEMP "abso_tray.log"
$script:LogMaxBytes = 2 * 1024 * 1024  # 2 MB max log size
$script:LogCheckedSize = $false

$script:LogUtf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Write-TrayLog {
    param([string]$Message, [string]$Level = "INFO")
    # [DateTime]::Now.ToString(...) is ~3x faster than Get-Date -Format
    # because it skips PowerShell's pipeline + cmdlet binding.
    $line = "[$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))] [$Level] $Message`r`n"
    try {
        # Rotate log if too large (check once per session, then every ~100 writes)
        if (-not $script:LogCheckedSize) {
            $script:LogCheckedSize = $true
            $script:LogWriteCount = 0
            if (Test-Path $script:LogFile) {
                $fileInfo = Get-Item $script:LogFile -ErrorAction SilentlyContinue
                if ($fileInfo -and $fileInfo.Length -gt $script:LogMaxBytes) {
                    $backupLog = "$($script:LogFile).old"
                    Move-Item $script:LogFile $backupLog -Force -ErrorAction SilentlyContinue
                }
            }
        }
        $script:LogWriteCount++
        if ($script:LogWriteCount -ge 100) {
            $script:LogCheckedSize = $false  # Re-check on next write
        }
        # [System.IO.File]::AppendAllText is ~2-3x faster than Add-Content
        # because it bypasses PowerShell's pipeline + provider plumbing.
        [System.IO.File]::AppendAllText($script:LogFile, $line, $script:LogUtf8NoBom)
    }
    catch {}
}

function Invoke-JsonSafe {
    <#
    .SYNOPSIS
    Parse JSON text without crashing the tray on malformed input.

    .DESCRIPTION
    The Python CLI normally emits clean JSON, but any stderr leak, partial
    write, or encoding hiccup used to propagate as an unhandled
    ConvertFrom-Json exception and take the tray with it. This helper
    returns $null on parse failure and logs a bounded preview of the
    offending text so the failure is diagnosable from the tray log.

    .PARAMETER Text
    Raw string to parse.

    .PARAMETER Source
    Short label (e.g. 'ApplyProfile', 'Audit', 'Restore') recorded in the
    log so the operator can tell which call site produced the malformed
    payload.
    #>
    param(
        [string]$Text,
        [string]$Source = "unknown"
    )
    if ([string]::IsNullOrWhiteSpace($Text)) {
        Write-TrayLog "Invoke-JsonSafe[$Source]: empty or whitespace input" -Level "WARN"
        return $null
    }
    try {
        return ($Text | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        $preview = $Text.Trim()
        if ($preview.Length -gt 400) {
            $preview = $preview.Substring(0, 400) + "...<truncated>"
        }
        Write-TrayLog "Invoke-JsonSafe[$Source]: parse failed: $($_.Exception.Message) | first 400 chars: $preview" -Level "ERROR"
        return $null
    }
}


# ============================================================================
# SINGLE INSTANCE ENFORCEMENT
# ============================================================================

$script:mutexName = "Global\ABSO_Tray_SingleInstance_v2"
$script:createdNew = $false
try {
    $script:mutex = New-Object System.Threading.Mutex($true, $script:mutexName, [ref]$script:createdNew)
}
catch {
    exit 0
}

if (-not $script:createdNew) {
    if ($script:mutex) {
        $script:mutex.Close()
        $script:mutex = $null
    }
    exit 0
}

# ============================================================================
# PATHS
# ============================================================================

$script:ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path

# Resolve the backend command at startup.
# Prefer the installed packaged backend so tray restarts use the deployed build.
# Fall back to source Python for development sessions.
$script:PythonExe = $null
$script:AbsoBackendArgsPrefix = @()
$programFilesBackend = if ($env:ProgramFiles) { Join-Path $env:ProgramFiles "computa\computa.exe" } else { "" }
$localBackend = Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer\computa.exe"
$installedBackend = if ($programFilesBackend -and (Test-Path $programFilesBackend)) {
    $programFilesBackend
} else {
    $localBackend
}
if (-not (Test-Path $installedBackend)) {
    # Pre-rebrand deploys shipped the backend as abso.exe; keep resolving it
    # until the next deploy migrates the install.
    $legacyBackend = Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer\abso.exe"
    if (Test-Path $legacyBackend) {
        $installedBackend = $legacyBackend
    }
}
if (Test-Path $installedBackend) {
    $script:PythonExe = $installedBackend
}
else {
    $script:AbsoBackendArgsPrefix = @("-m", "abso")
    $localVenvPython = Join-Path $script:ProjectRoot ".venv\Scripts\python.exe"
    if (Test-Path $localVenvPython) {
        $script:PythonExe = $localVenvPython
    }

    # Fallback to PATH/global Python if no local virtualenv exists.
    if (-not $script:PythonExe) {
        $script:PythonExe = (Get-Command python -ErrorAction SilentlyContinue).Source
    }
    if (-not $script:PythonExe) {
        # Fallback: search common Python install paths across versions
        $found = $false
        foreach ($ver in @("Python313", "Python312", "Python311", "Python310", "Python39")) {
            $candidate = Join-Path $env:LOCALAPPDATA "Programs\Python\$ver\python.exe"
            if (Test-Path $candidate) {
                $script:PythonExe = $candidate
                $found = $true
                break
            }
        }
        if (-not $found) {
            # Also check user PATH from registry (admin sessions lose inherited user PATH)
            try {
                $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
                if ($userPath) {
                    foreach ($dir in ($userPath -split ';')) {
                        $candidate = Join-Path $dir "python.exe"
                        if ($dir -and (Test-Path $candidate)) {
                            $script:PythonExe = $candidate
                            $found = $true
                            break
                        }
                    }
                }
            } catch {}
        }
        if (-not $found) { $script:PythonExe = "python" }  # last resort
    }
}

function Get-AbsoBackendArgs {
    param([string[]]$CommandArgs)

    $allArgs = @()
    if ($script:AbsoBackendArgsPrefix) {
        $allArgs += $script:AbsoBackendArgsPrefix
    }
    $allArgs += $CommandArgs
    return $allArgs
}

function Get-AbsoBackendCommandLine {
    param([string[]]$CommandArgs)

    return "$($script:PythonExe) $((Get-AbsoBackendArgs -CommandArgs $CommandArgs) -join ' ')"
}

function Read-TrayBackendProfileState {
    # Match backend state_store: packaged runtime reads LocalAppData only;
    # source mode chooses the newest applied_at (or mtime) across its mirrors.
    $installedState = Join-Path (Get-InstalledAppRoot) ".abso_state.json"
    $paths = @()
    if ($script:AbsoBackendArgsPrefix -and $script:ProjectRoot) {
        $paths += Join-Path $script:ProjectRoot ".abso_state.json"
    }
    if ($paths -notcontains $installedState) { $paths += $installedState }
    $records = @()
    foreach ($path in $paths) {
        if (-not (Test-Path -LiteralPath $path -ErrorAction Stop)) { continue }
        $state = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($state -isnot [pscustomobject] -or -not $state.PSObject.Properties['current_profile'] -or
            ($null -ne $state.current_profile -and $state.current_profile -isnot [string])) {
            throw "Backend state is malformed: $path"
        }
        $timestamp = ConvertTo-StartupTimestamp -Value $state.applied_at
        if (-not $timestamp) { $timestamp = (Get-Item -LiteralPath $path -ErrorAction Stop).LastWriteTime }
        $records += [pscustomobject]@{ State = $state; Timestamp = $timestamp.ToUniversalTime() }
    }
    if (-not $records.Count) {
        return [pscustomobject]@{ current_profile = $null; applied_at = $null; reboot_pending = $false; reboot_reasons = @() }
    }
    return ($records | Sort-Object Timestamp -Descending | Select-Object -First 1).State
}

function Sync-TrayBackendProfileState {
    # Cheap file read only: no detector, verifier, apply, or state-file repair.
    # Called before profile-scoped process work and on menu open, so external
    # CLI/GUI changes cannot leave the old lane's killset active indefinitely.
    # Nested message pumping during an apply/restore can expose intermediate
    # state files. Leave adoption and session work paused until its transaction
    # has reached a natural completion boundary.
    if ($script:MutatingOperationInProgress) { return $false }
    try {
        $state = Read-TrayBackendProfileState
        $profileId = if ($state.current_profile) { Resolve-ProfileAlias "$($state.current_profile)" } else { $null }
        $wasUnavailable = [bool]$script:BackendProfileStateUnavailable
        $script:BackendProfileStateUnavailable = $false
        $changed = "$script:activeProfile" -ne "$profileId"
        $epochChanged = "$script:LastBackendProfileAppliedAt" -ne "$($state.applied_at)"
        if ($epochChanged) {
            Reset-ActiveProfileVerificationState
        }
        $script:LastBackendProfileAppliedAt = "$($state.applied_at)"
        if ($changed) {
            Stop-LaunchSweepRuntime -KillProcess
            Stop-CpuBalancerForGame
            Clear-AbsoKeepAwake
            $script:LaunchSanitizerActiveProfileId = $null
            $script:LaunchSanitizerGameWasAlive = $false
            $script:LaunchSanitizerLastSweepStopped = @{}
            $script:LaunchSanitizerLoggedStderr = @{}
            $script:activeProfile = $profileId
            Reset-ActiveProfileVerificationState
            $name = if ($profileId) { Get-TrayProfileDisplayName -ProfileId $profileId } else { $null }
            $status = if ($profileId) { "active" } else { "restored" }
            $script:TrayConfig = Set-LastProfileState -Config $script:TrayConfig -Status $status `
                -ProfileId $profileId -ProfileName $name -Source "backend_state" `
                -Timestamp $(if ($state.applied_at) { "$($state.applied_at)" } else { (Get-Date).ToString("o") })
            $message = if ($profileId) { "Profile state loaded: $name (not verified)" } else { "Backend reports no active profile" }
            Set-TrayLastAction -Message $message
            Write-TrayLog $message
        }
        $script:ActiveProfileStateRebootPending = [bool]$state.reboot_pending
        $script:ActiveProfileStateRebootReasons = @($state.reboot_reasons)
        if ($changed -or $wasUnavailable -or $epochChanged) {
            Set-IconState -State $(if ($profileId) { "Active" } else { "Idle" })
            Update-MenuState
            if ($script:QuickPanelVisible) {
                $empty = Get-QuickPanelEmptyStatus
                Update-QuickPanel -Favorites $script:TrayConfig.favorites -Profiles $script:Profiles `
                    -ActiveProfile $script:activeProfile -ActivePendingApplyText (Get-ActiveProfilePendingApplyText) `
                    -ActiveWindowsRestartText (Get-ActiveProfileRebootPendingText) `
                    -ActiveVerificationText (Get-ActiveProfileVerificationInProgressText) -ActiveManualStepText (Get-ActiveProfileManualStepText) `
                    -EmptyMessage $empty.Message -EmptyProfileId $empty.ProfileId -OnApply { param($id) Apply-Profile $id }
            }
        }
        return $true
    }
    catch {
        # An unreadable/in-progress state must not authorize an old process
        # policy. Keep the remembered profile visible with an explicit warning.
        Stop-LaunchSweepRuntime -KillProcess
        Stop-CpuBalancerForGame
        Clear-AbsoKeepAwake
        if (-not $script:BackendProfileStateUnavailable) {
            Write-TrayLog "Backend profile state unavailable; session actions paused: $($_.Exception.Message)" -Level "WARN"
        }
        $script:BackendProfileStateUnavailable = $true
        Reset-ActiveProfileVerificationState
        Set-TrayLastAction -Message "Backend state unavailable; session actions paused"
        Set-IconState -State "Warning"
        Update-MenuState
        return $false
    }
}

# The release version, the same as abso/__version__.py (a test holds them equal).
$script:AppVersion = "1.4.1"

Write-TrayLog "ABSO backend resolved: $(Get-AbsoBackendCommandLine -CommandArgs @('--version'))"

function Get-TrayFileSha256 {
    <#
    .SYNOPSIS
    SHA256 of a file via .NET, without the Get-FileHash cmdlet.

    The wscript-launched hidden PowerShell host can fail to autoload
    Microsoft.PowerShell.Utility (observed on Canary builds), which makes
    Get-FileHash a CommandNotFoundException and silently blanked every hash
    in the runtime marker. Raw .NET needs no cmdlet resolution.
    #>
    param([string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            return ([System.BitConverter]::ToString($sha.ComputeHash($stream)) -replace "-", "").ToLowerInvariant()
        }
        finally {
            $sha.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
}

function Write-TrayRuntimeMarker {
    <#
    .SYNOPSIS
    Records the script version/hash that this running tray host loaded.

    Health checks compare this marker with the installed sidecar script so a
    file deploy cannot be mistaken for a live tray restart.
    #>
    try {
        $appRoot = Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "AdaptiveBattleStationOptimizer"
        if (-not (Test-Path -LiteralPath $appRoot)) {
            New-Item -Path $appRoot -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $markerPath = Join-Path $appRoot "tray-runtime.json"
        $scriptPath = if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) {
            $PSCommandPath
        }
        else {
            Join-Path $script:ScriptDir "ABSO-Tray.ps1"
        }
        $scriptHash = $null
        $scriptLastWrite = $null
        try {
            $scriptHash = Get-TrayFileSha256 -Path $scriptPath
            $scriptLastWrite = [System.IO.File]::GetLastWriteTimeUtc($scriptPath).ToString("o")
        } catch {}

        $moduleHashes = [ordered]@{}
        foreach ($moduleName in @(
            "ABSO-Theme.ps1",
            "ABSO-ThemePack.ps1",
            "ABSO-Icons.ps1",
            "ABSO-Notifications.ps1",
            "ABSO-Settings.ps1",
            "ABSO-StartupState.ps1",
            "ABSO-QuickPanel.ps1",
            "ABSO-Catalog.ps1",
            "ABSO-Apply.ps1",
            "ABSO-Menu.ps1",
            "ABSO-Dialogs.ps1",
            "ABSO-SessionWatch.ps1"
        )) {
            $modulePath = Join-Path $script:ScriptDir $moduleName
            if (-not (Test-Path -LiteralPath $modulePath)) { continue }
            try {
                $moduleHashes[$moduleName] = [ordered]@{
                    path = $modulePath
                    hash_sha256 = Get-TrayFileSha256 -Path $modulePath
                    last_write_utc = [System.IO.File]::GetLastWriteTimeUtc($modulePath).ToString("o")
                }
            } catch {}
        }

        $payload = [ordered]@{
            version = $script:AppVersion
            pid = $PID
            started_at_utc = [DateTime]::UtcNow.ToString("o")
            script_path = $scriptPath
            script_hash_sha256 = $scriptHash
            script_last_write_utc = $scriptLastWrite
            module_hashes = $moduleHashes
            backend_command = Get-AbsoBackendCommandLine -CommandArgs @("--version")
        }
        $jsonText = $payload | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($markerPath, $jsonText, $script:LogUtf8NoBom)
        Write-TrayLog "Tray runtime marker written: $markerPath"
    }
    catch {
        Write-TrayLog "Tray runtime marker write failed: $($_.Exception.Message)" -Level "WARN"
    }
}

Write-TrayRuntimeMarker


function Format-TrayUserFacingText {
    <#
    .SYNOPSIS
    Converts backend handler/setting identifiers into short tray-safe labels.
    #>
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }

    $friendly = $Text.Trim()
    $replacements = [ordered]@{
        "GraphicsSettingsHandler.mpo_disabled" = "Graphics settings (MPO)"
        "GraphicsSettingsHandler.disable_mpo" = "Graphics settings (MPO)"
        "WindowsSettingsHandler.game_mode" = "Windows Game Mode"
        "WindowsSettingsHandler.windowed_optimizations" = "Windows windowed optimizations"
        "WindowsSettingsHandler.vrr_optimize" = "Windows VRR optimization"
        "WindowsSettingsHandler.hdr" = "Windows HDR"
        "WindowsSettingsHandler.refresh_rate" = "Windows refresh rate"
        "WindowsSettingsHandler.max_refresh_rate" = "Windows refresh rate"
        "NvidiaSettingsHandler.monitor_adaptive_sync" = "Monitor Adaptive Sync"
        "NvidiaSettingsHandler.app_binding" = "NVIDIA app binding"
        "NvidiaSettingsHandler.frame_rate_cap" = "NVIDIA frame-rate cap"
        "OW2ConfigHandler.frame_rate_cap" = "Overwatch 2 frame-rate cap"
        "OW2ConfigHandler.window_mode" = "Overwatch 2 display mode"
        "GraphicsSettingsHandler" = "Graphics settings"
        "WindowsSettingsHandler" = "Windows display settings"
        "NvidiaSettingsHandler" = "NVIDIA settings"
        "OW2ConfigHandler" = "Overwatch 2 config"
        "ColorProfileSettingsHandler" = "Color profile"
        "DisplayColorRangeHandler" = "Display color range"
        "RegistrySettingsHandler" = "Windows registry settings"
        "PowerSettingsHandler" = "Power plan"
        "NetworkSettingsHandler" = "Network settings"
        "MouseSettingsHandler" = "Mouse settings"
        "MemorySettingsHandler" = "Memory settings"
        "ProcessPriorityHandler" = "Process priority"
    }

    foreach ($key in $replacements.Keys) {
        $friendly = $friendly -replace [regex]::Escape($key), $replacements[$key]
    }

    return (Format-TrayDisplayCopy -Text $friendly)
}

function Format-TrayDisplayCopy {
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }

    $display = "$Text".Trim()
    $display = [regex]::Replace(
        $display,
        '(?i)\bG[\s_-]?SYNC\b',
        'G-SYNC'
    )
    return $display
}

# ============================================================================
# LOAD SPLIT CORE MODULES (ordered by runtime initialization dependencies)
# ============================================================================

. (Join-Path $script:ScriptDir "ABSO-Catalog.ps1")
. (Join-Path $script:ScriptDir "ABSO-Apply.ps1")
. (Join-Path $script:ScriptDir "ABSO-Menu.ps1")
. (Join-Path $script:ScriptDir "ABSO-Dialogs.ps1")
. (Join-Path $script:ScriptDir "ABSO-SessionWatch.ps1")

# ============================================================================
# MAIN
# ============================================================================

function Start-TrayApp {
    if (-not (Wait-ExplorerShellReady -TimeoutSeconds 45)) {
        Write-TrayLog "Explorer shell not detected within startup wait window; continuing anyway" -Level "WARN"
    }
    else {
        # Race-prevention buffer is only needed at BOOT (explorer just started
        # initializing the notification area). For manual restarts via the tray
        # menu, explorer has been up for ages and the buffer is pure waste.
        $needsBootBuffer = $true
        try {
            $explorerProc = Get-Process -Name explorer -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($explorerProc) {
                $explorerUptime = (Get-Date) - $explorerProc.StartTime
                if ($explorerUptime.TotalSeconds -gt 30) {
                    $needsBootBuffer = $false
                }
            }
        } catch { }
        if ($needsBootBuffer) {
            # Boot scenario: notification area still spinning up.
            Start-Sleep -Milliseconds 1500
        }
    }

    # Load config (if not already loaded before catalog init) before testing theme sounds
    if (-not $script:TrayConfig) {
        $script:TrayConfig = Read-TrayConfig
    }
    Test-SoundFilesExist | Out-Null
    $script:EnableBalloonNotifications = [bool]$script:TrayConfig.notificationsEnabled
    $normalizeResult = Normalize-TrayConfigProfileIds -Config $script:TrayConfig
    $script:TrayConfig = $normalizeResult.Config
    if ($normalizeResult.Changed) {
        Write-TrayLog "Normalized retired profile ids in tray-config.json via alias map" -Level "INFO"
        Save-TrayConfig $script:TrayConfig
    }
    $script:LastAction = $null
    $script:LastActionTime = $null
    $script:AuditIssueCount = 0

    $script:notifyIcon = New-Object System.Windows.Forms.NotifyIcon
    Set-IconState -State "Idle"
    Set-TrayOperationTooltipText -Text "computa - Ready"
    $script:notifyIcon.Visible = $true
    Start-StartupIconSelfHeal

    # Restore startup state using the freshest candidate across state files and tray metadata.
    $script:activeProfile = $null
    $startupProfile = Resolve-StartupActiveProfile -Config $script:TrayConfig -ProfileMap $script:Profiles
    $script:TrayConfig = Set-StartupResolutionRecord -Config $script:TrayConfig -Record $startupProfile
    if ($startupProfile -and $startupProfile.sync_state_path) {
        try { [void](Repair-StartupActiveProfileState -Record $startupProfile) } catch {}
    }
    if ($startupProfile -and $startupProfile.status -eq "active" -and $startupProfile.id) {
        $script:activeProfile = "$($startupProfile.id)"
        $startupProfileName = if ($startupProfile.name) {
            Format-TrayDisplayCopy -Text "$($startupProfile.name)"
        }
        else {
            Get-TrayProfileDisplayName -ProfileId $script:activeProfile
        }
        $stateSource = if ($startupProfile.source) { "$($startupProfile.source)" } else { "startup_restore" }
        $restoreSource = Get-StartupRestoreStateSource -Source $stateSource
        $stateTimestamp = if ($startupProfile.timestamp) { "$($startupProfile.timestamp)" } else { (Get-Date).ToString("o") }
        $script:TrayConfig = Set-LastProfileState `
            -Config $script:TrayConfig `
            -Status "active" `
            -ProfileId $script:activeProfile `
            -ProfileName $startupProfileName `
            -Source $restoreSource `
            -Timestamp $stateTimestamp
        Write-TrayLog "Startup restore selected active profile '$($startupProfile.id)' from '$($startupProfile.source)' (decision=$($startupProfile.decision), timestamp=$($startupProfile.timestamp))"
    }
    elseif ($startupProfile -and $startupProfile.status -eq "restored") {
        Write-TrayLog "Startup restore selected no active profile from '$($startupProfile.source)' (decision=$($startupProfile.decision), timestamp=$($startupProfile.timestamp))"
    }
    else {
        Write-TrayLog "No previously active profile restored at startup"
    }
    $script:profileMenuItems = @()

    # Sweep any orphan power-switcher state file left over from older builds
    # whose Apply-Profile wrote a pre-game plan GUID. The writer was removed
    # so there is no recovery to do; the stale file is just clutter.
    try {
        $powerStateFile = Join-Path $script:ProjectRoot ".power_switcher_state.json"
        if (Test-Path $powerStateFile) {
            Remove-Item $powerStateFile -Force -ErrorAction SilentlyContinue
            Write-TrayLog "Removed orphan .power_switcher_state.json from older tray build"
        }
    } catch {
        Write-TrayLog "Power state cleanup failed: $($_.Exception.Message)" -Level "WARN"
    }

    # ═══════════════════════════════════════════════════════════════════════
    # HIDDEN FORM FOR HOTKEYS (WM_HOTKEY receiver)
    # ═══════════════════════════════════════════════════════════════════════

    # Create a NativeWindow subclass to handle WM_HOTKEY messages
    if (-not ("HotkeyMessageWindow" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Windows.Forms;

public class HotkeyMessageWindow : NativeWindow {
    public event EventHandler<int> HotkeyPressed;
    private const int WM_HOTKEY = 0x0312;

    public HotkeyMessageWindow() {
        CreateParams cp = new CreateParams();
        this.CreateHandle(cp);
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == WM_HOTKEY) {
            int id = m.WParam.ToInt32();
            if (HotkeyPressed != null)
                HotkeyPressed(this, id);
        }
        base.WndProc(ref m);
    }
}
"@ -ReferencedAssemblies System.Windows.Forms -ErrorAction SilentlyContinue
    }

    $script:HotkeyWindow = New-Object HotkeyMessageWindow

    # Also keep a hidden form for other uses
    $script:HiddenForm = New-Object System.Windows.Forms.Form
    $script:HiddenForm.Text = "ABSO_HotkeyReceiver"
    $script:HiddenForm.ShowInTaskbar = $false
    $script:HiddenForm.WindowState = [System.Windows.Forms.FormWindowState]::Minimized
    $script:HiddenForm.Visible = $false
    $script:HiddenForm.Show()
    $script:HiddenForm.Hide()

    # Register hotkeys using the NativeWindow handle
    try {
        $hotkeyRegistration = Register-GlobalHotkeys -WindowHandle $script:HotkeyWindow.Handle -Config $script:TrayConfig -Actions @{
            openMenu = {
                $mi = $script:notifyIcon.GetType().GetMethod(
                    "ShowContextMenu",
                    [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic
                )
                $mi.Invoke($script:notifyIcon, $null)
            }
            restore = {
                if ($script:activeProfile) {
                    Restore-Settings
                }
                else {
                    Show-Notification -Title "computa" -Message "No active profile to restore. Apply a profile first." -Type "Info" -ActionName "Restore" -ActionColor $script:Colors.AccentAmber
                    Set-TrayLastAction -Message "Restore hotkey ignored: no active profile"
                    Update-MenuState
                }
            }
        }

        # Wire up the HotkeyPressed event to dispatch to registered actions
        $script:HotkeyPressedSub = Register-ObjectEvent -InputObject $script:HotkeyWindow -EventName HotkeyPressed -Action {
            $hotkeyId = $Event.SourceEventArgs
            $action = Get-HotkeyAction -HotkeyId $hotkeyId
            if ($action) {
                & $action
            }
        }

        if ($hotkeyRegistration.Active -gt 0 -and $hotkeyRegistration.Failed -le 0) {
            Write-TrayLog "Global hotkeys active: $($hotkeyRegistration.Active)/$($hotkeyRegistration.Total)"
        }
        elseif ($hotkeyRegistration.Active -gt 0) {
            Write-TrayLog "Global hotkeys partially active: $($hotkeyRegistration.Active)/$($hotkeyRegistration.Total)" -Level "WARN"
        }
        else {
            Write-TrayLog "No global hotkeys active; configured keys may be unavailable" -Level "WARN"
        }
    }
    catch {
        Write-TrayLog "Failed to register hotkeys: $($_.Exception.Message)" -Level "WARN"
    }

    # ═══════════════════════════════════════════════════════════════════════
    # CONTEXT MENU
    # ═══════════════════════════════════════════════════════════════════════

    $menu = New-Object TileMenuStrip
    $menu.BackColor = $script:Colors.Background
    $menu.ForeColor = $script:Colors.Text
    $menu.ShowImageMargin = $true
    $menu.ShowCheckMargin = $false
    Set-TrayDropDownWidthBudget -DropDown $menu
    try {
        $menu.Renderer = New-Object DarkThemeRenderer
    }
    catch {
        $menu.Renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer
        $menu.Renderer.RoundedEdges = $false
        Write-TrayLog "DarkThemeRenderer failed, using fallback: $($_.Exception.Message)" -Level "WARN"
    }

    # Apply DWM rounded corners and dark mode to the context menu popup
    $menu.Add_Opened({
        [void](Sync-TrayBackendProfileState)
        [void](Request-ActiveProfileVerificationIfStale)
        Start-TrayMenuPulseTimer
        Start-TrayLoadCueWatch
        try {
            Set-TrayDropDownWidthBudget -DropDown $menu
            if ("DwmHelper" -as [type]) {
                [DwmHelper]::SetRoundedCorners($menu.Handle, 3)
                [DwmHelper]::SetDarkMode($menu.Handle)
            }
        } catch {}
    })
    $menu.Add_Closed({ Stop-TrayMenuPulseTimer; Stop-TrayLoadCueWatch })

    # Also apply DWM to any submenu dropdowns as they open
    $menu.Add_ItemAdded({
        param($s, $e)
        $item = $e.Item
        if ($item -is [System.Windows.Forms.ToolStripMenuItem]) {
            Set-TrayDropDownWidthBudget -DropDown $item.DropDown
            # Keep flyouts attached on multi-monitor rigs: pick the drop side
            # against the root menu's own screen before the dropdown positions,
            # so a variant flyout never opens across the monitor seam.
            $item.Add_DropDownOpening({
                param($senderItem, $openingArgs)
                try {
                    $senderItem.DropDownDirection = Get-TraySubmenuDropDownDirection -Item $senderItem
                } catch {}
            })
            $item.DropDown.Add_Opened({
                param($ds, $de)
                try {
                    Set-TrayDropDownWidthBudget -DropDown $ds
                    if ("DwmHelper" -as [type]) {
                        [DwmHelper]::SetRoundedCorners($ds.Handle, 3)
                        [DwmHelper]::SetDarkMode($ds.Handle)
                    }
                } catch {}
            })
        }
    })

    # ─── HEADER ───

    # The brand line: mark, name and version, and this PC's GPU and displays
    # on the right. The renderer paints all of it (Tag __brand_header__).
    $sysInfo = Get-SystemInfo
    $header = New-Object System.Windows.Forms.ToolStripMenuItem
    $header.Tag = "__brand_header__"
    $header.Text = "computa|v$($script:AppVersion)"
    $header.AccessibleDescription = "$($sysInfo.GPU)  $([char]0x00B7)  $($sysInfo.DisplaySummary)"
    $header.AutoSize = $false
    $header.Size = New-Object System.Drawing.Size(480, 32)
    $header.Enabled = $false
    $header.BackColor = $script:Colors.BackgroundDark
    $header.ForeColor = $script:Colors.AccentGold
    $header.Image = New-ActionBitmap -Action "Brand" -Color $script:Colors.AccentGold
    $menu.Items.Add($header) | Out-Null

    # ─── ACTIVE PROFILE CARD ───

    $script:statusItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:statusItem.Tag = "__hero_banner__"
    $script:statusItem.AutoSize = $false
    $script:statusItem.Size = New-Object System.Drawing.Size(480, 70)
    $script:statusItem.Padding = New-Object System.Windows.Forms.Padding(0)
    $script:statusItem.Margin = New-Object System.Windows.Forms.Padding(0)
    $script:statusItem.Enabled = $false
    $script:statusItem.BackColor = $script:Colors.BackgroundDark
    $script:statusItem.Font = $script:FontMenuRowBold
    Set-TrayActiveStatusItemFromState
    $menu.Items.Add($script:statusItem) | Out-Null

    # Audit status item (hidden until audit is run)
    $script:auditStatusItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:auditStatusItem.Text = ""
    $script:auditStatusItem.AccessibleName = "__status_bar__"
    $script:auditStatusItem.AccessibleDescription = "AUDIT"
    $script:auditStatusItem.Enabled = $false
    $script:auditStatusItem.BackColor = $script:Colors.BackgroundDark
    $script:auditStatusItem.ForeColor = $script:Colors.AccentGreen
    $script:auditStatusItem.Font = New-Object System.Drawing.Font("Segoe UI", 8.6)
    $script:auditStatusItem.Image = New-AuditStatusBitmap -Color $script:Colors.AccentGreen
    $script:auditStatusItem.Visible = $false
    $menu.Items.Add($script:auditStatusItem) | Out-Null

    # ─── SEARCH ───

    $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    $searchBox = New-Object System.Windows.Forms.ToolStripTextBox
    $searchBox.Size = New-Object System.Drawing.Size(388, 26)
    $searchBox.BackColor = $script:Colors.BackgroundLight
    $searchBox.ForeColor = $script:Colors.Text
    $searchBox.Font = $script:FontMenuRow
    $searchBox.ToolTipText = "Search profiles... (type to filter)"
    # Placeholder text
    $searchBox.Text = "Search profiles..."
    $searchBox.ForeColor = $script:Colors.TextDim
    $script:searchIsPlaceholder = $true

    $searchBox.Add_GotFocus({
        if ($script:searchIsPlaceholder) {
            $script:searchIsPlaceholder = $false
            $this.Text = ""
            $this.ForeColor = $script:Colors.Text
        }
    })
    $searchBox.Add_LostFocus({
        if ($this.Text -eq "") {
            $script:searchIsPlaceholder = $true
            $this.Text = "Search profiles..."
            $this.ForeColor = $script:Colors.TextDim
        }
    })

    $script:searchStatusItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:searchStatusItem.Text = ""
    $script:searchStatusItem.AccessibleName = "__status_bar__"
    $script:searchStatusItem.AccessibleDescription = "SEARCH"
    $script:searchStatusItem.Enabled = $false
    $script:searchStatusItem.Visible = $false
    $script:searchStatusItem.BackColor = $script:Colors.BackgroundDark
    $script:searchStatusItem.ForeColor = $script:Colors.TextDim
    $script:searchStatusItem.Font = $script:FontEyebrow
    $script:searchStatusItem.Image = New-ActionBitmap -Action "Search" -Color $script:Colors.TextDim

    $searchBox.Add_TextChanged({
        if (-not $script:searchIsPlaceholder) {
            $query = $this.Text
            $matchedIds = Find-Profiles -Query $query
            Set-TraySearchStatus -Query $query -MatchedIds $matchedIds
            foreach ($item in $script:profileMenuItems) {
                $item.Visible = ($matchedIds -contains $item.Tag)
            }
            # Also filter recent-profile section items so search stays consistent
            $hasQuery = -not [string]::IsNullOrWhiteSpace($query)
            $anyRecentMatch = $false
            foreach ($recentItem in @($script:RecentMenuSectionItems)) {
                if ($recentItem -is [System.Windows.Forms.ToolStripMenuItem] -and $recentItem.Enabled -and $recentItem.Tag) {
                    $recentMatches = (-not $hasQuery) -or ($matchedIds -contains "$($recentItem.Tag)")
                    $recentItem.Visible = $recentMatches
                    if ($recentMatches) { $anyRecentMatch = $true }
                }
            }
            foreach ($recentItem in @($script:RecentMenuSectionItems)) {
                if (-not ($recentItem -is [System.Windows.Forms.ToolStripMenuItem] -and $recentItem.Enabled -and $recentItem.Tag)) {
                    $recentItem.Visible = (-not $hasQuery) -or $anyRecentMatch
                }
            }
            # Show/hide game group submenus based on whether any children match
            foreach ($submenuItem in $script:gameGroupSubmenus) {
                $hasVisible = $false
                foreach ($child in $submenuItem.DropDownItems) {
                    if (
                        $child -is [System.Windows.Forms.ToolStripMenuItem] -and
                        $child.Tag -ne "__game_flyout_header__" -and
                        $child.Visible
                    ) {
                        $hasVisible = $true
                        break
                    }
                }
                $submenuItem.Visible = $hasVisible
            }
            # Show/hide category headers
            foreach ($catItem in $script:categoryHeaders) {
                $cat = $catItem.Tag
                $hasVisible = $false
                foreach ($pItem in $script:profileMenuItems) {
                    if ($pItem.Visible -and $script:Profiles[$pItem.Tag] -and $script:Profiles[$pItem.Tag].Cat -eq $cat) {
                        $hasVisible = $true
                        break
                    }
                }
                # Also check game group submenus under this category
                foreach ($submenuItem in $script:gameGroupSubmenus) {
                    if ($submenuItem.Visible -and $submenuItem.Tag -eq $cat) {
                        $hasVisible = $true
                        break
                    }
                }
                $catItem.Visible = $hasVisible
            }
        }
    })
    $menu.Items.Add($searchBox) | Out-Null
    $menu.Items.Add($script:searchStatusItem) | Out-Null

    # --- Derive game groups from catalog metadata ---
    # The Python manifest now carries explicit group/variant labels so games
    # appear once with their SDR/HDR/sync options underneath. The suffix list
    # remains only as a fallback for stale caches or user YAML profiles.
    $variantSuffixes = @(
        "-online-gsync-hdr-capture", "-online-gsync-hdr",
        "-gsync-hdr-capture", "-gsync-capture",
        "-online-gsync", "-offline-gsync-hdr",
        "-offline-hdr", "-online-hdr", "-console-parity-hdr", "-hdr-capture",
        "-universal-hdr", "-gsync-hdr", "-tournament-sim-144hz",
        "-console-parity", "-300hz-max", "-streaming-hdr", "-streaming",
        "-offline", "-online", "-vrr-lab", "-gsync", "-hdr", "-sdr",
        "-universal", "-capture"
    )

    function Get-GameGroup {
        param([string]$ProfileId)
        $profile = $null
        if ($script:Profiles -and $script:Profiles.Contains($ProfileId)) {
            $profile = $script:Profiles[$ProfileId]
        }
        if ($profile -and -not [string]::IsNullOrWhiteSpace("$($profile.GameGroup)")) {
            return "$($profile.GameGroup)"
        }
        foreach ($suffix in $variantSuffixes) {
            if ($ProfileId.EndsWith($suffix)) {
                return $ProfileId.Substring(0, $ProfileId.Length - $suffix.Length)
            }
        }
        return $ProfileId
    }

    function Get-GameGroupName {
        param([string]$ProfileId)
        $profile = $null
        if ($script:Profiles -and $script:Profiles.Contains($ProfileId)) {
            $profile = $script:Profiles[$ProfileId]
        }
        if ($profile -and -not [string]::IsNullOrWhiteSpace("$($profile.GroupName)")) {
            return (Format-TrayDisplayCopy -Text "$($profile.GroupName)")
        }
        if ($profile -and $profile.Name) {
            return ((Format-TrayDisplayCopy -Text "$($profile.Name)") -replace '(:|\s+-\s+).*$', '')
        }
        return $ProfileId
    }

    function Get-ProfileVariantLabel {
        param([string]$ProfileId)
        $profile = $null
        if ($script:Profiles -and $script:Profiles.Contains($ProfileId)) {
            $profile = $script:Profiles[$ProfileId]
        }
        if ($profile -and -not [string]::IsNullOrWhiteSpace("$($profile.Variant)")) {
            return (Format-TrayDisplayCopy -Text "$($profile.Variant)")
        }
        if ($profile -and $profile.Name) { return (Format-TrayDisplayCopy -Text "$($profile.Name)") }
        return $ProfileId
    }

    function Get-ProfileMenuDisplayText {
        param([string]$ProfileId, [bool]$InSubmenu = $false)
        $profile = $null
        if ($script:Profiles -and $script:Profiles.Contains($ProfileId)) {
            $profile = $script:Profiles[$ProfileId]
        }
        if ($InSubmenu) { return (Get-ProfileVariantLabel -ProfileId $ProfileId) }
        if ($profile -and $profile.Name) { return (Format-TrayDisplayCopy -Text "$($profile.Name)") }
        return $ProfileId
    }

    function New-TrayProfileMenuImage {
        param(
            [string]$ProfileId,
            [bool]$IsActive = $false,
            [bool]$InSubmenu = $false,
            [bool]$ShowSyncBadge = $false,
            [bool]$FavoriteBadge = $false
        )

        $profile = $null
        if ($script:Profiles -and $script:Profiles.Contains($ProfileId)) {
            $profile = $script:Profiles[$ProfileId]
        }

        $category = if ($profile -and -not [string]::IsNullOrWhiteSpace("$($profile.Cat)")) { "$($profile.Cat)" } else { "Other" }
        $catColor = Get-TrayProfileAccentColor -ProfileId $ProfileId -Profile $profile -Fallback $script:Colors.Text
        $gameGroup = Get-TrayProfileGameGroup -ProfileId $ProfileId -Profile $profile
        $variant = if ($profile -and $profile.Variant) { "$($profile.Variant)" } else { "" }
        $modeBadge = if ("$ProfileId" -match '(?i)capture' -or $variant -match '(?i)capture') {
            "capture"
        }
        elseif ($variant -match '(?i)\bHDR\b' -or "$ProfileId" -match '(?i)-hdr($|-)' ) {
            "hdr"
        }
        else {
            ""
        }

        if ($IsActive) {
            $pendingApplyBadge = -not [string]::IsNullOrWhiteSpace((Get-ActiveProfilePendingApplyText))
            $windowsRestartBadge = (
                -not $pendingApplyBadge -and
                -not [string]::IsNullOrWhiteSpace((Get-ActiveProfileRebootPendingText))
            )
            $verificationBadge = (
                -not $pendingApplyBadge -and
                -not $windowsRestartBadge -and
                -not [string]::IsNullOrWhiteSpace((Get-ActiveProfileVerificationInProgressText))
            )
            return New-ActiveGameBitmap `
                -GameGroup $gameGroup `
                -Color $catColor `
                -Category $category `
                -ModeBadge $modeBadge `
                -FavoriteBadge $FavoriteBadge `
                -PendingApplyBadge $pendingApplyBadge `
                -WindowsRestartBadge $windowsRestartBadge `
                -VerificationBadge $verificationBadge
        }

        if ($FavoriteBadge -and (Get-Command New-FavoriteGameBitmap -ErrorAction SilentlyContinue)) {
            $syncMode = if ($profile -and $profile.SyncMode) { $profile.SyncMode } else { "agnostic" }
            return New-FavoriteGameBitmap `
                -GameGroup $gameGroup `
                -Color $catColor `
                -Category $category `
                -SyncMode $syncMode `
                -ModeBadge $modeBadge
        }

        if ($InSubmenu -or $ShowSyncBadge) {
            $syncMode = if ($profile -and $profile.SyncMode) { $profile.SyncMode } else { "agnostic" }
            return New-GameSyncBadgeBitmap `
                -GameGroup $gameGroup `
                -Color $catColor `
                -Category $category `
                -SyncMode $syncMode `
                -ModeBadge $modeBadge
        }

        return New-GameBitmap -GameGroup $gameGroup -Color $catColor -Category $category
    }

    function New-TrayGameGroupMedallionBitmap {
        param(
            [string]$GameGroup,
            [System.Drawing.Color]$Color,
            [string]$Category = "Other"
        )

        $mark = New-GameBitmap -GameGroup $GameGroup -Color $Color -Category $Category
        if (-not $mark) { return $null }

        $bmp = New-TrayMenuMarkBitmap
        $g = Get-TrayMenuMarkGraphics -Bitmap $bmp
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)

        $glowBrush = New-Object System.Drawing.SolidBrush -ArgumentList (
            [System.Drawing.Color]::FromArgb(42, $Color.R, $Color.G, $Color.B)
        )
        $backBrush = New-Object System.Drawing.SolidBrush -ArgumentList $script:Colors.BackgroundDark
        $ringPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(150, $Color.R, $Color.G, $Color.B), 1
        )
        $arcPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(90, $Color.R, $Color.G, $Color.B), 1
        )
        $arcPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $arcPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round

        try {
            $g.FillEllipse($glowBrush, 0, 0, 16, 16)
            $g.FillEllipse($backBrush, 2, 2, 12, 12)
            $g.DrawEllipse($ringPen, 2, 2, 12, 12)
            $g.DrawArc($arcPen, 1, 1, 14, 14, 215, 50)
            $g.DrawImage($mark, (New-Object System.Drawing.Rectangle(3, 3, 10, 10)))
        }
        finally {
            $arcPen.Dispose()
            $ringPen.Dispose()
            $backBrush.Dispose()
            $glowBrush.Dispose()
            $g.Dispose()
            $mark.Dispose()
        }

        return $bmp
    }

    function Get-TrayProfileMenuAccent {
        param([string]$ProfileId, [object]$Profile)

        $baseColor = Get-CategoryColor -Category $Profile.Cat -Fallback $script:Colors.Text
        $gameGroup = Get-GameGroup -ProfileId $ProfileId
        if (Get-Command Get-GameAccentColor -ErrorAction SilentlyContinue) {
            return Get-GameAccentColor -GameGroup $gameGroup -FallbackColor $baseColor
        }
        return $baseColor
    }

    function Get-ProfileMenuChipText {
        param([string]$ProfileId, [object]$Profile)

        if (-not $Profile) { return "" }

        $variant = if ($Profile.Variant) { "$($Profile.Variant)" } else { "" }
        $syncMode = if ($Profile.SyncMode) { "$($Profile.SyncMode)".ToLowerInvariant() } else { "" }
        if ("$ProfileId" -match '(?i)capture' -or $variant -match '(?i)capture') { return "CAPTURE" }
        if ($syncMode -eq "on") { return "G-SYNC" }
        if ($syncMode -eq "off") { return "NO-SYNC" }
        if ($variant -match '(?i)\bHDR\b' -or "$ProfileId" -match '(?i)-hdr($|-)' ) { return "HDR" }
        if ($variant -match '(?i)\bSDR\b' -or "$ProfileId" -match '(?i)-sdr($|-)' ) { return "SDR" }
        if ($variant -match '(?i)\bonline\b') { return "ONLINE" }
        if ($variant -match '(?i)\boffline\b') { return "OFFLINE" }
        return ""
    }

    function Get-ProfileMenuActiveStateChipText {
        param([string]$ProfileId)

        if ([string]::IsNullOrWhiteSpace($ProfileId)) { return "" }
        if ([string]::IsNullOrWhiteSpace([string]$script:activeProfile)) { return "" }
        if ("$ProfileId" -ne "$script:activeProfile") { return "" }
        if (Get-ActiveProfilePendingApplyText) { return "FIX" }
        if (Get-ActiveProfileRebootPendingText) { return "RESTART" }
        if (Get-ActiveProfileVerificationInProgressText) { return "CHECK" }
        if (Get-ActiveProfileManualStepText) { return "MANUAL" }
        return ""
    }

    function Get-ProfileMenuActiveStateTooltipText {
        param([string]$ProfileId)

        if ([string]::IsNullOrWhiteSpace($ProfileId)) { return "" }
        if ([string]::IsNullOrWhiteSpace([string]$script:activeProfile)) { return "" }
        if ("$ProfileId" -ne "$script:activeProfile") { return "" }

        $pendingText = Get-ActiveProfilePendingApplyText
        if (-not [string]::IsNullOrWhiteSpace($pendingText)) {
            if ($script:ActiveProfileVerificationStatus -eq "mismatch") {
                return "Active state: profile mismatch for $pendingText"
            }
            return "Active state: pending profile fix for $pendingText"
        }

        $rebootText = Get-ActiveProfileRebootPendingText
        if (-not [string]::IsNullOrWhiteSpace($rebootText)) {
            return "Active state: Windows restart required for $rebootText"
        }

        if (Get-ActiveProfileVerificationInProgressText) {
            return "Active state: checking profile state"
        }

        return ""
    }

    function Set-TrayProfileMenuItemTooltipState {
        param(
            [System.Windows.Forms.ToolStripMenuItem]$Item,
            [string]$StateText = ""
        )

        if (-not $Item) { return }

        # Native ToolStrip tooltips float over the owner-drawn profile list.
        # State is rendered by row chips and the active-profile status rows.
        $Item.ToolTipText = ""
    }

    function Get-TrayProfileChipPaddingRight {
        param([int]$ChipCount)

        if ($ChipCount -le 0) { return 0 }
        return [Math]::Min(260, 82 + (($ChipCount - 1) * 72))
    }

    function Set-TrayProfileMenuItemMetadata {
        param(
            [System.Windows.Forms.ToolStripMenuItem]$Item,
            [string]$ProfileId,
            [object]$Profile,
            [string]$ExtraChipText = ""
        )

        if (-not $Item) { return }
        $chipText = Get-ProfileMenuChipText -ProfileId $ProfileId -Profile $Profile
        $stateChipText = Get-ProfileMenuActiveStateChipText -ProfileId $ProfileId
        $stateTooltipText = Get-ProfileMenuActiveStateTooltipText -ProfileId $ProfileId
        if (
            [string]::IsNullOrWhiteSpace($ExtraChipText) -and
            $Item.AccessibleDescription -and
            "$($Item.AccessibleDescription)" -match '(^|\|)RECENT(\||$)'
        ) {
            $ExtraChipText = "RECENT"
        }
        $chips = @()
        if (-not [string]::IsNullOrWhiteSpace($chipText)) { $chips += $chipText }
        if (-not [string]::IsNullOrWhiteSpace($ExtraChipText)) { $chips += $ExtraChipText.Trim().ToUpperInvariant() }
        if (-not [string]::IsNullOrWhiteSpace($stateChipText)) { $chips += $stateChipText }
        if ($chips.Count -le 0) {
            $Item.AccessibleName = "__profile_menu_item__"
            $Item.AccessibleDescription = ""
            $Item.Padding = New-Object System.Windows.Forms.Padding(0)
            Set-TrayProfileMenuItemTooltipState -Item $Item -StateText $stateTooltipText
            return
        }

        $Item.AccessibleName = "__profile_menu_item__"
        $Item.AccessibleDescription = ($chips -join "|")
        $paddingRight = Get-TrayProfileChipPaddingRight -ChipCount $chips.Count
        $Item.Padding = New-Object System.Windows.Forms.Padding(0, 0, $paddingRight, 0)
        Set-TrayProfileMenuItemTooltipState -Item $Item -StateText $stateTooltipText
    }

    function Get-GameFlyoutHeaderSummaryChips {
        param([string[]]$ProfileIds)

        $syncOn = 0
        $syncOff = 0
        $hdr = 0
        $capture = 0
        foreach ($profileId in @($ProfileIds)) {
            if (-not $profileId -or -not $script:Profiles.Contains($profileId)) { continue }
            $profile = $script:Profiles[$profileId]
            $variant = if ($profile.Variant) { "$($profile.Variant)" } else { "" }
            $syncMode = if ($profile.SyncMode) { "$($profile.SyncMode)".ToLowerInvariant() } else { "" }
            if ($syncMode -eq "on") { $syncOn += 1 }
            elseif ($syncMode -eq "off") { $syncOff += 1 }
            if ("$profileId" -match '(?i)-hdr($|-)' -or $variant -match '(?i)\bHDR\b') { $hdr += 1 }
            if ("$profileId" -match '(?i)capture' -or $variant -match '(?i)capture') { $capture += 1 }
        }

        $chips = @()
        if ($syncOn -gt 0) { $chips += "${syncOn} G-SYNC" }
        if ($syncOff -gt 0) { $chips += "${syncOff} NO-SYNC" }
        if ($hdr -gt 0) { $chips += "${hdr} HDR" }
        if ($capture -gt 0) { $chips += "${capture} CAP" }
        return ($chips -join "|")
    }

    function Get-CategoryHeaderSummaryChips {
        param(
            [int]$GameCount,
            [int]$ProfileCount
        )

        $gameLabel = if ($GameCount -eq 1) { "game" } else { "games" }
        $profileLabel = if ($ProfileCount -eq 1) { "profile" } else { "profiles" }
        return "$GameCount $gameLabel, $ProfileCount $profileLabel"
    }

    function Get-TraySectionHeaderSummaryChips {
        param(
            [int]$ItemCount,
            [string]$ItemSingular,
            [string]$ItemPlural,
            [int]$GameCount = 0
        )

        $safeItemCount = [Math]::Max(0, $ItemCount)
        $itemLabel = if ($safeItemCount -eq 1) { $ItemSingular } else { $ItemPlural }
        if ($GameCount -gt 0) {
            $safeGameCount = [Math]::Max(0, $GameCount)
            $gameLabel = if ($safeGameCount -eq 1) { "game" } else { "games" }
            return "$safeItemCount $itemLabel, $safeGameCount $gameLabel"
        }
        return "$safeItemCount $itemLabel"
    }

    function Set-TraySectionHeaderVisualState {
        param(
            [System.Windows.Forms.ToolStripMenuItem]$Item,
            [string]$ChipText
        )

        if (-not $Item) { return }
        $Item.AccessibleName = "__section_header__"
        $Item.AccessibleDescription = ""
        if (-not [string]::IsNullOrWhiteSpace($ChipText)) {
            $Item.ToolTipText = $ChipText.Trim()
        }
        # Space-above > space-below so the band binds to the rows it labels
        # (the eyebrow font is small; padding keeps the band proportionate).
        $Item.Padding = New-Object System.Windows.Forms.Padding(0, 7, 0, 3)
    }

    # ─── FAVORITES ───

    $favProfiles = @()
    foreach ($favId in $script:TrayConfig.favorites) {
        if ($script:Profiles.Contains($favId)) {
            $favProfiles += $favId
        }
    }

    if ($favProfiles.Count -gt 0) {
        $favoriteHeaderGameGroups = [System.Collections.Generic.List[string]]::new()
        $favoriteHeaderGroupKeys = @{}
        foreach ($favId in $favProfiles) {
            if (-not $script:Profiles.Contains($favId)) { continue }
            $favoriteGroup = Get-GameGroup -ProfileId $favId
            if ([string]::IsNullOrWhiteSpace($favoriteGroup)) { continue }
            $favoriteGroupKey = "$favoriteGroup".Trim().ToLowerInvariant()
            if ($favoriteHeaderGroupKeys.ContainsKey($favoriteGroupKey)) { continue }
            $favoriteHeaderGroupKeys[$favoriteGroupKey] = $true
            if ($favoriteHeaderGameGroups.Count -lt 3) {
                [void]$favoriteHeaderGameGroups.Add($favoriteGroup)
            }
        }

        $favLabel = New-Object System.Windows.Forms.ToolStripMenuItem
        $favLabel.Text = "FAVORITES"
        $favLabel.Enabled = $false
        $favLabel.BackColor = $script:Colors.Background
        $favLabel.ForeColor = Get-TraySectionHeaderTint -Section "Favorites"
        $favLabel.Font = $script:FontSectionHeader
        Set-TraySectionHeaderVisualState `
            -Item $favLabel `
            -ChipText (Get-TraySectionHeaderSummaryChips `
                -ItemCount $favProfiles.Count `
                -ItemSingular "favorite" `
                -ItemPlural "favorites" `
                -GameCount $favoriteHeaderGroupKeys.Count)
        $favLabel.Image = $null
        $menu.Items.Add($favLabel) | Out-Null
        $script:favSectionLabel = $favLabel

        foreach ($favId in $favProfiles) {
            $p = $script:Profiles[$favId]
            $catColor = Get-CategoryColor -Category $p.Cat -Fallback $script:Colors.Text
            $gameColor = Get-TrayProfileMenuAccent -ProfileId $favId -Profile $p
            $item = New-Object System.Windows.Forms.ToolStripMenuItem
            $item.Text = Get-TrayProfileObjectDisplayName -Profile $p -Fallback $favId
            $item.Tag = $favId
            $item.Image = New-TrayProfileMenuImage `
                -ProfileId $favId `
                -IsActive ($favId -eq $script:activeProfile) `
                -ShowSyncBadge $true `
                -FavoriteBadge $true
            $item.BackColor = $script:Colors.Background
            $item.ForeColor = $gameColor
            $item.Font = $script:FontMenuRow
            Set-TrayProfileMenuItemMetadata -Item $item -ProfileId $favId -Profile $p
            Set-TrayMenuTileFace -Item $item -ProfileId $favId -ShowVariant
            $item.Add_Click({
                param($s, $ev)
                Apply-Profile $s.Tag
            }.GetNewClosure())
            Register-TrayProfileHoverPreview -Item $item -ProfileId $favId
            $menu.Items.Add($item) | Out-Null
            $script:profileMenuItems += $item
        }
    }

    # ─── RECENT ───
    # Built by Update-TrayRecentMenuSection, which Update-MenuState runs again
    # whenever the recent list or the active profile changes. It inserts above
    # the separator that opens the PROFILES section.

    # ─── PROFILES (game submenus with sync badges) ───

    $profilesSeparator = New-Object System.Windows.Forms.ToolStripSeparator
    $menu.Items.Add($profilesSeparator) | Out-Null
    $script:RecentMenuSectionMenu = $menu
    $script:RecentMenuSectionAnchor = $profilesSeparator
    Update-TrayRecentMenuSection

    $profilesHeaderGameGroups = [System.Collections.Generic.List[string]]::new()
    $profilesHeaderGroupKeys = @{}
    $profilesVisibleCount = 0
    foreach ($id in $script:Profiles.Keys) {
        $p = $script:Profiles[$id]
        if ($null -ne $p.TrayVisible -and -not [bool]$p.TrayVisible) { continue }
        $profilesVisibleCount += 1
        $profileHeaderGroup = Get-GameGroup -ProfileId $id
        if ([string]::IsNullOrWhiteSpace($profileHeaderGroup)) { continue }
        $profileHeaderGroupKey = "$profileHeaderGroup".Trim().ToLowerInvariant()
        if ($profilesHeaderGroupKeys.ContainsKey($profileHeaderGroupKey)) { continue }
        $profilesHeaderGroupKeys[$profileHeaderGroupKey] = $true
        if ($profilesHeaderGameGroups.Count -lt 3) {
            [void]$profilesHeaderGameGroups.Add($profileHeaderGroup)
        }
    }

    $profilesLabel = New-Object System.Windows.Forms.ToolStripMenuItem
    $profilesLabel.Text = "PROFILES"
    $profilesLabel.Enabled = $false
    $profilesLabel.BackColor = $script:Colors.BackgroundDark
    $profilesLabel.ForeColor = Get-TraySectionHeaderTint -Section "Profiles"
    $profilesLabel.Font = $script:FontSectionHeader
    Set-TraySectionHeaderVisualState `
        -Item $profilesLabel `
        -ChipText (Get-TraySectionHeaderSummaryChips `
            -ItemCount $profilesVisibleCount `
            -ItemSingular "profile" `
            -ItemPlural "profiles" `
            -GameCount $profilesHeaderGroupKeys.Count)
    $profilesLabel.Image = $null
    $menu.Items.Add($profilesLabel) | Out-Null

    # Helper to create a profile menu item (used in both direct items and submenus)
    function New-ProfileMenuItem {
        param([string]$ProfileId, [bool]$InSubmenu = $false, [bool]$ShowBadge = $false)
        $p = $script:Profiles[$ProfileId]
        $isFav = Test-Favorite -ProfileId $ProfileId -Config $script:TrayConfig
        $catColor = Get-CategoryColor -Category $p.Cat -Fallback $script:Colors.Text
        $gameColor = Get-TrayProfileMenuAccent -ProfileId $ProfileId -Profile $p

        $item = New-Object System.Windows.Forms.ToolStripMenuItem
        $item.Text = Get-ProfileMenuDisplayText -ProfileId $ProfileId -InSubmenu $InSubmenu
        $item.Image = New-TrayProfileMenuImage `
            -ProfileId $ProfileId `
            -IsActive ($ProfileId -eq $script:activeProfile) `
            -InSubmenu $InSubmenu `
            -ShowSyncBadge $ShowBadge `
            -FavoriteBadge $isFav

        $item.Tag = $ProfileId
        $item.BackColor = $script:Colors.Background
        $item.ForeColor = $gameColor
        $item.Font = $script:FontMenuRow

        Set-TrayProfileMenuItemMetadata -Item $item -ProfileId $ProfileId -Profile $p

        $item.Add_Click({
            param($s, $ev)
            Apply-Profile $s.Tag
        }.GetNewClosure())
        Register-TrayProfileHoverPreview -Item $item -ProfileId $ProfileId

        return $item
    }

    function New-GameFlyoutHeaderItem {
        param(
            [object]$GroupInfo,
            [string]$GameGroup,
            [string]$Category,
            [System.Drawing.Color]$CategoryColor,
            [int]$VariantCount,
            [string[]]$ProfileIds = @()
        )

        $gameColor = if (Get-Command Get-GameAccentColor -ErrorAction SilentlyContinue) {
            Get-GameAccentColor -GameGroup $GameGroup -FallbackColor $CategoryColor
        }
        else {
            $CategoryColor
        }
        $variantLabel = if ($VariantCount -eq 1) { "1 choice" } else { "$VariantCount choices" }
        $headerItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $headerItem.Text = "$($GroupInfo.Name)  |  $variantLabel"
        $headerItem.Tag = "__game_flyout_header__"
        $headerItem.AccessibleName = "__game_flyout_header__"
        $headerItem.AccessibleDescription = Get-GameFlyoutHeaderSummaryChips -ProfileIds $ProfileIds
        $headerItem.Padding = New-Object System.Windows.Forms.Padding(0, 0, 76, 0)
        $headerItem.Enabled = $false
        $headerItem.BackColor = $script:Colors.BackgroundDark
        $headerItem.ForeColor = $gameColor
        $headerItem.Font = $script:FontEyebrow
        $headerItem.Image = New-TrayGameGroupMedallionBitmap -GameGroup $GameGroup -Color $gameColor -Category $Category
        $headerItem.ToolTipText = "Game group header for $($GroupInfo.Name): $variantLabel"
        return $headerItem
    }

    # Group visible profiles by category, then by game. Each game appears once;
    # SDR/HDR/sync/capture choices live under that game's flyout.
    $catGameGroups = [ordered]@{}

    foreach ($id in $script:Profiles.Keys) {
        $p = $script:Profiles[$id]
        if ($null -ne $p.TrayVisible -and -not [bool]$p.TrayVisible) { continue }
        $gameGroup = Get-GameGroup -ProfileId $id
        $cat = Normalize-TrayCategory -Category $p.Cat
        if (-not $catGameGroups.Contains($cat)) {
            $catGameGroups[$cat] = [ordered]@{}
        }
        if (-not $catGameGroups[$cat].Contains($gameGroup)) {
            $catGameGroups[$cat][$gameGroup] = @()
        }
        $catGameGroups[$cat][$gameGroup] += $id
    }

    $script:categoryHeaders = @()
    $script:gameGroupSubmenus = @()

    # Build category order dynamically: use preferred order for known
    # categories, append any user-defined categories alphabetically.
    $preferredMergedOrder = @("Desktop", "Fighting", "Shooters", "RPGs", "Other")
    $mergedCategoryOrder = @()
    foreach ($cat in $preferredMergedOrder) {
        if ($catGameGroups.Contains($cat)) { $mergedCategoryOrder += $cat }
    }
    foreach ($cat in ($catGameGroups.Keys | Sort-Object)) {
        if ($mergedCategoryOrder -notcontains $cat) { $mergedCategoryOrder += $cat }
    }

    foreach ($cat in $mergedCategoryOrder) {
        if (-not $catGameGroups.Contains($cat)) { continue }

        $catColor = if ($script:CategoryColors.ContainsKey($cat)) { $script:CategoryColors[$cat] } else { $script:Colors.Text }
        $catGameCount = @($catGameGroups[$cat].Keys).Count
        $catProfileCount = 0
        foreach ($gameGroupKey in $catGameGroups[$cat].Keys) {
            $catProfileCount += @($catGameGroups[$cat][$gameGroupKey]).Count
        }
        $catItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $catItem.Text = $cat
        $catItem.Tag = $cat
        $catItem.AccessibleName = "__category_header__"
        $catItem.AccessibleDescription = ""
        $catItem.ToolTipText = Get-CategoryHeaderSummaryChips -GameCount $catGameCount -ProfileCount $catProfileCount
        # Air above each section: headers separate blocks with space, not bands.
        $catItem.Padding = New-Object System.Windows.Forms.Padding(0, 12, 0, 4)
        $catItem.Image = $null
        $catItem.Enabled = $false
        $catItem.BackColor = $script:Colors.Background
        $catItem.ForeColor = Get-TrayCategoryHeaderTint -Category $cat -CategoryColor $catColor
        $catItem.Font = $script:FontCategoryHeader
        $menu.Items.Add($catItem) | Out-Null
        $script:categoryHeaders += $catItem

        $groupInfos = @()
        foreach ($gameGroup in $catGameGroups[$cat].Keys) {
            $profileIds = @($catGameGroups[$cat][$gameGroup] | Sort-Object `
                @{ Expression = { if ($script:Profiles[$_].Rank) { [int]$script:Profiles[$_].Rank } else { 100 } } }, `
                @{ Expression = { Get-ProfileVariantLabel -ProfileId $_ } })
            if ($profileIds.Count -eq 0) { continue }
            $firstId = $profileIds[0]
            $firstRank = if ($script:Profiles[$firstId].Rank) { [int]$script:Profiles[$firstId].Rank } else { 100 }
            $groupInfos += [pscustomobject]@{
                Key = $gameGroup
                Name = Get-GameGroupName -ProfileId $firstId
                Rank = $firstRank
                ProfileIds = $profileIds
            }
        }

        foreach ($groupInfo in ($groupInfos | Sort-Object Rank, Name)) {
            $profileIds = @($groupInfo.ProfileIds)
            $gameGroup = $groupInfo.Key

            if ($profileIds.Count -eq 1) {
                # Single profile — show directly with optional sync badge
                $item = New-ProfileMenuItem -ProfileId $profileIds[0] -ShowBadge $true
                Set-TrayMenuTileFace -Item $item -ProfileId $profileIds[0]
                $menu.Items.Add($item) | Out-Null
                $script:profileMenuItems += $item
            }
            else {
                # Multiple profiles — create a flyout submenu
                $submenuItem = New-Object System.Windows.Forms.ToolStripMenuItem
                $submenuItem.Text = $groupInfo.Name
                $submenuItem.Tag = $cat
                $submenuGameColor = if (Get-Command Get-GameAccentColor -ErrorAction SilentlyContinue) {
                    Get-GameAccentColor -GameGroup $gameGroup -FallbackColor $catColor
                }
                else {
                    $catColor
                }
                $submenuItem.Image = New-TrayGameGroupMedallionBitmap -GameGroup $gameGroup -Color $submenuGameColor -Category $cat
                $submenuItem.BackColor = $script:Colors.Background
                $submenuItem.ForeColor = $submenuGameColor
                $submenuItem.Font = $script:FontMenuRow
                $profileVariantChip = ""
                $submenuItem.ToolTipText = "Open profile choices for $($groupInfo.Name): $($profileIds.Count)"
                Set-TrayGameGroupRowVisualState -Item $submenuItem
                Set-TrayMenuTileFace -Item $submenuItem -ProfileId $profileIds[0]

                $flyoutHeader = New-GameFlyoutHeaderItem `
                    -GroupInfo $groupInfo `
                    -GameGroup $gameGroup `
                    -Category $cat `
                    -CategoryColor $catColor `
                    -VariantCount $profileIds.Count `
                    -ProfileIds $profileIds
                $submenuItem.DropDownItems.Add($flyoutHeader) | Out-Null
                $submenuItem.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

                foreach ($profId in $profileIds) {
                    $subItem = New-ProfileMenuItem -ProfileId $profId -InSubmenu $true -ShowBadge $true
                    $submenuItem.DropDownItems.Add($subItem) | Out-Null
                    $script:profileMenuItems += $subItem
                }

                $menu.Items.Add($submenuItem) | Out-Null
                $script:gameGroupSubmenus += $submenuItem
            }
        }
    }

    # ─── ACTIONS (flyout submenu) ───

    $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    $actionsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $actionsMenu.Text = "Actions"
    $actionsMenu.BackColor = $script:Colors.Background
    $actionsMenu.ForeColor = $script:Colors.AccentAmber
    $actionsMenu.Font = $script:FontMenuRow
    $actionsMenu.Image = New-ActionBitmap -Action "Actions" -Color $script:Colors.AccentAmber
    $actionsMenu.AccessibleName = "__flyout_command__"
    $actionsMenu.AccessibleDescription = "TOOLS"
    $actionsMenu.Padding = New-Object System.Windows.Forms.Padding(0, 0, 56, 0)

    # Restore Previous
    $script:restoreItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:restoreItem.Text = "Restore Previous Settings"
    $script:restoreItem.Enabled = $false
    $script:restoreItem.BackColor = $script:Colors.Background
    $script:restoreItem.ForeColor = $script:Colors.AccentAmber
    $script:restoreItem.Font = $script:FontMenuRow
    $script:restoreItem.Image = New-ActionBitmap -Action "Restore" -Color $script:Colors.AccentAmber
    $script:restoreItem.ToolTipText = "Restore the last backup before profile was applied"
    Set-TrayCommandItemVisualState -Item $script:restoreItem -ChipText "RESTORE"
    $script:restoreItem.Add_Click({ Restore-Settings })
    $actionsMenu.DropDownItems.Add($script:restoreItem) | Out-Null

    # Run Audit
    $auditItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $auditItem.Text = "Run System Audit"
    $auditItem.BackColor = $script:Colors.Background
    $auditItem.ForeColor = $script:Colors.AccentBlue
    $auditItem.Font = $script:FontMenuRow
    $auditItem.Image = New-ActionBitmap -Action "Audit" -Color $script:Colors.AccentBlue
    $auditItem.ToolTipText = "Scan the current audit scope for optimization issues"
    Set-TrayCommandItemVisualState -Item $auditItem -ChipText "AUDIT"
    $auditItem.Add_Click({ Run-Audit })
    $actionsMenu.DropDownItems.Add($auditItem) | Out-Null

    # Background Load (read-only window: programs using the CPU, grouped)
    $backgroundLoadItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $backgroundLoadItem.Text = "Background Load"
    $backgroundLoadItem.BackColor = $script:Colors.Background
    $backgroundLoadItem.ForeColor = $script:Colors.AccentBlue
    $backgroundLoadItem.Font = $script:FontMenuRow
    $backgroundLoadItem.Image = New-ActionBitmap -Action "Load" -Color $script:Colors.AccentBlue
    $backgroundLoadItem.ToolTipText = "Show which programs are using the CPU and what computa does about each; changes nothing"
    Set-TrayCommandItemVisualState -Item $backgroundLoadItem -ChipText "LOAD"
    $backgroundLoadItem.Add_Click({ Show-BackgroundLoadPanel })
    $actionsMenu.DropDownItems.Add($backgroundLoadItem) | Out-Null

    # Report a problem (the user's words plus scrubbed PC details, sent to us)
    $reportItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $reportItem.Text = "Report a Problem..."
    $reportItem.BackColor = $script:Colors.Background
    $reportItem.ForeColor = $script:Colors.AccentBlue
    $reportItem.Font = $script:FontMenuRow
    $reportItem.Image = New-ActionBitmap -Action "Report" -Color $script:Colors.AccentBlue
    $reportItem.ToolTipText = "Describe what went wrong and send it to the computa developers"
    Set-TrayCommandItemVisualState -Item $reportItem -ChipText "REPORT"
    $reportItem.Add_Click({ Show-ReportProblemPanel })
    $actionsMenu.DropDownItems.Add($reportItem) | Out-Null

    # Apply Pending Fixes - targeted verifier remediation, not a full profile apply.
    $script:applyPendingItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:applyPendingItem.Text = "Apply Pending Fixes"
    $script:applyPendingItem.Enabled = $false
    $script:applyPendingItem.Visible = $false
    $script:applyPendingItem.BackColor = $script:Colors.Background
    $script:applyPendingItem.ForeColor = $script:Colors.AccentAmber
    $script:applyPendingItem.Font = $script:FontMenuRow
    $script:applyPendingItem.Image = New-ActionBitmap -Action "PendingFix" -Color $script:Colors.TextDisabled
    $script:applyPendingItem.ToolTipText = "No verifier-reported pending fixes for the active profile"
    Set-TrayCommandItemVisualState -Item $script:applyPendingItem -ChipText "FIX"
    $script:applyPendingItem.Add_Click({ Apply-PendingProfileFixes })
    $actionsMenu.DropDownItems.Add($script:applyPendingItem) | Out-Null

    # Reset Display Pipeline - manual graphics-driver reset. Profile apply
    # does not run disruptive display recovery automatically; this menu item
    # is the explicit stale-color recovery action and requires confirmation.
    $resetDisplayItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $resetDisplayItem.Text = "Reset Display Pipeline..."
    $resetDisplayItem.BackColor = $script:Colors.Background
    $resetDisplayItem.ForeColor = $script:Colors.AccentAmber
    $resetDisplayItem.Font = $script:FontMenuRow
    $resetDisplayItem.Image = New-ActionBitmap -Action "Reset" -Color $script:Colors.AccentAmber
    $resetDisplayItem.ToolTipText = "Advanced recovery: sends Ctrl+Win+Shift+B x2 and may blank monitors for a few seconds."
    Set-TrayCommandItemVisualState -Item $resetDisplayItem -ChipText "RESET"
    $resetDisplayItem.Add_Click({
        if (Test-TrayMutationInProgress -RequestedAction "resetting the display pipeline") { return }

        $tf = $null
        $errFile = $null
        $proc = $null
        $script:MutatingOperationInProgress = $true
        try {
            Write-TrayLog "User invoked Reset Display Pipeline from tray menu"
            $confirm = [System.Windows.Forms.MessageBox]::Show(
                "This sends Ctrl+Win+Shift+B twice and can blank or disconnect monitors for a few seconds.`n`nUse only for explicit live display recovery, not routine profile verification.`n`nContinue?",
                "computa Display Pipeline Reset",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning,
                [System.Windows.Forms.MessageBoxDefaultButton]::Button2
            )
            if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
                Write-TrayLog "User cancelled Reset Display Pipeline from confirmation dialog"
                return
            }

            $tf = [System.IO.Path]::GetTempFileName()
            $errFile = "$tf.err"
            $proc = Start-Process -FilePath $script:PythonExe `
                -ArgumentList (Get-AbsoBackendArgs -CommandArgs @("reset-display", "--method", "driver-hotkey", "--json")) `
                -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
                -RedirectStandardOutput $tf -RedirectStandardError $errFile
            # PS 5.1: cache the handle now or .ExitCode reads $null after exit.
            if ($proc) { $null = $proc.Handle }

            $slowResetNoticeAt = (Get-Date).AddSeconds(30)
            $slowResetNoticeShown = $false
            while (-not $proc.HasExited) {
                try { [System.Windows.Forms.Application]::DoEvents() } catch {}
                if (-not $slowResetNoticeShown -and (Get-Date) -ge $slowResetNoticeAt) {
                    $slowResetNoticeShown = $true
                    Write-TrayLog "Reset Display is still running after 30s; waiting for the backend operation to finish safely" -Level "WARN"
                    try { Set-TrayOperationTooltipText -Text "computa - Resetting display (still running safely)..." } catch {}
                }
                Start-Sleep -Milliseconds 100
            }

            $proc.WaitForExit()
            $exitCode = $proc.ExitCode
            $out = Get-Content $tf -Raw -ErrorAction SilentlyContinue
            $errOutput = Get-Content $errFile -Raw -ErrorAction SilentlyContinue
            if ($errOutput) { Write-TrayLog "Reset Display CLI stderr: $errOutput" -Level "WARN" }
            if ($out) {
                $j = Invoke-JsonSafe -Text $out -Source 'ResetDisplay'
                $result = $null
                if ($null -ne $j -and $j.data -and $j.data.result) {
                    $result = $j.data.result
                }
                elseif ($null -ne $j -and $j.result) {
                    $result = $j.result
                }
                $exitCodeOk = ($null -ne $exitCode -and $exitCode -eq 0)
                if ($exitCodeOk -and $null -ne $j -and $j.success -and $j.data -and $j.data.success -and $null -ne $result) {
                    $count = $result.sent_count
                    if (-not $count) { $count = 0 }
                    Show-Notification -Title "computa" `
                        -Message "Display pipeline reset ($count combo(s) sent)" -Type "Success" `
                        -ActionName "Reset" -ActionColor $script:Colors.AccentAmber
                    Set-TrayLastAction -Message "Display reset: $count combo(s) sent"
                    Update-MenuState
                }
                elseif ($null -eq $j) {
                    Write-TrayLog "Reset Display: CLI produced unparseable JSON" -Level "ERROR"
                    Show-Notification -Title "computa" `
                        -Message "Display reset failed: runtime status unreadable. See tray log." -Type "Error" `
                        -ActionName "Reset" -ActionColor $script:Colors.AccentAmber
                    Set-TrayLastAction -Message "Display reset failed: runtime status unreadable"
                    Update-MenuState
                }
                else {
                    $err = if ($j.error) { $j.error } elseif ($j.data -and $j.data.result -and $j.data.result.error) { $j.data.result.error } elseif ($null -ne $exitCode -and $exitCode -ne 0) { "runtime exit code $exitCode" } else { "runtime error not reported" }
                    Write-TrayLog "Reset Display reported failure: $err" -Level "ERROR"
                    Show-Notification -Title "computa" `
                        -Message "Display reset failed: $err" -Type "Error" `
                        -ActionName "Reset" -ActionColor $script:Colors.AccentAmber
                    Set-TrayLastAction -Message "Display reset failed: $err"
                    Update-MenuState
                }
            }
            else {
                Write-TrayLog "Reset Display: CLI produced no output" -Level "ERROR"
                Show-Notification -Title "computa" `
                    -Message "Display reset failed: runtime returned no status" -Type "Error" `
                    -ActionName "Reset" -ActionColor $script:Colors.AccentAmber
                Set-TrayLastAction -Message "Display reset failed: runtime returned no status"
                Update-MenuState
            }
        }
        catch {
            Write-TrayLog "Reset Display threw: $($_.Exception.Message)" -Level "ERROR"
            Show-Notification -Title "computa" `
                -Message "Display reset failed: $($_.Exception.Message)" -Type "Error" `
                -ActionName "Reset" -ActionColor $script:Colors.AccentAmber
            Set-TrayLastAction -Message "Display reset failed: $($_.Exception.Message)"
            Update-MenuState
        }
        finally {
            $childCompleted = Complete-TrayMutatingChildProcess -Process $proc -OperationName "Reset Display"
            if ($childCompleted) {
                if ($proc) { try { $proc.Dispose() } catch {} }
                if ($tf) { Remove-Item $tf -Force -ErrorAction SilentlyContinue }
                if ($errFile) { Remove-Item $errFile -Force -ErrorAction SilentlyContinue }
                $script:MutatingOperationInProgress = $false
                Restore-TrayTooltipFromState
            }
        }
    })
    $actionsMenu.DropDownItems.Add($resetDisplayItem) | Out-Null

    # Backups submenu (nested inside Actions)
    $backupTime = Get-LastBackupTime
    $recentBackups = Get-RecentBackups -Count 5
    $backupHeaderGameGroups = [System.Collections.Generic.List[string]]::new()
    $backupHeaderGroupKeys = @{}
    foreach ($backup in @($recentBackups)) {
        $backupProfileId = if ($backup.ProfileId) { "$($backup.ProfileId)" } else { "" }
        if ([string]::IsNullOrWhiteSpace($backupProfileId)) { continue }
        # Manifest profile ids are still useful when the live catalog is stale.
        $backupGroup = Get-GameGroup -ProfileId $backupProfileId
        if ([string]::IsNullOrWhiteSpace($backupGroup)) { continue }
        $backupGroupKey = "$backupGroup".Trim().ToLowerInvariant()
        if ($backupHeaderGroupKeys.ContainsKey($backupGroupKey)) { continue }
        $backupHeaderGroupKeys[$backupGroupKey] = $true
        [void]$backupHeaderGameGroups.Add($backupGroup)
        if ($backupHeaderGameGroups.Count -ge 3) { break }
    }

    $backupsItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $backupsItem.Text = "Backups ($backupTime)"
    $backupsItem.BackColor = $script:Colors.Background
    $backupsItem.ForeColor = $script:Colors.AccentPurple
    $backupsItem.Font = $script:FontMenuRow
    if ($backupHeaderGameGroups.Count -gt 0 -and (Get-Command New-BackupGameMosaicBitmap -ErrorAction SilentlyContinue)) {
        $backupsItem.Image = New-BackupGameMosaicBitmap -GameGroups @($backupHeaderGameGroups) -Color $script:Colors.AccentPurple -Category "Other"
    }
    else {
        $backupsItem.Image = New-ActionBitmap -Action "Backups" -Color $script:Colors.AccentPurple
    }
    $backupsItem.ToolTipText = if ($backupTime -eq "Never") {
        "No backups found. Applying a profile creates a restorable backup."
    } else {
        "Recent backups available. Open this submenu to restore one."
    }
    Set-TrayCommandItemVisualState -Item $backupsItem -ChipText (Get-BackupMenuChipText -VisibleBackupCount @($recentBackups).Count)

    $openBackupsItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $openBackupsItem.Text = "Open Backups Folder"
    $openBackupsItem.BackColor = $script:Colors.Background
    $openBackupsItem.ForeColor = $script:Colors.Text
    $openBackupsItem.Font = $script:FontMenuRow
    $openBackupsItem.Image = New-ActionBitmap -Action "Folder" -Color $script:Colors.AccentPurple
    $openBackupsItem.ToolTipText = "Open the current backups folder"
    Set-TrayCommandItemVisualState -Item $openBackupsItem -ChipText "FOLDER"
    $openBackupsItem.Add_Click({ Open-BackupsFolder })
    $backupsItem.DropDownItems.Add($openBackupsItem) | Out-Null

    $backupsItem.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    if (@($recentBackups).Count -le 0) {
        $noBackupsItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $noBackupsItem.Text = "No backups found"
        $noBackupsItem.Enabled = $false
        $noBackupsItem.BackColor = $script:Colors.BackgroundDark
        $noBackupsItem.ForeColor = $script:Colors.TextDisabled
        $noBackupsItem.Font = $script:FontMenuRow
        $noBackupsItem.Image = New-ActionBitmap -Action "Backups" -Color $script:Colors.TextDisabled
        $noBackupsItem.ToolTipText = "No backup folders were found in installed or workspace backup locations."
        $backupsItem.DropDownItems.Add($noBackupsItem) | Out-Null
    }

    foreach ($backup in $recentBackups) {
        $bItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $bItem.Text = $backup.Label
        $bItem.Tag = $backup.Name
        $bItem.BackColor = $script:Colors.Background
        $bItem.ForeColor = $script:Colors.TextDim
        $bItem.Font = $script:FontMono
        $bItem.AccessibleName = "__backup_menu_item__"
        $bItem.AccessibleDescription = Get-BackupSourceChipText -Source $backup.Source
        $bItem.Padding = New-Object System.Windows.Forms.Padding(0, 0, 70, 0)
        $backupProfileId = if ($backup.ProfileId) { "$($backup.ProfileId)" } else { "" }
        $backupProfile = $null
        if (-not [string]::IsNullOrWhiteSpace($backupProfileId)) {
            if ($script:Profiles -and $script:Profiles.Contains($backupProfileId)) {
                $backupProfile = $script:Profiles[$backupProfileId]
            }
            $backupFavoriteBadge = if (Get-Command Test-Favorite -ErrorAction SilentlyContinue) {
                Test-Favorite -ProfileId $backupProfileId -Config $script:TrayConfig
            }
            else {
                $false
            }
            $bItem.Image = New-TrayProfileMenuImage `
                -ProfileId $backupProfileId `
                -ShowSyncBadge $true `
                -FavoriteBadge $backupFavoriteBadge
            $bItem.ForeColor = Get-TrayProfileAccentColor -ProfileId $backupProfileId -Profile $backupProfile -Fallback $script:Colors.TextDim
        }
        else {
            $bItem.Image = New-ActionBitmap -Action "Restore" -Color $script:Colors.AccentPurple
        }
        $bItem.ToolTipText = "Restore backup: $($backup.Label)`nSource: $($backup.SourceLabel)"
        $capturedName = $backup.Name
        $capturedLabel = $backup.Label
        $capturedProfileId = $backupProfileId
        $bItem.Add_Click({
            if (Test-TrayMutationInProgress -RequestedAction "restoring a backup") { return }

            $tf = $null
            $errFile = $null
            $proc = $null
            $script:MutatingOperationInProgress = $true
            try {
                Set-TrayOperationTooltipText -Text "computa - Restoring..."
                $restoreProfile = $null
                if (
                    -not [string]::IsNullOrWhiteSpace($capturedProfileId) -and
                    $script:Profiles -and
                    $script:Profiles.Contains($capturedProfileId)
                ) {
                    $restoreProfile = $script:Profiles[$capturedProfileId]
                }
                $restoreVisual = Get-TrayProfileToastVisualArgs -ProfileId $capturedProfileId -Profile $restoreProfile
                $restoreTitle = if (-not [string]::IsNullOrWhiteSpace($capturedProfileId)) { Get-TrayProfileDisplayName -ProfileId $capturedProfileId } else { "computa" }
                $restoreMetaText = if (-not [string]::IsNullOrWhiteSpace($capturedProfileId)) { $capturedProfileId } else { $capturedName }
                try {
                    $tf = [System.IO.Path]::GetTempFileName()
                    $errFile = "$tf.err"
                    $proc = Start-Process -FilePath $script:PythonExe -ArgumentList (Get-AbsoBackendArgs -CommandArgs @("restore", $capturedName, "--json")) `
                        -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
                        -RedirectStandardOutput $tf -RedirectStandardError $errFile
                    # PS 5.1: cache the handle now or .ExitCode reads $null after exit.
                    if ($proc) { $null = $proc.Handle }
                    $slowBackupRestoreNoticeAt = (Get-Date).AddSeconds(120)
                    $slowBackupRestoreNoticeShown = $false
                    while (-not $proc.HasExited) {
                        try { [System.Windows.Forms.Application]::DoEvents() } catch {}
                        if (-not $slowBackupRestoreNoticeShown -and (Get-Date) -ge $slowBackupRestoreNoticeAt) {
                            $slowBackupRestoreNoticeShown = $true
                            Write-TrayLog "Restore '$capturedName' is still running after 120s; waiting for the backend transaction to finish safely" -Level "WARN"
                            try {
                                Set-TrayOperationTooltipText -Text "computa - Restoring backup (still running safely)..."
                            }
                            catch {
                                try { Write-TrayLog "Restore '$capturedName' slow-operation UI update failed: $($_.Exception.Message)" -Level "WARN" } catch {}
                            }
                        }
                        Start-Sleep -Milliseconds 100
                    }
                    $proc.WaitForExit()
                    $exitCode = $proc.ExitCode
                    $out = Get-Content $tf -Raw -ErrorAction SilentlyContinue
                    $errOutput = Get-Content $errFile -Raw -ErrorAction SilentlyContinue
                    if ($errOutput) { Write-TrayLog "Restore '$capturedName' stderr: $errOutput" -Level "WARN" }
                    if ($out) {
                        $j = Invoke-JsonSafe -Text $out -Source 'RestoreBackup'
                        $exitCodeOk = ($null -ne $exitCode -and $exitCode -eq 0)
                        if ($null -eq $exitCode) {
                            Write-TrayLog "Restore '$capturedName' exit code was unavailable; treating the transaction result as failed" -Level "ERROR"
                        }
                        if ($exitCodeOk -and $null -ne $j -and $j.success -and $j.data -and $j.data.success) {
                            Show-Notification @restoreVisual -Title $restoreTitle -Message "Restored from: $capturedLabel" -Type "Success" -MetaText $restoreMetaText
                            $script:activeProfile = $null
                            Reset-ActiveProfileVerificationState
                            Set-TrayLastAction -Message "Restored backup: $capturedLabel"
                            $script:TrayConfig = Set-LastProfileState -Config $script:TrayConfig -Status "restored" -Source "tray_restore_backup"
                            Set-IconState -State "Idle"
                            Update-MenuState
                        }
                        elseif ($null -eq $j) {
                            Write-TrayLog "Restore '$capturedName': CLI produced unparseable JSON" -Level "ERROR"
                            Show-Notification @restoreVisual -Title $restoreTitle -Message "Restore failed: runtime status unreadable. See tray log." -Type "Error" -MetaText $restoreMetaText
                            Set-TrayLastAction -Message "Restore failed: runtime status unreadable"
                            Update-MenuState
                        }
                        else {
                            $restoreErr = if ($j.error) { $j.error } elseif ($j.data -and $j.data.error) { $j.data.error } elseif ($j.data -and $j.data.message) { $j.data.message } elseif ($null -ne $exitCode -and $exitCode -ne 0) { "runtime exit code $exitCode" } else { "runtime error not reported" }
                            Write-TrayLog "Restore '$capturedName' reported failure: $restoreErr" -Level "ERROR"
                            Show-Notification @restoreVisual -Title $restoreTitle -Message "Restore failed: $restoreErr" -Type "Error" -MetaText $restoreMetaText
                            Set-TrayLastAction -Message "Restore failed: $restoreErr"
                            Update-MenuState
                        }
                    } else {
                        Write-TrayLog "Restore '$capturedName': CLI produced no output" -Level "ERROR"
                        Show-Notification @restoreVisual -Title $restoreTitle -Message "Restore failed: runtime returned no status" -Type "Error" -MetaText $restoreMetaText
                        Set-TrayLastAction -Message "Restore failed: runtime returned no status"
                        Update-MenuState
                    }
                } catch {
                    Write-TrayLog "Restore '$capturedName' threw: $($_.Exception.Message)" -Level "ERROR"
                    Show-Notification @restoreVisual -Title $restoreTitle -Message "Restore failed: $($_.Exception.Message)" -Type "Error" -MetaText $restoreMetaText
                    Set-TrayLastAction -Message "Restore failed: $($_.Exception.Message)"
                    Update-MenuState
                }
            } finally {
                $childCompleted = Complete-TrayMutatingChildProcess -Process $proc -OperationName "Restore backup '$capturedName'"
                if ($childCompleted) {
                    if ($proc) { try { $proc.Dispose() } catch {} }
                    if ($tf) { Remove-Item $tf -Force -ErrorAction SilentlyContinue }
                    if ($errFile) { Remove-Item $errFile -Force -ErrorAction SilentlyContinue }
                    $script:MutatingOperationInProgress = $false
                    Restore-TrayTooltipFromState
                }
            }
        }.GetNewClosure())
        $backupsItem.DropDownItems.Add($bItem) | Out-Null
    }

    $actionsMenu.DropDownItems.Add($backupsItem) | Out-Null

    $actionsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    # Toggle Quick Panel
    $quickPanelItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $quickPanelIsVisible = [bool](
        $script:QuickPanelVisible -and
        $script:QuickPanelForm -and
        -not $script:QuickPanelForm.IsDisposed
    )
    $quickPanelItem.Text = if ($quickPanelIsVisible) { "Close Quick Panel" } else { "Open Quick Panel" }
    $quickPanelItem.BackColor = $script:Colors.Background
    $quickPanelItem.ForeColor = $script:Colors.AccentGreen
    $quickPanelItem.Font = $script:FontMenuRow
    $quickPanelItem.Image = New-ActionBitmap -Action "QuickPanel" -Color $script:Colors.AccentGreen
    $quickPanelItem.ToolTipText = if ($quickPanelIsVisible) {
        "Close the visible floating quick-access panel"
    }
    else {
        "Open the floating quick-access panel; empty/profile-missing states are shown in the panel"
    }
    $quickPanelItem.Checked = $quickPanelIsVisible
    Set-TrayCommandItemVisualState -Item $quickPanelItem -ChipText "PANEL"
    $quickPanelItem.Add_Click({
        if ($script:QuickPanelVisible) {
            Close-QuickPanel
            $script:TrayConfig.showQuickPanel = $false
            Set-TrayLastAction -Message "Quick Panel closed"
            Update-MenuState
        }
        else {
            $quickPanelEmpty = Get-QuickPanelEmptyStatus
            $quickPanelPendingApplyText = Get-ActiveProfilePendingApplyText
            $quickPanelWindowsRestartText = Get-ActiveProfileRebootPendingText
            $quickPanelVerificationText = Get-ActiveProfileVerificationInProgressText
            Show-QuickPanel -Favorites $script:TrayConfig.favorites -Profiles $script:Profiles -ActiveProfile $script:activeProfile -ActivePendingApplyText $quickPanelPendingApplyText -ActiveWindowsRestartText $quickPanelWindowsRestartText -ActiveVerificationText $quickPanelVerificationText -ActiveManualStepText (Get-ActiveProfileManualStepText) -EmptyMessage $quickPanelEmpty.Message -EmptyProfileId $quickPanelEmpty.ProfileId -OnApply { param($id) Apply-Profile $id }
            $script:TrayConfig.showQuickPanel = [bool]$script:QuickPanelVisible
            if (-not $script:QuickPanelVisible) {
                if (-not [string]::IsNullOrWhiteSpace($quickPanelEmpty.ProfileId)) {
                    $quickPanelEmptyVisual = Get-TrayProfileToastVisualArgs -ProfileId $quickPanelEmpty.ProfileId -Profile $null
                    $quickPanelEmptyTitle = Get-TrayProfileDisplayName -ProfileId $quickPanelEmpty.ProfileId
                    Show-Notification @quickPanelEmptyVisual -Title $quickPanelEmptyTitle -Message $quickPanelEmpty.Message -Type "Info" -MetaText $quickPanelEmpty.ProfileId
                }
                else {
                    Show-Notification -Title "computa Quick Panel" -Message $quickPanelEmpty.Message -Type "Info" -ActionName "QuickPanel" -ActionColor $script:Colors.AccentBlue
                }
                Set-TrayLastAction -Message $quickPanelEmpty.LastAction
            }
            elseif ($script:QuickPanelEmptyState) {
                Set-TrayLastAction -Message $quickPanelEmpty.LastAction
            }
            else {
                Set-TrayLastAction -Message "Quick Panel opened"
            }
            Update-MenuState
        }
        $quickPanelItem.Checked = [bool]$script:QuickPanelVisible
        $quickPanelItem.Text = if ($script:QuickPanelVisible) { "Close Quick Panel" } else { "Open Quick Panel" }
        Save-TrayConfig $script:TrayConfig
    })
    $actionsMenu.DropDownItems.Add($quickPanelItem) | Out-Null

    $actionsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    # Refresh Profiles
    $refreshProfilesItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $refreshProfilesItem.Text = "Refresh Profiles"
    $refreshProfilesItem.BackColor = $script:Colors.Background
    $refreshProfilesItem.ForeColor = $script:Colors.AccentBlue
    $refreshProfilesItem.Font = $script:FontMenuRow
    $refreshProfilesItem.Image = New-ActionBitmap -Action "Refresh" -Color $script:Colors.AccentBlue
    $refreshProfilesItem.ToolTipText = "Reload the profile list and user profiles; no profile is applied."
    Set-TrayCommandItemVisualState -Item $refreshProfilesItem -ChipText "REFRESH"
    $refreshProfilesItem.Add_Click({
        Request-TrayCatalogRefresh
    })
    $actionsMenu.DropDownItems.Add($refreshProfilesItem) | Out-Null

    # Open Profiles Folder
    $openProfilesItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $openProfilesItem.Text = "Open Profiles Folder"
    $openProfilesItem.BackColor = $script:Colors.Background
    $openProfilesItem.ForeColor = $script:Colors.TextDim
    $openProfilesItem.Font = $script:FontMenuRow
    $openProfilesItem.Image = New-ActionBitmap -Action "Folder" -Color $script:Colors.TextDim
    $openProfilesItem.ToolTipText = "Open user profiles folder in Explorer"
    Set-TrayCommandItemVisualState -Item $openProfilesItem -ChipText "FOLDER"
    $openProfilesItem.Add_Click({ Open-ProfilesFolder })
    $actionsMenu.DropDownItems.Add($openProfilesItem) | Out-Null

    $actionsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    # Clear Standby List - memory-cache cleanup without touching profiles.
    $clearMemoryItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $clearMemoryItem.Text = "Clear Standby List"
    $clearMemoryItem.BackColor = $script:Colors.Background
    $clearMemoryItem.ForeColor = $script:Colors.AccentBlue
    $clearMemoryItem.Font = $script:FontMenuRow
    $clearMemoryItem.Image = New-ActionBitmap -Action "Memory" -Color $script:Colors.AccentBlue
    $clearMemoryItem.ToolTipText = "Requests a standby-memory purge; does not close apps or change profiles"
    Set-TrayCommandItemVisualState -Item $clearMemoryItem -ChipText "MEMORY"
    $clearMemoryItem.Add_Click({
        try {
            if ($script:StandbyClearTimer) {
                Write-TrayLog "Standby clear already in progress" -Level "INFO"
                return
            }
            Write-TrayLog "Clearing standby list..."
            Set-TrayLastAction -Message "Clearing standby list"
            Update-MenuState
            $tempFile = [System.IO.Path]::GetTempFileName()
            $proc = Start-Process -FilePath $script:PythonExe `
                -ArgumentList (Get-AbsoBackendArgs -CommandArgs @("memory-clear", "--json")) `
                -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
                -RedirectStandardOutput $tempFile
            # PS 5.1: cache the handle now or .ExitCode reads $null after exit.
            if ($proc) { $null = $proc.Handle }

            # Poll asynchronously via WinForms Timer so the tray UI stays responsive.
            $timer = New-Object System.Windows.Forms.Timer
            $timer.Interval = 150
            $timer.Tag = @{
                Proc     = $proc
                TempFile = $tempFile
                Deadline = (Get-Date).AddSeconds(15)
            }
            $timer.Add_Tick({
                $state = $this.Tag
                $p = $state.Proc
                $tf = $state.TempFile
                try {
                    if ($p -and -not $p.HasExited) {
                        if ((Get-Date) -lt $state.Deadline) { return }
                        $this.Stop()
                        $this.Dispose()
                        $script:StandbyClearTimer = $null
                        try { $p.Kill() } catch {}
                        try { $p.Dispose() } catch {}
                        Remove-Item -LiteralPath $tf -Force -ErrorAction SilentlyContinue
                        Show-Notification -Title "computa" -Message "Standby clear timed out after 15s" -Type "Error" -ActionName "Memory" -ActionColor $script:Colors.AccentBlue
                        Set-TrayLastAction -Message "Standby clear timed out after 15s"
                        Update-MenuState
                        return
                    }
                    $this.Stop()
                    $this.Dispose()
                    $script:StandbyClearTimer = $null
                    $exitCode = if ($p) { $p.ExitCode } else { -1 }
                    if ($p) { try { $p.Dispose() } catch {} }
                    $raw = Get-Content -LiteralPath $tf -Raw -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $tf -Force -ErrorAction SilentlyContinue
                    if (-not $raw) {
                        Show-Notification -Title "computa" -Message "Standby clear failed: runtime returned no status" -Type "Error" -ActionName "Memory" -ActionColor $script:Colors.AccentBlue
                        Set-TrayLastAction -Message "Standby clear failed: runtime returned no status"
                        Update-MenuState
                        return
                    }
                    $json = $raw | ConvertFrom-Json
                    if ($exitCode -eq 0 -and $json.success -and $json.data -and $json.data.success) {
                        Show-Notification -Title "computa" -Message "Standby purge completed" -Type "Success" -ActionName "Memory" -ActionColor $script:Colors.AccentBlue
                        Write-TrayLog "Standby purge completed; available-memory delta is not a measurement of reclaimed standby pages"
                        Set-TrayLastAction -Message "Standby purge completed"
                        Update-MenuState
                    } else {
                        $clearError = if ($json.error) { "$($json.error)" } elseif ($json.data -and $json.data.error) { "$($json.data.error)" } else { "runtime error not reported" }
                        Show-Notification -Title "computa" -Message "Standby clear failed: $clearError" -Type "Error" -ActionName "Memory" -ActionColor $script:Colors.AccentBlue
                        Set-TrayLastAction -Message "Standby clear failed: $clearError"
                        Update-MenuState
                    }
                } catch {
                    try { $this.Stop(); $this.Dispose() } catch {}
                    $script:StandbyClearTimer = $null
                    Write-TrayLog "Clear standby failed: $($_.Exception.Message)" -Level "ERROR"
                    Show-Notification -Title "computa" -Message "Standby clear failed: $($_.Exception.Message)" -Type "Error" -ActionName "Memory" -ActionColor $script:Colors.AccentBlue
                    Set-TrayLastAction -Message "Standby clear failed: $($_.Exception.Message)"
                    Update-MenuState
                }
            })
            $script:StandbyClearTimer = $timer
            $timer.Start()
        } catch {
            Write-TrayLog "Clear standby failed: $($_.Exception.Message)" -Level "ERROR"
            Show-Notification -Title "computa" -Message "Standby clear failed: $($_.Exception.Message)" -Type "Error" -ActionName "Memory" -ActionColor $script:Colors.AccentBlue
            Set-TrayLastAction -Message "Standby clear failed: $($_.Exception.Message)"
            Update-MenuState
        }
    })
    $actionsMenu.DropDownItems.Add($clearMemoryItem) | Out-Null

    $menu.Items.Add($actionsMenu) | Out-Null

    # ─── SETTINGS (flyout submenu) ───

    $settingsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $settingsMenu.Text = "Settings"
    $settingsMenu.BackColor = $script:Colors.Background
    $settingsMenu.ForeColor = $script:Colors.Text
    $settingsMenu.Font = $script:FontMenuRow
    $settingsMenu.Image = New-ActionBitmap -Action "Settings" -Color $script:Colors.Text
    $settingsMenu.AccessibleName = "__flyout_command__"
    $settingsMenu.AccessibleDescription = "PREFS"
    $settingsMenu.Padding = New-Object System.Windows.Forms.Padding(0, 0, 56, 0)

    # Auto-Start toggle
    $startupStatus = Get-StartupStatus
    $script:startupItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:startupItem.BackColor = $script:Colors.Background
    $script:startupItem.ForeColor = $script:Colors.Text
    $script:startupItem.Font = $script:FontMenuRow
    Set-StartupMenuState -StartupStatus $startupStatus
    $script:startupItem.Add_Click({ Toggle-Startup })
    $settingsMenu.DropDownItems.Add($script:startupItem) | Out-Null

    # Notifications toggle
    $script:notifyToggle = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:notifyToggle.Text = "Toast Popups"
    $script:notifyToggle.Checked = $script:EnableBalloonNotifications
    $script:notifyToggle.BackColor = $script:Colors.Background
    $script:notifyToggle.ForeColor = $script:Colors.Text
    $script:notifyToggle.Font = $script:FontMenuRow
    $script:notifyToggle.Image = New-ActionBitmap -Action "Toast" -Color $script:Colors.Text
    $script:notifyToggle.ToolTipText = "Toggle themed toast popups; tray hover/status text still updates"
    Set-TrayCommandItemVisualState -Item $script:notifyToggle -ChipText "TOAST"
    $script:notifyToggle.Add_Click({
        $script:EnableBalloonNotifications = -not $script:EnableBalloonNotifications
        $script:TrayConfig.notificationsEnabled = $script:EnableBalloonNotifications
        $script:notifyToggle.Checked = $script:EnableBalloonNotifications
        $state = if ($script:EnableBalloonNotifications) { "enabled" } else { "disabled" }
        Save-TrayConfig $script:TrayConfig
        Write-TrayLog "Toast popups $state"
        Set-TrayLastAction -Message "Toast popups $state"
        Update-MenuState
    })
    $settingsMenu.DropDownItems.Add($script:notifyToggle) | Out-Null

    # Sound toggle
    $soundToggle = New-Object System.Windows.Forms.ToolStripMenuItem
    $soundToggle.Text = "Tray Audio Cues"
    $soundToggle.Checked = $script:TrayConfig.soundEnabled
    $soundToggle.BackColor = $script:Colors.Background
    $soundToggle.ForeColor = $script:Colors.Text
    $soundToggle.Font = $script:FontMenuRow
    $soundToggle.Image = New-ActionBitmap -Action "Sound" -Color $script:Colors.Text
    $soundToggle.ToolTipText = "Toggle tray audio cues; toasts and status text still update"
    Set-TrayCommandItemVisualState -Item $soundToggle -ChipText "AUDIO"
    $soundToggle.Add_Click({
        $script:TrayConfig.soundEnabled = -not $script:TrayConfig.soundEnabled
        $soundToggle.Checked = $script:TrayConfig.soundEnabled
        Save-TrayConfig $script:TrayConfig
        Write-TrayLog "Tray audio cues: $($script:TrayConfig.soundEnabled)"
        $state = if ($script:TrayConfig.soundEnabled) { "enabled" } else { "disabled" }
        Set-TrayLastAction -Message "Tray audio cues $state"
        Update-MenuState
    })
    $settingsMenu.DropDownItems.Add($soundToggle) | Out-Null

    $settingsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    # Open Settings Panel
    $settingsPanelItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $settingsPanelItem.Text = "Open Settings..."
    $settingsPanelItem.BackColor = $script:Colors.Background
    $settingsPanelItem.ForeColor = $script:Colors.Text
    $settingsPanelItem.Font = $script:FontMenuRow
    $settingsPanelItem.Image = New-ActionBitmap -Action "Settings" -Color $script:Colors.Text
    Set-TrayCommandItemVisualState -Item $settingsPanelItem -ChipText "CONFIG"
    $settingsPanelItem.Add_Click({
        Show-SettingsPanel -Config $script:TrayConfig -OnSave {
            param($cfg)
            $script:TrayConfig = $cfg
            $script:EnableBalloonNotifications = [bool]$script:TrayConfig.notificationsEnabled
            Write-TrayLog "Settings saved"
            Set-TrayLastAction -Message "Tray settings saved"
            Update-MenuState
        }
    })
    $settingsMenu.DropDownItems.Add($settingsPanelItem) | Out-Null

    # View Log
    $logItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $logItem.Text = "View Tray Log File"
    $logItem.BackColor = $script:Colors.Background
    $logItem.ForeColor = $script:Colors.TextDim
    $logItem.Font = $script:FontMenuRow
    $logItem.Image = New-ActionBitmap -Action "Log" -Color $script:Colors.TextDim
    $logItem.ToolTipText = "Opens current tray log: $script:LogFile"
    Set-TrayCommandItemVisualState -Item $logItem -ChipText "LOG"
    $logItem.Add_Click({ Open-LogFile })
    $settingsMenu.DropDownItems.Add($logItem) | Out-Null

    # Open Tray Settings Folder
    $configFolderItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $configFolderItem.Text = "Open Tray Settings Folder"
    $configFolderItem.BackColor = $script:Colors.Background
    $configFolderItem.ForeColor = $script:Colors.TextDim
    $configFolderItem.Font = $script:FontMenuRow
    $configFolderItem.Image = New-ActionBitmap -Action "Folder" -Color $script:Colors.TextDim
    $configFolderItem.ToolTipText = "Opens tray-config.json storage: $(Get-TrayConfigDir)"
    Set-TrayCommandItemVisualState -Item $configFolderItem -ChipText "FOLDER"
    $configFolderItem.Add_Click({ Open-ConfigFolder })
    $settingsMenu.DropDownItems.Add($configFolderItem) | Out-Null

    # Open Installed Runtime Folder
    $runtimeFolderItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $runtimeFolderItem.Text = "Open Installed Runtime Folder"
    $runtimeFolderItem.BackColor = $script:Colors.Background
    $runtimeFolderItem.ForeColor = $script:Colors.TextDim
    $runtimeFolderItem.Font = $script:FontMenuRow
    $runtimeFolderItem.Image = New-ActionBitmap -Action "Folder" -Color $script:Colors.TextDim
    $runtimeFolderItem.ToolTipText = "Opens abso.yaml, installed binaries, backups, and deployed tray assets"
    Set-TrayCommandItemVisualState -Item $runtimeFolderItem -ChipText "RUNTIME"
    $runtimeFolderItem.Add_Click({ Open-RuntimeFolder })
    $settingsMenu.DropDownItems.Add($runtimeFolderItem) | Out-Null

    $menu.Items.Add($settingsMenu) | Out-Null

    # ─── EXIT SECTION ───
    # Restart, About and Exit follow Actions and Settings with nothing in
    # between, so the five commands share one band of squares.

    # Restart
    $restartItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $restartItem.AccessibleName = "__menu_command__"
    $restartItem.Text = "Restart Tray"
    $restartItem.BackColor = $script:Colors.Background
    $restartItem.ForeColor = $script:Colors.TextDim
    $restartItem.Font = $script:FontMenuRow
    $restartItem.Image = New-ActionBitmap -Action "Refresh" -Color $script:Colors.TextDim
    $restartItem.Add_Click({
        if (Test-TrayMutationInProgress -RequestedAction "restarting the tray") { return }

        $restartToken = [guid]::NewGuid().ToString("N")
        try {
            Set-RestartSuccessSoundMarker -RestartToken $restartToken
            # Stop background helpers and CpuBalancer BEFORE releasing the mutex
            # so the restarted instance never races with lingering daemons.
            try { Stop-CpuBalancerForGame } catch {}
            try { Stop-AllBackgroundLoadHelpers } catch {}
            try { Stop-TrayLoadCueWatch } catch {}
            try { Stop-TrayGameLogoRefresh } catch {}
            if ($script:HotkeyWindow) { Unregister-GlobalHotkeys -WindowHandle $script:HotkeyWindow.Handle }
            Close-QuickPanel
            Close-ProgressOverlay
            $script:notifyIcon.Visible = $false
            if ($script:mutex) {
                try { $script:mutex.ReleaseMutex() } catch {}
                $script:mutex.Close()
                $script:mutex = $null
            }
            # Brief delay to ensure mutex is fully released before new instance acquires it
            Start-Sleep -Milliseconds 300
            $restartArgs = @(
                "-NoProfile",
                "-ExecutionPolicy", "Bypass",
                "-WindowStyle", "Hidden",
                "-File", "`"$PSCommandPath`"",
                "-Hidden",
                "-RestartToken", "`"$restartToken`""
            )
            Start-Process powershell.exe -ArgumentList ($restartArgs -join " ") -WindowStyle Hidden -ErrorAction Stop | Out-Null
            [System.Windows.Forms.Application]::Exit()
        }
        catch {
            Clear-RestartSuccessSoundMarker
            if ($script:notifyIcon) { $script:notifyIcon.Visible = $true }
            Set-TrayLastAction -Message "Tray restart failed: $($_.Exception.Message)"
            Restore-TrayTooltipFromState -Force
            Update-MenuState
            Show-Notification -Title "computa" -Message "Tray restart failed: $($_.Exception.Message)" -Type "Error" -ActionName "Refresh" -ActionColor $script:Colors.AccentAmber
        }
    })
    $menu.Items.Add($restartItem) | Out-Null

    # About
    $aboutItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $aboutItem.AccessibleName = "__menu_command__"
    $aboutItem.Text = "About computa"
    $aboutItem.BackColor = $script:Colors.Background
    $aboutItem.ForeColor = $script:Colors.TextDim
    $aboutItem.Font = $script:FontMenuRow
    $aboutItem.Image = New-ActionBitmap -Action "Info" -Color $script:Colors.TextDim
    $aboutItem.Add_Click({ Show-AboutPanel })
    $menu.Items.Add($aboutItem) | Out-Null

    # Exit
    $exitItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $exitItem.AccessibleName = "__menu_command__"
    $exitItem.Text = "Exit"
    $exitItem.BackColor = $script:Colors.Background
    $exitItem.ForeColor = $script:Colors.TextDim
    $exitItem.Font = $script:FontMenuRow
    $exitItem.Image = New-ActionBitmap -Action "Exit" -Color $script:Colors.TextDim
    $exitItem.Add_Click({
        if (Test-TrayMutationInProgress -RequestedAction "exiting the tray") { return }

        if ($script:HotkeyWindow) { Unregister-GlobalHotkeys -WindowHandle $script:HotkeyWindow.Handle }
        Close-QuickPanel
        Close-ProgressOverlay
        $script:notifyIcon.Visible = $false
        [System.Windows.Forms.Application]::Exit()
    })
    $menu.Items.Add($exitItem) | Out-Null

    # ─── STATUS BAR ───

    $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

    $script:statusBarItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:statusBarItem.Text = "  Ready"
    $script:statusBarItem.AccessibleName = "__status_bar__"
    $script:statusBarItem.AccessibleDescription = "READY"
    $script:statusBarItem.Enabled = $false
    $script:statusBarItem.BackColor = $script:Colors.BackgroundDark
    $script:statusBarItem.ForeColor = [System.Drawing.Color]::FromArgb(255, 95, 127, 127)
    $script:statusBarItem.Font = $script:FontMono
    $script:statusBarItem.Image = New-ActionBitmap -Action "Info" -Color $script:statusBarItem.ForeColor
    $menu.Items.Add($script:statusBarItem) | Out-Null

    $script:notifyIcon.ContextMenuStrip = $menu
    Update-MenuState
    Set-IconState -State $(if ($script:activeProfile) { "Active" } else { "Idle" })
    # Pulse is started by the menu's Add_Opened / stopped by Add_Closed, so it
    # runs only while the menu is visible — not for the whole tray lifetime.

    # ─── LEFT-CLICK SHOWS MENU ───

    $script:notifyIcon.Add_Click({
        param($s, $ev)
        if ($ev.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            $mi = $script:notifyIcon.GetType().GetMethod(
                "ShowContextMenu",
                [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic
            )
            $mi.Invoke($script:notifyIcon, $null)
        }
    })

    # ─── DOUBLE-CLICK: APPLY LAST FAVORITE ───

    $script:notifyIcon.Add_DoubleClick({
        param($s, $ev)
        if ($script:TrayConfig.favorites.Count -le 0) {
            Show-Notification -Title "computa" -Message "No favorite profile configured for double-click." -Type "Info" -ActionName "Favorite" -ActionColor $script:Colors.AccentAmber
            Set-TrayLastAction -Message "Double-click ignored: no favorite"
            Update-MenuState
            return
        }

        $lastFav = "$($script:TrayConfig.favorites[0])"
        if ($script:Profiles.Contains($lastFav)) {
            Apply-Profile $lastFav
        }
        else {
            $favName = Get-TrayProfileDisplayName -ProfileId $lastFav
            $favMissingVisual = Get-TrayProfileToastVisualArgs -ProfileId $lastFav -Profile $null
            Show-Notification @favMissingVisual -Title $favName -Message "Favorite profile is not in the current profile list." -Type "Warning" -MetaText $lastFav
            Set-TrayLastAction -Message "Favorite missing: $favName"
            Update-MenuState
        }
    })

    # ─── DEFAULT PROFILE (notify only, do not auto-apply) ───

    if (-not $script:activeProfile -and $script:TrayConfig.defaultProfile) {
        $defaultProfileId = "$($script:TrayConfig.defaultProfile)"
        if ($script:Profiles.Contains($defaultProfileId)) {
            $defProfile = $script:Profiles[$defaultProfileId]
            Write-TrayLog "Default profile available: $defaultProfileId (not auto-applying)"
            $defaultReminderVisual = Get-TrayProfileToastVisualArgs -ProfileId $defaultProfileId -Profile $defProfile
            $defaultReminderTitle = Get-TrayProfileObjectDisplayName -Profile $defProfile -Fallback $defaultProfileId
            Show-Notification @defaultReminderVisual -Title $defaultReminderTitle -Message "Default profile ready. Open tray menu to apply." -Type "Info" -MetaText $defaultProfileId
            Set-TrayLastAction -Message "Startup reminder: $defaultReminderTitle"
            Update-MenuState
        }
        else {
            $defaultProfileName = Get-TrayProfileDisplayName -ProfileId $defaultProfileId
            Write-TrayLog "Default startup reminder profile '$defaultProfileId' is not in the current profile list" -Level "WARN"
            $defaultMissingVisual = Get-TrayProfileToastVisualArgs -ProfileId $defaultProfileId -Profile $null
            Show-Notification @defaultMissingVisual -Title $defaultProfileName -Message "Startup reminder profile is not in the current profile list." -Type "Warning" -MetaText $defaultProfileId
            Set-TrayLastAction -Message "Startup reminder missing: $defaultProfileName"
            Update-MenuState
        }
    }

    # ─── SHOW QUICK PANEL IF ENABLED ───

    if ($script:TrayConfig.showQuickPanel) {
        $startupQuickPanelEmpty = Get-QuickPanelEmptyStatus
        $startupQuickPanelPendingApplyText = Get-ActiveProfilePendingApplyText
        $startupQuickPanelWindowsRestartText = Get-ActiveProfileRebootPendingText
        $startupQuickPanelVerificationText = Get-ActiveProfileVerificationInProgressText
        Show-QuickPanel -Favorites $script:TrayConfig.favorites -Profiles $script:Profiles -ActiveProfile $script:activeProfile -ActivePendingApplyText $startupQuickPanelPendingApplyText -ActiveWindowsRestartText $startupQuickPanelWindowsRestartText -ActiveVerificationText $startupQuickPanelVerificationText -ActiveManualStepText (Get-ActiveProfileManualStepText) -EmptyMessage $startupQuickPanelEmpty.Message -EmptyProfileId $startupQuickPanelEmpty.ProfileId -AutoHideMs 5000 -OnApply { param($id) Apply-Profile $id }
        $script:TrayConfig.showQuickPanel = [bool]$script:QuickPanelVisible
    }

    # Only play restart sound once the new tray instance has fully initialized.
    Invoke-RestartSuccessSoundIfPending

    # ─── PROCESS GUARD (demote Discord etc. from RealTime) ───
    Start-ProcessGuardTimer

    # ─── LAUNCH SANITIZER (kill overlays/capture/sync while game is alive) ───
    Start-LaunchSanitizerTimer

    Start-TrayGameLogoRefresh

    # Do not run full profile verification automatically on tray startup.
    # Even though ``state --json --verify`` is read-only, it still exercises
    # display/NVIDIA/readback paths and has correlated with black compositor
    # blinks on mixed-refresh VRR systems. Startup only restores remembered
    # state; explicit same-profile clicks, apply, and pending-fix actions still
    # run verification before deciding whether to write anything.
    if (-not [string]::IsNullOrWhiteSpace([string]$script:activeProfile)) {
        Write-TrayLog "Startup profile verification deferred; active profile restored from remembered state only"
    }

    # Narrow one-shot command file used by local automation to ask the already
    # elevated tray to run vetted tray actions. Currently only supports the
    # targeted apply-pending path; it cannot run arbitrary commands.
    Invoke-TrayCommandFile

    # Boot-time auto-update check (non-blocking 8s delay; runs at most once per
    # Windows boot session, verifies SHA-256 before silent upgrade).
    Start-BootAutoUpdateCheck

    # Cold-start complete. Log time-to-ready so regressions surface in the
    # tray log on every relaunch. Target: well under 2000ms now that the
    # catalog load is cache-first.
    if ($script:ColdStartStopwatch) {
        $script:ColdStartStopwatch.Stop()
        Write-TrayLog "ABSO Tray ready in $($script:ColdStartStopwatch.ElapsedMilliseconds)ms (cold-start wall clock)" -Level "INFO"
    }

    [System.Windows.Forms.Application]::Run()
    $script:notifyIcon.Visible = $false
    $script:notifyIcon.Dispose()
}

# ============================================================================
# RUN
# ============================================================================

try {
    Write-TrayLog "ABSO Tray starting (PID: $PID) v$($script:AppVersion)"
    Start-TrayApp
    Write-TrayLog "ABSO Tray exiting normally"
}
catch {
    $fatal = $_.Exception.Message
    Write-TrayLog "ABSO Tray fatal startup/runtime error: $fatal" -Level "ERROR"
    try {
        Write-TrayLog "Fatal location: $(($_.InvocationInfo.PositionMessage -replace '\r?\n',' '))" -Level "ERROR"
        Write-TrayLog "Fatal stack: $(($_.ScriptStackTrace -replace '\r?\n',' <- '))" -Level "ERROR"
    } catch {}
    try {
        [System.Windows.Forms.MessageBox]::Show(
            "computa Tray encountered a fatal error and exited.`n`n$fatal`n`nSee log: $($script:LogFile)",
            "computa",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
    catch {}
}
finally {
    Stop-BootAutoUpdateCheck -KillProcess
    Stop-BackgroundCatalogRefresh
    Stop-LaunchSanitizerTimer
    Stop-TrayGameLogoRefresh
    try { Stop-CpuBalancerForGame } catch {}
    if ($script:StandbyClearTimer) {
        try { $script:StandbyClearTimer.Stop(); $script:StandbyClearTimer.Dispose() } catch {}
        $script:StandbyClearTimer = $null
    }
    # Dispose cached game logo/mark bitmaps so GDI handles are never leaked on exit.
    foreach ($cacheVar in @($script:GameLogos, $script:GameMarks)) {
        if ($cacheVar -is [hashtable]) {
            foreach ($bmp in @($cacheVar.Values)) {
                if ($bmp -is [System.IDisposable]) {
                    try { $bmp.Dispose() } catch {}
                }
            }
            $cacheVar.Clear()
        }
    }
    # Helpers also exit on their own once this process is gone (--owner-pid).
    Stop-TrayLoadCueWatch
    Stop-AllBackgroundLoadHelpers
    Stop-ProcessGuardTimer
    Stop-AuditRuntime -KillProcess
    Stop-NotificationTooltipRestoreTimer
    Stop-TrayMenuPulseTimer
    if ($script:StartupIconHealTimer) {
        try { $script:StartupIconHealTimer.Stop() } catch {}
        try { $script:StartupIconHealTimer.Dispose() } catch {}
    }
    if ($script:ApplyAnimTimer) {
        $script:ApplyAnimTimer.Stop()
        $script:ApplyAnimTimer.Dispose()
    }
    Stop-ActiveProfileVerificationRuntime -KillProcess
    # Unregister event subscriptions
    if ($script:MediaEndedSub) {
        try { Unregister-Event -SubscriptionId $script:MediaEndedSub.Id -ErrorAction SilentlyContinue } catch {}
    }
    if ($script:HotkeyPressedSub) {
        try { Unregister-Event -SubscriptionId $script:HotkeyPressedSub.Id -ErrorAction SilentlyContinue } catch {}
    }
    Close-ThemedToast
    Close-ProgressOverlay
    Close-QuickPanel
    if ($script:notifyIcon) {
        $script:notifyIcon.Visible = $false
        try { $script:notifyIcon.Dispose() } catch {}
    }
    if ($script:HotkeyWindow) {
        try { Unregister-GlobalHotkeys -WindowHandle $script:HotkeyWindow.Handle } catch {}
        try { $script:HotkeyWindow.DestroyHandle() } catch {}
    }
    if ($script:HiddenForm) {
        $script:HiddenForm.Dispose()
    }
    if ($script:MediaPlayer) {
        try { $script:MediaPlayer.Close() } catch {}
        $script:MediaPlayer = $null
    }
    if ($script:FontNormal) {
        try { $script:FontNormal.Dispose() } catch {}
        $script:FontNormal = $null
    }
    if ($script:FontBold) {
        try { $script:FontBold.Dispose() } catch {}
        $script:FontBold = $null
    }
    # Phosphor type-system fonts (added during the Tron HUD overhaul) -
    # previously leaked on exit because the finally block only knew about
    # the legacy FontNormal / FontBold pair.
    foreach ($fontVar in @('FontEyebrow','FontHero','FontMono','FontMenuRow','FontMenuRowBold','FontSectionHeader','FontCategoryHeader')) {
        $fontObj = Get-Variable -Scope Script -Name $fontVar -ValueOnly -ErrorAction SilentlyContinue
        if ($fontObj) {
            try { $fontObj.Dispose() } catch {}
            Set-Variable -Scope Script -Name $fontVar -Value $null
        }
    }
    if ($script:mutex) {
        try { $script:mutex.ReleaseMutex() } catch {}
        $script:mutex.Close()
        $script:mutex = $null
    }
}
