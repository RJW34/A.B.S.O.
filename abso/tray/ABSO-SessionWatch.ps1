# ABSO-SessionWatch.ps1 - Process Guard, Keep-Awake, CPU Balancer, Load & Launch Sanitizer
# Dot-sourced by ABSO-Tray.ps1.

# ============================================================================
# PROCESS GUARD — Demote misbehaving background apps from RealTime priority
# ============================================================================

# Guard elevated Discord priorities when observed; do not assume a priority
# class merely from the process name.
# Process names are queried in a single Get-Process call for efficiency.
$script:ProcessGuardNames = @("Discord", "DiscordPTB", "DiscordCanary")
$script:ProcessGuardCeiling = [System.Diagnostics.ProcessPriorityClass]::Normal
$script:ProcessGuardDemotedPIDs = @{}  # PID -> $true; suppresses repeat log spam
$script:ProcessGuardIdleIntervalMs  = 30000  # 30s when no targets found
$script:ProcessGuardActiveIntervalMs = 5000  # 5s after a demotion (re-escalation window)
$script:ProcessGuardIntervalMs = $script:ProcessGuardIdleIntervalMs

function Get-TrayProcessPriorityRank {
    param([System.Diagnostics.ProcessPriorityClass]$Priority)

    # Win32 constants are identifiers, not an ordered scale: BelowNormal
    # (16384) and Idle (64) are numerically greater than Normal (32).
    switch ($Priority.ToString()) {
        "Idle" { return 0 }
        "BelowNormal" { return 1 }
        "Normal" { return 2 }
        "AboveNormal" { return 3 }
        "High" { return 4 }
        "RealTime" { return 5 }
        default { return -1 }
    }
}

function Invoke-ProcessGuardTick {
    <#
    .SYNOPSIS
    Single Get-Process call for all guard targets. Demotes any above the ceiling.
    Adaptive interval: speeds up after demotion, slows down when idle.
    #>
    $demotedThisTick = $false

    # One call, all names — returns $null when none match
    $procs = Get-Process -Name $script:ProcessGuardNames -ErrorAction SilentlyContinue
    if (-not $procs) {
        # Nothing running — switch to slow poll and clear stale PID cache
        if ($script:ProcessGuardDemotedPIDs.Count -gt 0) { $script:ProcessGuardDemotedPIDs = @{} }
        if ($script:ProcessGuardTimer -and $script:ProcessGuardTimer.Interval -ne $script:ProcessGuardIdleIntervalMs) {
            $script:ProcessGuardTimer.Interval = $script:ProcessGuardIdleIntervalMs
        }
        return
    }

    foreach ($proc in @($procs)) {
        try {
            $was = $proc.PriorityClass
            if ((Get-TrayProcessPriorityRank $was) -gt (Get-TrayProcessPriorityRank $script:ProcessGuardCeiling)) {
                $proc.PriorityClass = $script:ProcessGuardCeiling
                $demotedThisTick = $true

                # Log first demotion per PID only
                $pidKey = $proc.Id
                if (-not $script:ProcessGuardDemotedPIDs.ContainsKey($pidKey)) {
                    $script:ProcessGuardDemotedPIDs[$pidKey] = $true
                    Write-TrayLog "ProcessGuard: Demoted $($proc.ProcessName) (PID $pidKey) from $was to $($script:ProcessGuardCeiling)"
                }
            }
        } catch {
            # Process exited or access denied between enumerate and set — benign
        } finally {
            if ($proc -and $proc -is [System.IDisposable]) {
                try { $proc.Dispose() } catch {}
            }
        }
    }

    # Adaptive interval: fast poll after demotion, slow poll when stable
    $desiredInterval = if ($demotedThisTick) { $script:ProcessGuardActiveIntervalMs } else { $script:ProcessGuardIdleIntervalMs }
    if ($script:ProcessGuardTimer -and $script:ProcessGuardTimer.Interval -ne $desiredInterval) {
        $script:ProcessGuardTimer.Interval = $desiredInterval
    }
}

function Start-ProcessGuardTimer {
    <#
    .SYNOPSIS
    Starts the periodic process guard timer.
    #>
    if ($script:ProcessGuardTimer) {
        try { $script:ProcessGuardTimer.Stop() } catch {}
        try { $script:ProcessGuardTimer.Dispose() } catch {}
    }

    $script:ProcessGuardTimer = New-Object System.Windows.Forms.Timer
    $script:ProcessGuardTimer.Interval = $script:ProcessGuardIdleIntervalMs
    $script:ProcessGuardTimer.Add_Tick({
        try { Invoke-ProcessGuardTick } catch {
            try { Write-TrayLog "ProcessGuard tick error: $($_.Exception.Message)" -Level "WARN" } catch {}
        }
    })
    $script:ProcessGuardTimer.Start()
    Write-TrayLog "ProcessGuard started (idle: $($script:ProcessGuardIdleIntervalMs)ms, active: $($script:ProcessGuardActiveIntervalMs)ms, targets: $($script:ProcessGuardNames -join ', '))"

    # Run once immediately so startup-launched Discord gets caught right away
    try { Invoke-ProcessGuardTick } catch {}
}

function Stop-ProcessGuardTimer {
    if ($script:ProcessGuardTimer) {
        try { $script:ProcessGuardTimer.Stop() } catch {}
        try { $script:ProcessGuardTimer.Dispose() } catch {}
        $script:ProcessGuardTimer = $null
    }
}

# ============================================================================
# LAUNCH SANITIZER - Kill latency-impacting overlays/capture/sync daemons
# whenever the active profile's game binary is detected running.
# ============================================================================
#
# Where ProcessGuard demotes Discord priority continuously, LaunchSanitizer
# only fires while the active profile's game is alive. It calls the Python
# CLI `launch-sweep` against the per-profile killset (overlays, RTSS, Medal,
# Xbox Game Bar, audio-enhancer DPC offenders) so anything that wakes up or
# respawns mid-session is caught without the user having to babysit.
#
# Sweep tier:
#   - always-safe: applied automatically (overlays/capture/OSDs/DPC offenders)
#   - opt-in:      cloud sync + OEM RGB. Off unless TrayConfig flag is true.
#
# Cadence:
#   - idle (no game alive): 30s tick to keep tray overhead near zero
#   - active (game alive):  10s tick to catch respawns quickly
#
# A tick is NOT a backend spawn. Every backend invocation is a cold start of
# the frozen CLI, so an unconditional spawn per active tick put a multi-second
# process-churn burst on the machine every 10s for the whole gaming session.
# The tick now costs a single Get-Process against the resolved killset, and the
# backend is only started when:
#   - the game was just detected (first sweep of the session), or
#   - a killset image is actually alive and needs stopping, or
#   - the maintenance interval elapsed (re-asserts live process priority).
#
# Per-profile launch killset comes from $script:Profiles[<id>].KillsetAlwaysSafe
# which is populated by the catalog cache - no game-specific lists live in the
# tray itself. That cache is deliberately machine-independent and still lists
# images this machine protects via process_overrides.protect, so the pre-check
# uses the `resolved` list the backend reports back from the last sweep, which
# is exactly the set the janitor will act on.

$script:LaunchSanitizerIdleIntervalMs   = 30000
$script:LaunchSanitizerActiveIntervalMs = 10000
# Re-assert live process priority on a slow cadence even when the killset is
# clean. The IFEO priority is applied at game start; this only exists so an
# external tool resetting it mid-session gets corrected within a few minutes.
$script:LaunchSanitizerMaintenanceIntervalMs = 300000
$script:LaunchSanitizerTimer = $null
$script:LaunchSanitizerActiveProfileId = $null
$script:LaunchSanitizerLastSweepStopped = @{}
$script:LaunchSanitizerLoggedStderr = @{}
$script:LaunchSanitizerGameWasAlive = $false
$script:LaunchSanitizerSweepProc = $null
$script:LaunchSanitizerSweepPollTimer = $null
$script:LaunchSanitizerSweepOutputFile = $null
$script:LaunchSanitizerSweepErrorFile = $null
$script:LaunchSanitizerSweepProfileId = $null
$script:LaunchSanitizerSweepFirstDetection = $false
$script:LaunchSanitizerSweepStartedAt = $null
# Protect-filtered killset reported by the last completed sweep, plus the
# profile it belongs to. A mismatch means "unknown" and the pre-check falls
# back to letting the backend decide.
$script:LaunchSanitizerResolvedImages = $null
$script:LaunchSanitizerResolvedProfileId = $null
$script:LaunchSanitizerLastSweepAt = $null
$script:LaunchSanitizerQuietLogged = $false

# --- Game Mode watch ---------------------------------------------------------
# Recording software (Medal, for one) switches Windows Game Mode off each time
# it starts, so the setting drifts after every sign-in while the profile still
# asks for it. The watch is one registry read per sanitizer tick and must stay
# that narrow: the tray does not run profile verification unattended, because
# that read-back queries display and driver state.
$script:GameModeWatchHandledKey = $null
$script:GameModeWatchNextRepairAt = [DateTime]::MinValue
$script:GameModeRepairCooldownMs = 600000
$script:GameModeRepairProc = $null
$script:GameModeRepairOutputFile = $null

# --- Keep-Awake (anti-sleep) for gamepad-driven sessions --------------------
# SetThreadExecutionState inhibits system + display idle sleep for the lifetime
# of the asserting thread. The WinForms timer tick runs on the tray UI thread,
# which lives the whole session, so an ES_CONTINUOUS assertion holds until we
# clear it. Ephemeral and self-reverting: no powercfg edits, no backup/restore,
# and zero interaction with the display/GPU pipeline. Asserted only for profiles
# whose catalog flag KeepAwakeWhileGaming is true (emulators) while their game
# is alive; cleared on game exit, profile change, and tray shutdown.
if (-not ('ABSO.PowerState' -as [type])) {
    Add-Type -Namespace 'ABSO' -Name 'PowerState' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern uint SetThreadExecutionState(uint esFlags);

// The execution-state constants live in C# on purpose: PowerShell 5.1 parses
// the hex literal 0x80000000 as a negative Int32, so a PS-side uint32 cast of
// it threw InvalidCastIConvertible at script load, left the script-scope
// constant empty, and every Set-AbsoKeepAwake tick failed with "Specified
// cast is not valid" (keep-awake never actually asserted; first logged
// 2026-07-09).
public const uint ES_CONTINUOUS       = 0x80000000;
public const uint ES_SYSTEM_REQUIRED  = 0x00000001;
public const uint ES_DISPLAY_REQUIRED = 0x00000002;
public const uint ES_AWAKE = ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED;
'@
}
$script:KeepAwakeAsserted   = $false

function Set-AbsoKeepAwake {
    try {
        $previous = [ABSO.PowerState]::SetThreadExecutionState([ABSO.PowerState]::ES_AWAKE)
        if ($previous -eq [uint32]0) {
            Write-TrayLog "KeepAwake: SetThreadExecutionState rejected the request (returned 0)" -Level "WARN"
            return
        }
        if (-not $script:KeepAwakeAsserted) {
            Write-TrayLog "KeepAwake: inhibiting system/display sleep for active game session"
        }
        $script:KeepAwakeAsserted = $true
    }
    catch {
        Write-TrayLog "KeepAwake: assert failed: $($_.Exception.Message)" -Level "WARN"
    }
}

function Clear-AbsoKeepAwake {
    if (-not $script:KeepAwakeAsserted) { return }
    try {
        [ABSO.PowerState]::SetThreadExecutionState([ABSO.PowerState]::ES_CONTINUOUS) | Out-Null
        Write-TrayLog "KeepAwake: released sleep inhibitor"
    }
    catch {}
    $script:KeepAwakeAsserted = $false
}

# --- Session governor (core-partition steering + ProBalance restraint) ------
# Runs the backend `cpu-balance --pid <game> --stop-file <f>` daemon for the
# session. Steering side (automatic when the profile's catalog-declared
# cpu_partition_policy is not 'off'): the game and its descendants are
# soft-steered toward the fast core partition and the profile's background
# images (plus auto-detected heavy apps) toward the remaining cores via CPU
# Sets — placement only, never priority or clock changes. Restraint side
# (gated on the tray-config `cpuBalancer` flag, default OFF): demotes only
# background CPU spikers (never the game, foreground, anti-cheat, launchers,
# audio, or process_overrides.protect images) and auto-restores them; without
# the opt-in the daemon runs `--no-restraint`. Stopped via the stop-file
# sentinel so the daemon's cleanup restores every demoted priority and clears
# every steered CPU set — never a hard kill except as a last resort.
$script:CpuBalancerProc      = $null
$script:CpuBalancerStopFile  = $null
$script:CpuBalancerProfileId = $null
$script:CpuBalancerGamePid   = $null
$script:CpuBalancerStatusLogged = $false

function Test-CpuBalancerRunning {
    if (-not $script:CpuBalancerProc) { return $false }
    try { return (-not $script:CpuBalancerProc.HasExited) } catch { return $false }
}

function Get-ActiveProfileGamePid {
    <#
    .SYNOPSIS
    Returns the PID of the first running game executable for the active profile,
    or $null. Used to scope the ProBalance governor to the live game.
    #>
    $summary = Get-ActiveProfileKillsetSummary
    if (-not $summary -or -not $summary.Exes -or $summary.Exes.Count -eq 0) { return $null }
    $baseNames = @()
    foreach ($exe in $summary.Exes) {
        if ([string]::IsNullOrWhiteSpace("$exe")) { continue }
        $name = "$exe"
        if ($name.ToLowerInvariant().EndsWith(".exe")) {
            $name = $name.Substring(0, $name.Length - 4)
        }
        $baseNames += $name
    }
    if ($baseNames.Count -eq 0) { return $null }

    $procs = Get-Process -Name $baseNames -ErrorAction SilentlyContinue
    if (-not $procs) { return $null }
    $gamePid = $null
    foreach ($p in @($procs)) {
        if ($null -eq $gamePid) { $gamePid = $p.Id }
        try { $p.Dispose() } catch {}
    }
    return $gamePid
}

function Start-CpuBalancerForGame {
    param(
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [Parameter(Mandatory = $true)][int]$GamePid
    )

    if (Test-CpuBalancerRunning) { return $false }
    if (-not $script:PythonExe) {
        Write-TrayLog "CpuBalancer: PythonExe unresolved; skipping" -Level "WARN"
        return $false
    }

    try {
        # GetTempFileName creates the file; the balancer treats EXISTENCE as the
        # stop signal, so delete it now and only re-create it to request stop.
        $script:CpuBalancerStopFile = [System.IO.Path]::GetTempFileName()
        Remove-Item $script:CpuBalancerStopFile -Force -ErrorAction SilentlyContinue

        $cmdArgs = @("cpu-balance", "--pid", "$GamePid", "--stop-file", "`"$($script:CpuBalancerStopFile)`"")
        # Profile id lets the daemon resolve the catalog-declared core
        # partition policy (game -> fast cores, background list -> the rest).
        $cmdArgs += @("--profile", $ProfileId)
        # ProBalance priority restraint stays an explicit per-machine opt-in
        # (tray-config cpuBalancer). When the governor is running only for the
        # profile-declared partition steering, disable restraint.
        if (-not ($script:TrayConfig -and [bool]$script:TrayConfig.cpuBalancer)) {
            $cmdArgs += "--no-restraint"
        }
        # Tier B opt-ins (default OFF), passed through as CLI flags so the daemon
        # also performs P-core steering / EcoQoS herding / watchdog rules.
        if ($script:TrayConfig -and [bool]$script:TrayConfig.cpuSets) { $cmdArgs += "--cpu-sets" }
        if ($script:TrayConfig -and [bool]$script:TrayConfig.ecoMode) { $cmdArgs += "--eco" }
        if ($script:TrayConfig -and [bool]$script:TrayConfig.watchdog) {
            $cmdArgs += "--watchdog"
            # Restrict the watchdog to demote-only for online/ranked profiles.
            $wdProfile = $script:Profiles[$ProfileId]
            if ($wdProfile -and [bool]$wdProfile.IsOnline) { $cmdArgs += "--online" }
        }
        $arguments = Get-AbsoBackendArgs -CommandArgs $cmdArgs
        $script:CpuBalancerProc = Start-Process -FilePath $script:PythonExe `
            -ArgumentList $arguments `
            -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot
        $script:CpuBalancerProfileId = $ProfileId
        $script:CpuBalancerGamePid = $GamePid
        $policy = 'off'
        $policyProfile = $script:Profiles[$ProfileId]
        if ($policyProfile -and $policyProfile.CpuPartitionPolicy) {
            $policy = $policyProfile.CpuPartitionPolicy
        }
        $mode = if ($cmdArgs -contains "--no-restraint") { "steer-only" } else { "restraint+steer" }
        Write-TrayLog "CpuBalancer: started for '$ProfileId' (game pid $GamePid, partition policy '$policy', $mode)"
        return $true
    }
    catch {
        Write-TrayLog "CpuBalancer: failed to start: $($_.Exception.Message)" -Level "WARN"
        Stop-CpuBalancerForGame
        return $false
    }
}

function Write-PartitionSteerStatusOnce {
    <#
    .SYNOPSIS
    Log the live core-partition status once per game session. The governor
    daemon writes partition-steer.journal (partition kind, CPU-set counts,
    steered pid->image maps) into the installed app root; surfacing it in the
    tray log is what lets the user confirm — without any extra tooling — that
    the game landed on the fast cores and which background apps were moved.
    #>
    if ($script:CpuBalancerStatusLogged) { return }
    if (-not (Test-CpuBalancerRunning)) { return }
    try {
        $journalPath = Join-Path (Get-InstalledAppRoot) "partition-steer.journal"
        if (-not (Test-Path $journalPath)) { return }
        $data = Get-Content $journalPath -Raw -ErrorAction Stop | ConvertFrom-Json
        if (-not $data -or -not $data.kind) { return }
        # A stale journal from a crashed prior session (daemon recovery deletes
        # it moments after spawn) must not be reported as this session's state.
        if ($script:CpuBalancerGamePid -and $data.game_pid -and
            [int]$data.game_pid -ne [int]$script:CpuBalancerGamePid) { return }
        $gameCount = 0
        $bgImages = @()
        if ($data.game) { $gameCount = @($data.game.PSObject.Properties).Count }
        if ($data.background) {
            $bgImages = @($data.background.PSObject.Properties |
                ForEach-Object { "$($_.Value)" } |
                Where-Object { $_ } | Sort-Object -Unique)
        }
        $summary = "Core partition '$($data.kind)': $($data.game_sets) game-side / $($data.background_sets) background-side CPU set(s); $gameCount game process(es) steered"
        if ($bgImages.Count -gt 0) {
            $summary += "; background: $($bgImages -join ', ')"
        }
        Write-TrayLog $summary
        $script:CpuBalancerStatusLogged = $true
    }
    catch {
        # Status logging is best-effort; never disturb the session loop.
    }
}

function Stop-CpuBalancerForGame {
    <#
    .SYNOPSIS
    Graceful stop: drop the stop-file sentinel so the daemon's finally-block
    restores every demoted priority, wait briefly, then reap. Hard-kill only as
    a last resort. Idempotent / safe when nothing is running.
    #>
    if ($script:CpuBalancerStopFile) {
        try { New-Item -ItemType File -Path $script:CpuBalancerStopFile -Force | Out-Null } catch {}
    }
    if ($script:CpuBalancerProc) {
        try {
            if (-not $script:CpuBalancerProc.HasExited) {
                # Balancer polls the sentinel ~1/s; this brief wait happens only
                # on game-exit / profile-change / shutdown (rare events).
                $null = $script:CpuBalancerProc.WaitForExit(3000)
                if (-not $script:CpuBalancerProc.HasExited) {
                    Write-TrayLog "CpuBalancer: graceful stop timed out; killing" -Level "WARN"
                    try { $script:CpuBalancerProc.Kill() } catch {}
                }
            }
        }
        catch {}
        try { $script:CpuBalancerProc.Dispose() } catch {}
        $script:CpuBalancerProc = $null
    }
    if ($script:CpuBalancerStopFile) {
        Remove-Item $script:CpuBalancerStopFile -Force -ErrorAction SilentlyContinue
        $script:CpuBalancerStopFile = $null
    }
    $script:CpuBalancerProfileId = $null
    $script:CpuBalancerGamePid = $null
    $script:CpuBalancerStatusLogged = $false
}

# --- Background load (read-only) ----------------------------------------------
# The backend `load --stream-to <file>` helper samples the process table and
# rewrites one JSON snapshot per interval. Grouping and tags come only from the
# backend; the tray draws what it returns. One helper per role: "panel" while
# the Background Load window is open, "session" while the active profile's game
# runs (the toast cue), and "menu" for one sample when the menu opens with no
# fresh snapshot. A helper stops when its stop file appears and also exits by
# itself when this tray process exits (--owner-pid). Nothing here changes any
# other process.
$script:BackgroundLoadHelpers = @{}
$script:BackgroundLoadFreshSeconds = 30
$script:BackgroundLoadForm = $null
$script:BackgroundLoadPanelState = $null

function Test-BackgroundLoadHelperRunning {
    param([Parameter(Mandatory = $true)][string]$Role)
    $helper = $script:BackgroundLoadHelpers[$Role]
    if (-not $helper) { return $false }
    return (-not $helper.Proc.HasExited)
}

function Start-BackgroundLoadHelper {
    <#
    .SYNOPSIS
    Starts the read-only backend `load` stream for one role; $true when it runs.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Role,
        [int]$IntervalMs = 2000,
        [int]$Top = 12,
        [int]$GamePid = 0,
        [int]$Samples = 0
    )

    if (Test-BackgroundLoadHelperRunning -Role $Role) { return $true }
    # A finished one-shot (or a crashed helper) leaves its folder behind.
    Stop-BackgroundLoadHelper -Role $Role
    if (-not $script:PythonExe) {
        Write-TrayLog "BackgroundLoad: backend path unresolved; $Role helper not started" -Level "WARN"
        return $false
    }

    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("computa-load-" + [guid]::NewGuid().ToString("N").Substring(0, 12))
    $out = Join-Path $dir "snapshot.json"
    $stop = Join-Path $dir "stop"
    $cmdArgs = @(
        "load", "--stream-to", "`"$out`"", "--stop-file", "`"$stop`"",
        "--owner-pid", "$PID", "--interval-ms", "$IntervalMs", "--top", "$Top"
    )
    if ($Samples -gt 0) { $cmdArgs += @("--samples", "$Samples") }
    if ($GamePid -gt 0) { $cmdArgs += @("--game-pid", "$GamePid") }
    try {
        [void][System.IO.Directory]::CreateDirectory($dir)
        $proc = Start-Process -FilePath $script:PythonExe `
            -ArgumentList (Get-AbsoBackendArgs -CommandArgs $cmdArgs) `
            -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
            -RedirectStandardOutput (Join-Path $dir "stdout.txt") `
            -RedirectStandardError (Join-Path $dir "stderr.txt")
        # PS 5.1: cache the handle now or the process object forgets its exit state.
        $null = $proc.Handle
    }
    catch {
        Write-TrayLog "BackgroundLoad: $Role helper failed to start: $($_.Exception.Message)" -Level "WARN"
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        return $false
    }
    # Sampling is housekeeping and may run during a game, so it never competes
    # with it. A helper that already exited throws here and needs no priority.
    try { $proc.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal }
    catch { Write-TrayLog "BackgroundLoad: $Role helper priority not lowered: $($_.Exception.Message)" }

    $script:BackgroundLoadHelpers[$Role] = @{
        Proc = $proc; Dir = $dir; Out = $out; Stop = $stop; GamePid = $GamePid
        StartedAt = [DateTime]::UtcNow; Data = $null; ReadAt = [DateTime]::MinValue
    }
    return $true
}

function Stop-BackgroundLoadHelper {
    <#
    .SYNOPSIS
    Stops one helper through its stop file and removes its folder. Idempotent.
    #>
    param([Parameter(Mandatory = $true)][string]$Role)

    $helper = $script:BackgroundLoadHelpers[$Role]
    if (-not $helper) { return }
    $script:BackgroundLoadHelpers.Remove($Role)
    $proc = $helper.Proc
    if (-not $proc.HasExited) {
        try {
            # The helper looks for this file every 100 ms.
            [System.IO.File]::WriteAllText($helper.Stop, "stop")
            if (-not $proc.WaitForExit(1500)) {
                Write-TrayLog "BackgroundLoad: $Role helper did not stop within 1.5 s; ending it" -Level "WARN"
                $proc.Kill()
            }
        }
        catch {
            Write-TrayLog "BackgroundLoad: stopping the $Role helper failed: $($_.Exception.Message)" -Level "WARN"
        }
    }
    $proc.Dispose()
    Remove-Item -LiteralPath $helper.Dir -Recurse -Force -ErrorAction SilentlyContinue
}

function Stop-AllBackgroundLoadHelpers {
    foreach ($role in @($script:BackgroundLoadHelpers.Keys)) {
        Stop-BackgroundLoadHelper -Role $role
    }
}

function Read-BackgroundLoadSnapshot {
    <#
    .SYNOPSIS
    Returns the newest snapshot one helper wrote (the backend's `data` object),
    or $null when there is none younger than $script:BackgroundLoadFreshSeconds.
    #>
    param([Parameter(Mandatory = $true)][string]$Role)

    $helper = $script:BackgroundLoadHelpers[$Role]
    if (-not $helper -or -not [System.IO.File]::Exists($helper.Out)) { return $null }
    $written = [System.IO.File]::GetLastWriteTimeUtc($helper.Out)
    if (([DateTime]::UtcNow - $written).TotalSeconds -gt $script:BackgroundLoadFreshSeconds) { return $null }
    if ($written -eq $helper.ReadAt) { return $helper.Data }

    try {
        # Every share mode, so the helper can still swap in its next snapshot.
        $stream = New-Object System.IO.FileStream($helper.Out, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        try {
            $reader = New-Object System.IO.StreamReader($stream)
            $text = $reader.ReadToEnd()
        }
        finally { $stream.Dispose() }
    }
    catch [System.IO.IOException] {
        # Caught mid-swap; the previous snapshot stands until the next read.
        return $helper.Data
    }
    $payload = Invoke-JsonSafe -Text $text -Source "BackgroundLoad"
    if (-not $payload -or -not $payload.success -or -not $payload.data) { return $helper.Data }
    $helper.Data = $payload.data
    $helper.ReadAt = $written
    return $helper.Data
}

function Get-BackgroundLoadGamePid {
    <#
    .SYNOPSIS
    The game PID the tray already knows for this session, or 0. With 0 the
    backend still finds a running governor session's game in its journal.
    #>
    if ($script:BackgroundLoadSession) { return [int]$script:BackgroundLoadSession.GamePid }
    if ($script:CpuBalancerGamePid) { return [int]$script:CpuBalancerGamePid }
    return 0
}

# Toast cue: while the active profile's game runs, one "session" helper samples
# every 5 s; when the heaviest non-game group (protected programs included)
# has kept the machine busy for this long, one toast names it. One toast per
# game session, then the helper stops. The thresholds themselves are the
# governor's defaults (LOAD_CUE_* in cpu_balancer.py), applied by the backend.
$script:BackgroundLoadToastSustainSeconds = 20
$script:BackgroundLoadSession = $null

function Stop-BackgroundLoadSession {
    if (-not $script:BackgroundLoadSession) { return }
    $script:BackgroundLoadSession = $null
    Stop-BackgroundLoadHelper -Role "session"
}

function Invoke-BackgroundLoadWatch {
    <#
    .SYNOPSIS
    Launch-sanitizer tick, game alive: keep the session helper running and
    raise the one background-load toast. Costs a property read and a file
    stat per tick; never waits, never touches another process.
    #>
    try {
        $session = $script:BackgroundLoadSession
        if (-not $session) {
            $gamePid = $script:CpuBalancerGamePid
            if (-not $gamePid) { $gamePid = Get-ActiveProfileGamePid }
            if (-not $gamePid) { return }
            $session = @{ GamePid = [int]$gamePid; Starts = 0; Done = $false }
            $script:BackgroundLoadSession = $session
        }
        if ($session.Done) { return }

        if (-not (Test-BackgroundLoadHelperRunning -Role "session")) {
            # A helper that died is restarted once; after that the session
            # goes without the toast rather than respawning every tick.
            if ($session.Starts -ge 2 -or
                -not (Start-BackgroundLoadHelper -Role "session" -IntervalMs 5000 -Top 3 -GamePid $session.GamePid)) {
                Write-TrayLog "BackgroundLoad: session sampling stopped; no load toast this game session" -Level "WARN"
                $session.Done = $true
                Stop-BackgroundLoadHelper -Role "session"
                return
            }
            $session.Starts++
            return
        }

        $snapshot = Read-BackgroundLoadSnapshot -Role "session"
        if (-not $snapshot -or -not [bool]$snapshot.cue.notable) { return }
        if ([double]$snapshot.cue.sustained_s -lt $script:BackgroundLoadToastSustainSeconds) { return }

        $session.Done = $true
        Stop-BackgroundLoadHelper -Role "session"
        $gameName = if ($snapshot.game -and $snapshot.game.image) { [string]$snapshot.game.image } else { "the game" }
        $message = "$($snapshot.cue.detail) while $gameName runs."
        if ([string]$snapshot.cue.tag -eq "protected") {
            $message += " computa leaves it alone (protected)."
        }
        $message += " Details: Actions > Background Load."
        Write-TrayLog ("BackgroundLoad: CPU {0:0}% - {1} (notable for {2:0} s)" -f
            [double]$snapshot.cpu_percent, $snapshot.cue.detail, [double]$snapshot.cue.sustained_s)
        Show-Notification -Title ("Background load: CPU {0:0}%" -f [double]$snapshot.cpu_percent) `
            -Message $message -Type "Warning" -ActionName "Load" -ActionColor $script:Colors.AccentAmber
    }
    catch {
        Write-TrayLog "BackgroundLoad: watch error: $($_.Exception.Message)" -Level "WARN"
    }
}

function Get-ActiveProfileKillsetSummary {
    <#
    .SYNOPSIS
    Returns a quick summary of the launch killset for the currently active profile.
    Used by the QuickPanel / log on startup so the user can confirm the wiring
    survived a profile cache regeneration.
    #>
    $profileId = $script:activeProfile
    if ([string]::IsNullOrWhiteSpace($profileId)) { return $null }
    $profile = $script:Profiles[$profileId]
    if (-not $profile) { return $null }
    return [pscustomobject]@{
        ProfileId    = $profileId
        Exes         = @($profile.Exes)
        AlwaysSafe   = @($profile.KillsetAlwaysSafe)
        OptIn        = @($profile.KillsetOptIn)
        StrictPath   = [bool]$profile.RequiresOverlayFree
    }
}

function Test-IsActiveProfileGameRunning {
    <#
    .SYNOPSIS
    Returns $true if any of the active profile's game executables are alive.
    Strips .exe before calling Get-Process because Get-Process matches by
    base name (no extension).
    #>
    $summary = Get-ActiveProfileKillsetSummary
    if (-not $summary -or -not $summary.Exes -or $summary.Exes.Count -eq 0) {
        return $false
    }
    $baseNames = @()
    foreach ($exe in $summary.Exes) {
        if ([string]::IsNullOrWhiteSpace("$exe")) { continue }
        $name = "$exe"
        if ($name.ToLowerInvariant().EndsWith(".exe")) {
            $name = $name.Substring(0, $name.Length - 4)
        }
        $baseNames += $name
    }
    if ($baseNames.Count -eq 0) { return $false }

    $procs = Get-Process -Name $baseNames -ErrorAction SilentlyContinue
    if ($procs) {
        # Dispose handles right away - PS holds them open otherwise
        foreach ($p in @($procs)) {
            try { $p.Dispose() } catch {}
        }
        return $true
    }
    return $false
}

function Test-LaunchKillsetTargetsAlive {
    <#
    .SYNOPSIS
    Returns $true when any image the janitor would actually stop is running.

    .DESCRIPTION
    One Get-Process call over the whole resolved killset, so an active tick
    costs a single process-table read instead of a backend cold start. Returns
    $true ("assume work exists") whenever the resolved set is unknown or does
    not belong to the active profile, which keeps the pre-check strictly
    conservative: it can add a sweep, never silently skip a needed one.
    #>
    $profileId = $script:activeProfile
    if ([string]::IsNullOrWhiteSpace($profileId)) { return $true }
    if ($script:LaunchSanitizerResolvedProfileId -ne $profileId) { return $true }

    $images = $script:LaunchSanitizerResolvedImages
    if ($null -eq $images) { return $true }
    $images = @($images)
    # A known-empty resolved set means the backend has nothing to sweep for
    # this profile; there is no point starting it again.
    if ($images.Count -eq 0) { return $false }

    $baseNames = @()
    foreach ($image in $images) {
        if ([string]::IsNullOrWhiteSpace("$image")) { continue }
        $name = "$image"
        if ($name.ToLowerInvariant().EndsWith(".exe")) {
            $name = $name.Substring(0, $name.Length - 4)
        }
        $baseNames += $name
    }
    if ($baseNames.Count -eq 0) { return $false }

    $procs = Get-Process -Name $baseNames -ErrorAction SilentlyContinue
    if ($procs) {
        # Dispose handles right away - PS holds them open otherwise
        foreach ($p in @($procs)) {
            try { $p.Dispose() } catch {}
        }
        return $true
    }
    return $false
}

function Get-LaunchSweepReason {
    <#
    .SYNOPSIS
    Returns why the backend sweep should run this tick, or $null to skip it.
    #>
    param([bool]$IsFirstDetection)

    if ($IsFirstDetection) { return "first-detection" }
    if (Test-LaunchKillsetTargetsAlive) { return "killset-target-alive" }

    # The session governor re-asserts the game's priority itself every five
    # minutes, so a periodic backend launch mid-match would only repeat that
    # work. The periodic sweep remains for sessions that run without one.
    if (Test-CpuBalancerRunning) { return $null }

    if (-not $script:LaunchSanitizerLastSweepAt) { return "maintenance" }
    $elapsedMs = ([DateTime]::UtcNow - $script:LaunchSanitizerLastSweepAt).TotalMilliseconds
    if ($elapsedMs -ge $script:LaunchSanitizerMaintenanceIntervalMs) { return "maintenance" }

    return $null
}

function Test-LaunchSweepInFlight {
    if (-not $script:LaunchSanitizerSweepProc) { return $false }
    try {
        return (-not $script:LaunchSanitizerSweepProc.HasExited)
    }
    catch {
        return $false
    }
}

function Stop-LaunchSweepRuntime {
    param([switch]$KillProcess)

    if ($script:LaunchSanitizerSweepPollTimer) {
        try { $script:LaunchSanitizerSweepPollTimer.Stop() } catch {}
        try { $script:LaunchSanitizerSweepPollTimer.Dispose() } catch {}
        $script:LaunchSanitizerSweepPollTimer = $null
    }

    if ($script:LaunchSanitizerSweepProc) {
        try {
            if ($KillProcess -and -not $script:LaunchSanitizerSweepProc.HasExited) {
                $script:LaunchSanitizerSweepProc.Kill()
            }
        } catch {}
        try { $script:LaunchSanitizerSweepProc.Dispose() } catch {}
        $script:LaunchSanitizerSweepProc = $null
    }

    foreach ($path in @($script:LaunchSanitizerSweepOutputFile, $script:LaunchSanitizerSweepErrorFile)) {
        if ($path) { Remove-Item $path -Force -ErrorAction SilentlyContinue }
    }
    $script:LaunchSanitizerSweepOutputFile = $null
    $script:LaunchSanitizerSweepErrorFile = $null
    $script:LaunchSanitizerSweepProfileId = $null
    $script:LaunchSanitizerSweepFirstDetection = $false
    $script:LaunchSanitizerSweepStartedAt = $null
}

function Apply-LaunchSweepPayload {
    param(
        [AllowNull()][object]$Payload,
        [string]$ProfileId,
        [bool]$IsFirstDetection
    )

    if (-not $Payload) { return }

    # Every CLI --json response is wrapped in {success, data}. This function
    # used to read $Payload.result straight off the envelope, which is always
    # $null, so it silently returned before doing anything: no stopped-image
    # log lines, no payload warnings, and no sanitizer toast for the entire
    # history of the feature. Unwrap first, and tolerate a bare payload so a
    # direct caller (or a future unwrapped source) still works.
    $sweep = $Payload
    if ($null -ne $Payload.data) { $sweep = $Payload.data }

    # The backend reports the exact protect-filtered image set it swept. Cache
    # it against its profile so later ticks can answer "is there anything to
    # do?" with one Get-Process instead of another backend cold start.
    $resolvedImages = $sweep.resolved
    if ($null -ne $resolvedImages) {
        $script:LaunchSanitizerResolvedImages = @($resolvedImages)
        $script:LaunchSanitizerResolvedProfileId = $ProfileId
    }

    if (-not $sweep.result) { return }

    $stopped = @()
    if ($sweep.result.stopped) { $stopped = @($sweep.result.stopped) }

    foreach ($img in $stopped) {
        if (-not $script:LaunchSanitizerLastSweepStopped.ContainsKey("$img")) {
            $script:LaunchSanitizerLastSweepStopped["$img"] = $true
            Write-TrayLog "LaunchSanitizer: stopped $img during '$ProfileId' session"
        }
    }

    if ($sweep.result.warnings) {
        foreach ($warning in @($sweep.result.warnings)) {
            Write-TrayLog "LaunchSanitizer warning: $warning" -Level "WARN"
        }
    }

    # Surface a single toast on the FIRST sweep that actually stops
    # something, so the user knows the launch sanitizer did its job.
    # Subsequent ticks (e.g. Medal respawn) stay quiet in the log.
    if ($IsFirstDetection -and $stopped.Count -gt 0) {
        $summary = $stopped -join ", "
        if ($summary.Length -gt 80) {
            $summary = $summary.Substring(0, 80) + "..."
        }
        try {
            $sanitizerProfile = $null
            if (-not [string]::IsNullOrWhiteSpace($ProfileId) -and $script:Profiles -and $script:Profiles.Contains($ProfileId)) {
                $sanitizerProfile = $script:Profiles[$ProfileId]
            }
            $sanitizerVisual = Get-TrayProfileToastVisualArgs -ProfileId $ProfileId -Profile $sanitizerProfile -ActiveBadge
            $sanitizerTitle = if ($sanitizerProfile) {
                Get-TrayProfileDisplayName -ProfileId $ProfileId
            }
            else {
                "computa Launch Sanitizer"
            }
            Show-Notification @sanitizerVisual -Title $sanitizerTitle `
                -Message "Launch sanitizer stopped: $summary" `
                -Type "Success" `
                -MetaText $ProfileId
        } catch {
            Write-TrayLog "LaunchSanitizer: notification failed: $($_.Exception.Message)" -Level "WARN"
        }
    }
}

function Complete-LaunchSweepIfReady {
    $proc = $script:LaunchSanitizerSweepProc
    if (-not $proc) {
        Stop-LaunchSweepRuntime
        return
    }

    $elapsedSeconds = if ($script:LaunchSanitizerSweepStartedAt) {
        ([DateTime]::UtcNow - $script:LaunchSanitizerSweepStartedAt).TotalSeconds
    }
    else {
        0
    }
    if (-not $proc.HasExited -and $elapsedSeconds -lt 30) {
        return
    }

    try {
        if ($script:LaunchSanitizerSweepPollTimer) {
            $script:LaunchSanitizerSweepPollTimer.Stop()
        }

        if (-not $proc.HasExited) {
            try { $proc.Kill() } catch {}
            throw "launch-sweep timed out after 30s"
        }

        $exitCode = $proc.ExitCode
        $stdout = Get-Content $script:LaunchSanitizerSweepOutputFile -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content $script:LaunchSanitizerSweepErrorFile -Raw -ErrorAction SilentlyContinue
        if ($stderr) {
            # Sweeps repeat every 10 s while a game is alive, and expected
            # janitor chatter (e.g. "refused to sweep protected image" for
            # process_overrides.protect entries) repeats identically each
            # tick. Log each distinct stderr blob once per game session so
            # the first occurrence stays visible as evidence without
            # flooding the log every tick.
            $stderrKey = "$stderr".Trim()
            if (-not $script:LaunchSanitizerLoggedStderr.ContainsKey($stderrKey)) {
                $script:LaunchSanitizerLoggedStderr[$stderrKey] = $true
                Write-TrayLog "LaunchSanitizer stderr: $stderr" -Level "WARN"
            }
        }
        if ($null -ne $exitCode -and $exitCode -ne 0) {
            Write-TrayLog "LaunchSanitizer: launch-sweep exited $exitCode" -Level "WARN"
        }

        $payload = Invoke-JsonSafe -Text $stdout -Source "LaunchSweep"
        Apply-LaunchSweepPayload `
            -Payload $payload `
            -ProfileId $script:LaunchSanitizerSweepProfileId `
            -IsFirstDetection ([bool]$script:LaunchSanitizerSweepFirstDetection)
    }
    catch {
        Write-TrayLog "LaunchSanitizer: launch-sweep completion failed: $($_.Exception.Message)" -Level "WARN"
    }
    finally {
        Stop-LaunchSweepRuntime
    }
}

function Start-LaunchSweepCliProcess {
    <#
    .SYNOPSIS
    Starts the ABSO backend `launch-sweep <profile> --json` without blocking
    the WinForms UI thread. Completion is handled by Complete-LaunchSweepIfReady.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [bool]$IncludeOptIn = $false,
        [bool]$IsFirstDetection = $false
    )

    if (Test-LaunchSweepInFlight) {
        Write-TrayLog "LaunchSanitizer: sweep already running; skipping duplicate tick"
        return $false
    }

    if (-not $script:PythonExe) {
        Write-TrayLog "LaunchSanitizer: PythonExe unresolved; skipping sweep" -Level "WARN"
        return $false
    }

    $arguments = Get-AbsoBackendArgs -CommandArgs @("launch-sweep", $ProfileId, "--json")
    if ($IncludeOptIn) {
        $arguments += "--include-opt-in"
    }

    try {
        $script:LaunchSanitizerSweepOutputFile = [System.IO.Path]::GetTempFileName()
        $script:LaunchSanitizerSweepErrorFile = "$($script:LaunchSanitizerSweepOutputFile).err"
        $script:LaunchSanitizerSweepProfileId = $ProfileId
        $script:LaunchSanitizerSweepFirstDetection = $IsFirstDetection
        $script:LaunchSanitizerSweepStartedAt = [DateTime]::UtcNow

        $script:LaunchSanitizerSweepProc = Start-Process -FilePath $script:PythonExe `
            -ArgumentList $arguments `
            -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
            -RedirectStandardOutput $script:LaunchSanitizerSweepOutputFile `
            -RedirectStandardError $script:LaunchSanitizerSweepErrorFile
        # PS 5.1: cache the handle now or .ExitCode reads $null after exit.
        if ($script:LaunchSanitizerSweepProc) { $null = $script:LaunchSanitizerSweepProc.Handle }

        # The sweep is housekeeping and runs while a game owns the machine, so
        # it must never compete with the game for CPU. Non-fatal: a process
        # that already exited (fast sweep) throws here and needs no priority.
        try {
            $script:LaunchSanitizerSweepProc.PriorityClass =
                [System.Diagnostics.ProcessPriorityClass]::BelowNormal
        }
        catch {}

        $pollTimer = New-Object System.Windows.Forms.Timer
        $pollTimer.Interval = 400
        $pollTimer.Add_Tick({ Complete-LaunchSweepIfReady })
        $script:LaunchSanitizerSweepPollTimer = $pollTimer
        $pollTimer.Start()
        return $true
    }
    catch {
        Write-TrayLog "LaunchSanitizer: failed to start launch-sweep: $($_.Exception.Message)" -Level "WARN"
        Stop-LaunchSweepRuntime -KillProcess
        return $false
    }
}

function Get-WindowsGameModeEnabled {
    <#
    .SYNOPSIS
    Reads the Windows Game Mode switch. $null when Windows has no value stored,
    which is its default (on).
    #>
    # Raw .NET on purpose: the hidden startup host cannot autoload every cmdlet.
    $value = [Microsoft.Win32.Registry]::GetValue(
        "HKEY_CURRENT_USER\Software\Microsoft\GameBar", "AutoGameModeEnabled", $null)
    if ($null -eq $value) { return $null }
    return ([int]$value -ne 0)
}

function Start-GameModeRepairCliProcess {
    <#
    .SYNOPSIS
    Starts the backend `repair-game-mode <profile> --json` without blocking the
    UI thread. Complete-GameModeRepair reads the result on the next tick.
    #>
    param([Parameter(Mandatory = $true)][string]$ProfileId)

    if (-not $script:PythonExe) {
        Write-TrayLog "GameModeWatch: backend path unresolved; skipping repair" -Level "WARN"
        return
    }

    $outputFile = [System.IO.Path]::GetTempFileName()
    $proc = Start-Process -FilePath $script:PythonExe `
        -ArgumentList (Get-AbsoBackendArgs -CommandArgs @("repair-game-mode", $ProfileId, "--json")) `
        -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
        -RedirectStandardOutput $outputFile `
        -RedirectStandardError "$outputFile.err"
    # PS 5.1: cache the handle now or the process object forgets its exit state.
    $null = $proc.Handle
    # Housekeeping must never compete with a running game for CPU. A process
    # that already exited throws here and needs no priority.
    try { $proc.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}

    $script:GameModeRepairProc = $proc
    $script:GameModeRepairOutputFile = $outputFile
}

function Complete-GameModeRepair {
    <#
    .SYNOPSIS
    Logs what the last Game Mode repair did and releases its process and files.
    #>
    $proc = $script:GameModeRepairProc
    $outputFile = $script:GameModeRepairOutputFile
    $script:GameModeRepairProc = $null
    $script:GameModeRepairOutputFile = $null

    # One registry read and write that outlasts a whole tick is stuck.
    if (-not $proc.HasExited) {
        try { $proc.Kill() } catch {}
        Write-TrayLog "GameModeWatch: repair did not finish within one tick; stopped it" -Level "WARN"
    }
    $stdout = Get-Content $outputFile -Raw -ErrorAction SilentlyContinue
    $stderr = Get-Content "$outputFile.err" -Raw -ErrorAction SilentlyContinue
    Remove-Item $outputFile, "$outputFile.err" -Force -ErrorAction SilentlyContinue
    $proc.Dispose()

    if ($stderr) { Write-TrayLog "GameModeWatch stderr: $stderr" -Level "WARN" }
    $payload = Invoke-JsonSafe -Text $stdout -Source "GameModeRepair"
    $repair = if ($payload) { $payload.data } else { $null }
    if (-not $repair) {
        Write-TrayLog "GameModeWatch: repair returned no result" -Level "WARN"
    }
    elseif ($repair.error) {
        Write-TrayLog "GameModeWatch: repair failed: $($repair.error)" -Level "WARN"
    }
    elseif ($repair.changed) {
        Write-TrayLog "GameModeWatch: backend switched Game Mode back on for '$($repair.profile)'"
    }
    else {
        Write-TrayLog "GameModeWatch: backend changed nothing ($($repair.detail))"
    }
}

function Invoke-GameModeWatch {
    <#
    .SYNOPSIS
    Notices Windows Game Mode being switched off under the active profile and
    asks the backend to put it back.

    .DESCRIPTION
    Acts once per change: the profile and value last dealt with are remembered,
    so a profile that leaves Game Mode alone costs one backend start rather
    than one per tick. Repairs are also spaced apart, so a tool that keeps
    switching Game Mode off cannot make the tray start a backend process on
    every tick of a game session.
    #>
    param([Parameter(Mandatory = $true)][string]$ProfileId)

    try {
        if ($script:GameModeRepairProc) { Complete-GameModeRepair }

        $enabled = Get-WindowsGameModeEnabled
        $watchKey = "$ProfileId|$enabled"
        if ($watchKey -eq $script:GameModeWatchHandledKey) { return }

        if ($enabled -ne $false) {
            if ($script:GameModeWatchHandledKey -eq "$ProfileId|False") {
                Write-TrayLog "GameModeWatch: Windows Game Mode reads on again under '$ProfileId'"
            }
            $script:GameModeWatchHandledKey = $watchKey
            return
        }

        # Not marked as handled, so a later tick tries again. (A profile apply
        # or restore needs no check here: the tick is paused for its duration.)
        if ([DateTime]::UtcNow -lt $script:GameModeWatchNextRepairAt) { return }

        Write-TrayLog "GameModeWatch: Windows Game Mode is off under '$ProfileId'; asking the backend to check it"
        $script:GameModeWatchHandledKey = $watchKey
        $script:GameModeWatchNextRepairAt = [DateTime]::UtcNow.AddMilliseconds($script:GameModeRepairCooldownMs)
        Start-GameModeRepairCliProcess -ProfileId $ProfileId
    }
    catch {
        # A failed watch must not stop the rest of the sanitizer tick.
        Write-TrayLog "GameModeWatch error: $($_.Exception.Message)" -Level "WARN"
    }
}

function Invoke-LaunchSanitizerTick {
    <#
    .SYNOPSIS
    One tick of the launch sanitizer. Idempotent and cheap when the active
    profile's game is not running.
    #>
    try {
        if (-not (Sync-TrayBackendProfileState)) { return }
        $profileId = $script:activeProfile
        if ([string]::IsNullOrWhiteSpace($profileId)) {
            if (Test-LaunchSweepInFlight) {
                Stop-LaunchSweepRuntime -KillProcess
            }
            $script:LaunchSanitizerActiveProfileId = $null
            $script:LaunchSanitizerGameWasAlive = $false
            $script:LaunchSanitizerLastSweepAt = $null
            $script:LaunchSanitizerQuietLogged = $false
            Clear-AbsoKeepAwake
            Stop-CpuBalancerForGame
            Stop-BackgroundLoadSession
            if ($script:LaunchSanitizerTimer -and $script:LaunchSanitizerTimer.Interval -ne $script:LaunchSanitizerIdleIntervalMs) {
                $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerIdleIntervalMs
            }
            return
        }

        Invoke-GameModeWatch -ProfileId $profileId

        if (
            (Test-LaunchSweepInFlight) -and
            $script:LaunchSanitizerSweepProfileId -and
            $script:LaunchSanitizerSweepProfileId -ne $profileId
        ) {
            Write-TrayLog "LaunchSanitizer: active profile changed; canceling in-flight sweep for '$script:LaunchSanitizerSweepProfileId'"
            Stop-LaunchSweepRuntime -KillProcess
            Stop-CpuBalancerForGame
        }

        $profile = $script:Profiles[$profileId]
        if (-not $profile -or -not $profile.Exes -or $profile.Exes.Count -eq 0) {
            # Profile defines no game executable (productivity etc.). Session
            # features depend on game liveness, independently of overlay policy.
            if (Test-LaunchSweepInFlight) {
                Stop-LaunchSweepRuntime -KillProcess
            }
            $script:LaunchSanitizerActiveProfileId = $profileId
            $script:LaunchSanitizerGameWasAlive = $false
            $script:LaunchSanitizerLastSweepAt = $null
            $script:LaunchSanitizerQuietLogged = $false
            Clear-AbsoKeepAwake
            Stop-CpuBalancerForGame
            Stop-BackgroundLoadSession
            if ($script:LaunchSanitizerTimer -and $script:LaunchSanitizerTimer.Interval -ne $script:LaunchSanitizerIdleIntervalMs) {
                $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerIdleIntervalMs
            }
            return
        }

        $gameAlive = Test-IsActiveProfileGameRunning

        if (-not $gameAlive) {
            if ($script:LaunchSanitizerGameWasAlive) {
                Write-TrayLog "LaunchSanitizer: $profileId game exited; resuming idle cadence"
                $script:LaunchSanitizerLastSweepStopped = @{}
                $script:LaunchSanitizerLoggedStderr = @{}
            }
            $script:LaunchSanitizerGameWasAlive = $false
            $script:LaunchSanitizerLastSweepAt = $null
            $script:LaunchSanitizerQuietLogged = $false
            $script:LaunchSanitizerActiveProfileId = $profileId
            Clear-AbsoKeepAwake
            Stop-CpuBalancerForGame
            Stop-BackgroundLoadSession
            if ($script:LaunchSanitizerTimer -and $script:LaunchSanitizerTimer.Interval -ne $script:LaunchSanitizerIdleIntervalMs) {
                $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerIdleIntervalMs
            }
            return
        }

        # Keep-Awake: emulator-style profiles inhibit system/display sleep while
        # the game is alive (gamepad input does not reset the OS idle timer).
        # Idempotent: re-asserting identical flags each tick is a no-op, and an
        # alive-but-not-eligible profile (e.g. a shooter) clears any stale state.
        # The tray-config flag defaults to allowed when absent.
        $keepAwakeAllowed = $true
        if ($script:TrayConfig -and $null -ne $script:TrayConfig.keepAwakeWhileGaming) {
            $keepAwakeAllowed = [bool]$script:TrayConfig.keepAwakeWhileGaming
        }
        if ([bool]$profile.KeepAwakeWhileGaming -and $keepAwakeAllowed) {
            Set-AbsoKeepAwake
        }
        else {
            Clear-AbsoKeepAwake
        }

        # Session governor: spawn the cpu-balance daemon for the session when
        # anything needs it — ProBalance restraint (tray-config cpuBalancer,
        # default OFF), any Tier B tray flag, or the profile's own
        # catalog-declared core-partition policy (game -> fast cores,
        # background apps -> the rest; automatic on gaming lanes). Without the
        # cpuBalancer opt-in the daemon runs steer-only (--no-restraint).
        # Self-exits when the game dies; also stopped on exit below.
        $cpuBalancerAllowed = $false
        if ($script:TrayConfig -and $null -ne $script:TrayConfig.cpuBalancer) {
            $cpuBalancerAllowed = [bool]$script:TrayConfig.cpuBalancer
        }
        $governorNeeded = $cpuBalancerAllowed
        if (-not $governorNeeded -and $script:TrayConfig) {
            if ([bool]$script:TrayConfig.cpuSets) { $governorNeeded = $true }
            elseif ([bool]$script:TrayConfig.ecoMode) { $governorNeeded = $true }
            elseif ([bool]$script:TrayConfig.watchdog) { $governorNeeded = $true }
        }
        if (-not $governorNeeded -and $profile -and $profile.CpuPartitionPolicy -and
            $profile.CpuPartitionPolicy -ne 'off') {
            $governorNeeded = $true
        }
        if ($governorNeeded) {
            if (-not (Test-CpuBalancerRunning)) {
                $gameProcId = Get-ActiveProfileGamePid
                if ($gameProcId) {
                    Start-CpuBalancerForGame -ProfileId $profileId -GamePid $gameProcId | Out-Null
                }
            }
            else {
                # Once per session, surface what the partition actually did
                # (kind, set counts, steered background images) from the
                # daemon's journal on the next 10 s tick after startup.
                Write-PartitionSteerStatusOnce
            }
        }
        elseif (Test-CpuBalancerRunning) {
            Stop-CpuBalancerForGame
        }

        # Read-only background-load watch: samples, never changes a process.
        # Handles its own errors so the sweep below always runs.
        Invoke-BackgroundLoadWatch

        $includeOptIn = $false
        if ($script:TrayConfig -and $script:TrayConfig.aggressiveProcessJanitor) {
            $includeOptIn = [bool]$script:TrayConfig.aggressiveProcessJanitor
        }

        if (-not $profile.KillsetAlwaysSafe -and -not ($includeOptIn -and $profile.KillsetOptIn)) {
            $script:LaunchSanitizerActiveProfileId = $profileId
            $script:LaunchSanitizerGameWasAlive = $true
            if ($script:LaunchSanitizerTimer) {
                $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerActiveIntervalMs
            }
            return
        }

        # First detection of game-alive transitions logs a banner so the user
        # can correlate it with their session in the log.
        $isFirstDetection = -not $script:LaunchSanitizerGameWasAlive
        if ($isFirstDetection) {
            $exeList = ($profile.Exes -join ", ")
            $tier = if ($includeOptIn) { "always-safe + opt-in" } else { "always-safe" }
            Write-TrayLog "LaunchSanitizer: game detected for '$profileId' ($exeList) - sweeping $tier killset"
        }

        if (Test-LaunchSweepInFlight) {
            if ($script:LaunchSanitizerTimer -and $script:LaunchSanitizerTimer.Interval -ne $script:LaunchSanitizerActiveIntervalMs) {
                $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerActiveIntervalMs
            }
            return
        }

        # Cheap gate: only pay for a backend cold start when this tick has real
        # work. A clean killset makes the rest of the session cost one
        # Get-Process per tick instead of a multi-second sweep process.
        $sweepReason = Get-LaunchSweepReason -IsFirstDetection $isFirstDetection
        if (-not $sweepReason) {
            if (-not $script:LaunchSanitizerQuietLogged) {
                $script:LaunchSanitizerQuietLogged = $true
                Write-TrayLog "LaunchSanitizer: killset clean for '$profileId'; backend idle until a target respawns"
            }
            $script:LaunchSanitizerActiveProfileId = $profileId
            if ($script:LaunchSanitizerTimer -and $script:LaunchSanitizerTimer.Interval -ne $script:LaunchSanitizerActiveIntervalMs) {
                $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerActiveIntervalMs
            }
            return
        }

        if ($script:LaunchSanitizerQuietLogged -and $sweepReason -ne "first-detection") {
            Write-TrayLog "LaunchSanitizer: sweeping '$profileId' ($sweepReason)"
        }
        $script:LaunchSanitizerQuietLogged = $false

        $started = Start-LaunchSweepCliProcess `
            -ProfileId $profileId `
            -IncludeOptIn $includeOptIn `
            -IsFirstDetection $isFirstDetection
        if ($started) {
            $script:LaunchSanitizerActiveProfileId = $profileId
            $script:LaunchSanitizerGameWasAlive = $true
            $script:LaunchSanitizerLastSweepAt = [DateTime]::UtcNow
        }
        if ($script:LaunchSanitizerTimer -and $script:LaunchSanitizerTimer.Interval -ne $script:LaunchSanitizerActiveIntervalMs) {
            $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerActiveIntervalMs
        }
    }
    catch {
        Write-TrayLog "LaunchSanitizer tick error: $($_.Exception.Message)" -Level "WARN"
    }
}

function Start-LaunchSanitizerTimer {
    if ($script:LaunchSanitizerTimer) {
        try { $script:LaunchSanitizerTimer.Stop() } catch {}
        try { $script:LaunchSanitizerTimer.Dispose() } catch {}
    }

    $script:LaunchSanitizerTimer = New-Object System.Windows.Forms.Timer
    $script:LaunchSanitizerTimer.Interval = $script:LaunchSanitizerIdleIntervalMs
    $script:LaunchSanitizerTimer.Add_Tick({
        try { Invoke-LaunchSanitizerTick } catch {
            try { Write-TrayLog "LaunchSanitizer outer tick error: $($_.Exception.Message)" -Level "WARN" } catch {}
        }
    })
    $script:LaunchSanitizerTimer.Start()
    Write-TrayLog "LaunchSanitizer started (idle: $($script:LaunchSanitizerIdleIntervalMs)ms, active: $($script:LaunchSanitizerActiveIntervalMs)ms)"

    # Fire one immediate tick so a game that was already running when the tray
    # started gets sanitized without waiting 30 seconds.
    try { Invoke-LaunchSanitizerTick } catch {}
}

function Stop-LaunchSanitizerTimer {
    if ($script:LaunchSanitizerTimer) {
        try { $script:LaunchSanitizerTimer.Stop() } catch {}
        try { $script:LaunchSanitizerTimer.Dispose() } catch {}
        $script:LaunchSanitizerTimer = $null
    }
    Stop-LaunchSweepRuntime -KillProcess
    if ($script:GameModeRepairProc) { Complete-GameModeRepair }
    Clear-AbsoKeepAwake
    Stop-CpuBalancerForGame
    Stop-BackgroundLoadSession
}

# ============================================================================
# BOOT-TIME AUTO-UPDATE (NON-BLOCKING, SHA-256 VERIFIED)
# ============================================================================

$script:AutoUpdateDelayTimer = $null
$script:AutoUpdatePollTimer = $null
$script:AutoUpdateProcess = $null
$script:AutoUpdateOutputFile = $null
$script:AutoUpdateStartedAt = $null
$script:AutoUpdateRetryCount = 0
$script:AutoUpdateCheckedThisProcess = $false

function Test-TrayInstalledRuntime {
    <#
    .SYNOPSIS
    Returns $true when running from an installed computa root (Program Files or legacy LocalAppData),
    never from a developer source checkout.
    #>
    if ([string]::IsNullOrWhiteSpace($script:ScriptDir)) { return $false }
    try {
        $resolvedScript = [System.IO.Path]::GetFullPath($script:ScriptDir).TrimEnd('\')
        $roots = @()
        if ($env:ProgramFiles) {
            $roots += [System.IO.Path]::GetFullPath((Join-Path $env:ProgramFiles "computa")).TrimEnd('\')
        }
        if ($env:LOCALAPPDATA) {
            $roots += [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer")).TrimEnd('\')
        }
        foreach ($root in $roots) {
            if ($resolvedScript.StartsWith($root + "\", [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
    }
    catch {}
    return $false
}

function Stop-BootAutoUpdateCheck {
    param([switch]$KillProcess)
    if ($script:AutoUpdateDelayTimer) {
        try { $script:AutoUpdateDelayTimer.Stop() } catch {}
        try { $script:AutoUpdateDelayTimer.Dispose() } catch {}
        $script:AutoUpdateDelayTimer = $null
    }
    if ($script:AutoUpdatePollTimer) {
        try { $script:AutoUpdatePollTimer.Stop() } catch {}
        try { $script:AutoUpdatePollTimer.Dispose() } catch {}
        $script:AutoUpdatePollTimer = $null
    }
    if ($script:AutoUpdateProcess) {
        try {
            if ($KillProcess -and -not $script:AutoUpdateProcess.HasExited) {
                $script:AutoUpdateProcess.Kill()
            }
        } catch {}
        try { $script:AutoUpdateProcess.Dispose() } catch {}
        $script:AutoUpdateProcess = $null
    }
    if ($script:AutoUpdateOutputFile) {
        try { Remove-Item -LiteralPath $script:AutoUpdateOutputFile -Force -ErrorAction SilentlyContinue } catch {}
        $script:AutoUpdateOutputFile = $null
    }
    $script:AutoUpdateStartedAt = $null
}

function Invoke-VerifiedInstallerHandoff {
    param(
        [string]$InstallerPath,
        [string]$LatestVersion
    )
    if ([string]::IsNullOrWhiteSpace($InstallerPath) -or -not (Test-Path -LiteralPath $InstallerPath)) {
        Write-TrayLog "AutoUpdate: verified installer path missing ($InstallerPath)" -Level "WARN"
        return $false
    }
    Write-TrayLog "AutoUpdate: handing off to verified silent installer for v$LatestVersion ($InstallerPath)" -Level "INFO"
    try {
        Show-Notification -Title "computa" -Message "Updating to v$LatestVersion..." -Type "Info"
    } catch {}

    # Release the single-instance mutex BEFORE launching Inno Setup so AppMutex
    # does not block the silent upgrade, then exit cleanly so no tray files are locked.
    if ($script:mutex) {
        try { $script:mutex.ReleaseMutex() } catch {}
        try { $script:mutex.Close() } catch {}
        $script:mutex = $null
    }

    try {
        $installerArgs = @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/SP-", "/CLOSEAPPLICATIONS", "/RELAUNCHTRAY")
        Start-Process -FilePath $InstallerPath -ArgumentList $installerArgs -WindowStyle Hidden | Out-Null
        [System.Windows.Forms.Application]::Exit()
        return $true
    }
    catch {
        Write-TrayLog "AutoUpdate: failed to launch silent installer: $($_.Exception.Message)" -Level "WARN"
        return $false
    }
}

function Complete-BootAutoUpdateStage {
    if (-not $script:AutoUpdateProcess) { return }
    try {
        if (-not $script:AutoUpdateProcess.HasExited) {
            if ($script:AutoUpdateStartedAt -and (([DateTime]::UtcNow - $script:AutoUpdateStartedAt).TotalSeconds -ge 120)) {
                Write-TrayLog "AutoUpdate: stage timed out after 120s; aborting" -Level "WARN"
                Stop-BootAutoUpdateCheck -KillProcess
            }
            return
        }

        $rawOutput = ""
        if ($script:AutoUpdateOutputFile -and (Test-Path -LiteralPath $script:AutoUpdateOutputFile)) {
            $rawOutput = [System.IO.File]::ReadAllText($script:AutoUpdateOutputFile)
        }
        Stop-BootAutoUpdateCheck

        if ([string]::IsNullOrWhiteSpace($rawOutput)) {
            Write-TrayLog "AutoUpdate: backend returned empty output" -Level "WARN"
            return
        }

        $parsed = $null
        try { $parsed = $rawOutput | ConvertFrom-Json } catch {
            Write-TrayLog "AutoUpdate: failed to parse JSON output" -Level "WARN"
            return
        }
        $payload = if ($parsed -and $parsed.PSObject.Properties['data'] -and $null -ne $parsed.data) { $parsed.data } else { $parsed }

        $status = [string]$payload.status
        $latestVer = [string]$payload.latest_version
        switch ($status) {
            "checked_recently" {}
            "up_to_date" {
                Write-TrayLog "AutoUpdate: up to date (v$($payload.installed_version))"
            }
            "network_error" {
                Write-TrayLog "AutoUpdate: network unavailable ($($payload.error))" -Level "WARN"
                if ($script:AutoUpdateRetryCount -lt 1) {
                    $script:AutoUpdateRetryCount++
                    Write-TrayLog "AutoUpdate: scheduling one 45s retry for post-boot network readiness"
                    Start-BootAutoUpdateDelay -DelayMs 45000
                }
            }
            "ready_to_install" {
                $installerPath = [string]$payload.installer_path
                $isInstalled = Test-TrayInstalledRuntime
                $isBusy = Test-AutoUpdateMustWait
                if ($isInstalled -and -not $isBusy) {
                    $null = Invoke-VerifiedInstallerHandoff -InstallerPath $installerPath -LatestVersion $latestVer
                }
                else {
                    $reason = if (-not $isInstalled) { "non-installed runtime" } else { "game or profile change in progress" }
                    Write-TrayLog "AutoUpdate: v$latestVer verified and staged, deferring install ($reason)" -Level "INFO"
                    try {
                        Show-Notification -Title "computa Update Ready" -Message "v$latestVer is downloaded and installs by itself later, when no game is running." -Type "Info"
                    } catch {}
                }
            }
            "manual_update_required" {
                Write-TrayLog "AutoUpdate: v$latestVer available (manual download required)" -Level "INFO"
                try {
                    Show-Notification -Title "computa Update Available" -Message "v$latestVer is available on GitHub Releases." -Type "Info"
                } catch {}
            }
            default {
                Write-TrayLog "AutoUpdate: status=$status ($($payload.error))" -Level "WARN"
            }
        }
    }
    catch {
        Write-TrayLog "AutoUpdate poll error: $($_.Exception.Message)" -Level "WARN"
        Stop-BootAutoUpdateCheck -KillProcess
    }
}

function Test-AutoUpdateMustWait {
    <#
    .SYNOPSIS
    $true while installing would disturb something: a profile change, or any
    game computa has a profile for. The installer restarts the tray.
    #>
    if ($script:MutatingOperationInProgress) { return $true }
    # Desktop profiles list browsers and editors; those are not games.
    $notGames = @("brave", "chrome", "firefox", "msedge", "msedgewebview2", "code", "devenv", "idea64", "windowsterminal")
    $names = @($script:Profiles.Values | ForEach-Object { @($_.Exes) } |
        ForEach-Object { "$_" -replace '(?i)\.exe$', '' } |
        Where-Object { $_ -and $notGames -notcontains $_.ToLowerInvariant() } | Sort-Object -Unique)
    if ($names.Count -eq 0) { return $false }
    $procs = @(Get-Process -Name $names -ErrorAction SilentlyContinue)
    foreach ($p in $procs) { try { $p.Dispose() } catch {} }
    return ($procs.Count -gt 0)
}

function Start-BootAutoUpdateStageProcess {
    # No check (and so no process start or download) while a game is up.
    if (Test-AutoUpdateMustWait) { return }
    if (-not $script:PythonExe -or -not (Test-Path -LiteralPath $script:PythonExe)) {
        return
    }
    Stop-BootAutoUpdateCheck -KillProcess
    try {
        $backendArgs = Get-AbsoBackendArgs -CommandArgs @("update", "--auto", "--stage", "--json")
        $outFile = Join-Path ([System.IO.Path]::GetTempPath()) ("computa-autoupdate-$PID-$([guid]::NewGuid().ToString('N').Substring(0,8)).json")
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:PythonExe
        $psi.Arguments = ($backendArgs | ForEach-Object {
            if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
        }) -join ' '
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        $null = $proc.Start()
        # Drain stdout/stderr asynchronously to a file using a small non-blocking reader
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $script:AutoUpdateProcess = $proc
        $script:AutoUpdateOutputFile = $outFile
        $script:AutoUpdateStartedAt = [DateTime]::UtcNow

        $script:AutoUpdatePollTimer = New-Object System.Windows.Forms.Timer
        $script:AutoUpdatePollTimer.Interval = 500
        $script:AutoUpdatePollTimer.Tag = @{ StdoutTask = $stdoutTask; StderrTask = $stderrTask; OutFile = $outFile }
        $script:AutoUpdatePollTimer.Add_Tick({
            param($sender, $e)
            if ($script:AutoUpdateProcess -and $script:AutoUpdateProcess.HasExited) {
                try {
                    $meta = $sender.Tag
                    if ($meta -and $meta.StdoutTask) {
                        $null = $meta.StdoutTask.Wait(2000)
                        [System.IO.File]::WriteAllText($meta.OutFile, [string]$meta.StdoutTask.Result, (New-Object System.Text.UTF8Encoding($false)))
                    }
                } catch {}
                Complete-BootAutoUpdateStage
            }
            elseif ($script:AutoUpdateStartedAt -and (([DateTime]::UtcNow - $script:AutoUpdateStartedAt).TotalSeconds -ge 120)) {
                Complete-BootAutoUpdateStage
            }
        })
        $script:AutoUpdatePollTimer.Start()
    }
    catch {
        Write-TrayLog "AutoUpdate: failed to start background check: $($_.Exception.Message)" -Level "WARN"
        Stop-BootAutoUpdateCheck -KillProcess
    }
}

function Start-BootAutoUpdateDelay {
    param([int]$DelayMs = 8000)
    if ($script:AutoUpdateDelayTimer) {
        try { $script:AutoUpdateDelayTimer.Stop() } catch {}
        try { $script:AutoUpdateDelayTimer.Dispose() } catch {}
        $script:AutoUpdateDelayTimer = $null
    }
    $script:AutoUpdateDelayTimer = New-Object System.Windows.Forms.Timer
    $script:AutoUpdateDelayTimer.Interval = $DelayMs
    $script:AutoUpdateDelayTimer.Add_Tick({
        if ($script:AutoUpdateDelayTimer) {
            try { $script:AutoUpdateDelayTimer.Stop() } catch {}
            try { $script:AutoUpdateDelayTimer.Dispose() } catch {}
            $script:AutoUpdateDelayTimer = $null
        }
        Start-BootAutoUpdateStageProcess
    })
    $script:AutoUpdateDelayTimer.Start()
}

function Start-BootAutoUpdateCheck {
    if ($script:AutoUpdateCheckedThisProcess) { return }
    $script:AutoUpdateCheckedThisProcess = $true

    if ($script:TrayConfig -and $script:TrayConfig.ContainsKey("autoUpdate") -and $script:TrayConfig.autoUpdate -eq $false) {
        Write-TrayLog "AutoUpdate: disabled in tray-config.json"
        return
    }
    # Non-blocking 8-second post-startup delay so cold start stays fast and
    # post-boot network interfaces finish initializing before querying GitHub.
    Start-BootAutoUpdateDelay -DelayMs 8000
    # A tray left running for days still picks up new releases. The backend
    # limits how often this reaches GitHub.
    if (Test-TrayInstalledRuntime) {
        $script:AutoUpdateRepeatTimer = New-Object System.Windows.Forms.Timer
        $script:AutoUpdateRepeatTimer.Interval = 3600000
        $script:AutoUpdateRepeatTimer.Add_Tick({
            if (-not $script:AutoUpdateProcess) { Start-BootAutoUpdateStageProcess }
        })
        $script:AutoUpdateRepeatTimer.Start()
    }
}


