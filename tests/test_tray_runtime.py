"""Execute isolated tray functions with mocked processes, never the live tray."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

TRAY_SCRIPT = Path(__file__).resolve().parents[1] / "abso/tray/ABSO-Tray.ps1"
TRAY_CORE_MODULES = (
    TRAY_SCRIPT.with_name("ABSO-Catalog.ps1"),
    TRAY_SCRIPT.with_name("ABSO-Apply.ps1"),
    TRAY_SCRIPT.with_name("ABSO-Menu.ps1"),
    TRAY_SCRIPT.with_name("ABSO-Dialogs.ps1"),
    TRAY_SCRIPT.with_name("ABSO-SessionWatch.ps1"),
    TRAY_SCRIPT,
)
pytestmark = pytest.mark.skipif(sys.platform != "win32", reason="PowerShell 5.1 harness")


def _read_tray_core_bundle() -> str:
    return "\n\n".join(path.read_text(encoding="utf-8") for path in TRAY_CORE_MODULES)


def _run_functions(
    tmp_path: Path, names: list[str], body: str, *, module: Path = TRAY_SCRIPT,
) -> dict:
    selected = ", ".join("'" + name + "'" for name in names)
    source_paths = TRAY_CORE_MODULES if module == TRAY_SCRIPT else (module,)
    ps_paths = ", ".join("'" + str(path).replace("'", "''") + "'" for path in source_paths)
    startup_path = str(TRAY_SCRIPT.with_name("ABSO-StartupState.ps1")).replace("'", "''")
    harness = tmp_path / "tray-functions.ps1"
    harness.write_text(
        f"""
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
. '{startup_path}'
$selected = @({selected})
$definitions = @()
foreach ($sourcePath in @({ps_paths})) {{
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($sourcePath, [ref]$tokens, [ref]$errors)
    if ($errors.Count) {{ throw ($errors | Out-String) }}
    $found = $ast.FindAll({{ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $selected
    }}, $true)
    $definitions += $found
}}
if ($definitions.Count -ne $selected.Count) {{ throw "Missing harness functions: found $($definitions.Count), expected $($selected.Count)" }}
foreach ($definition in $definitions) {{ Invoke-Expression $definition.Extent.Text }}
function Write-TrayLog {{ param($Message, $Level) }}
{body}
""",
        encoding="utf-8-sig",
    )
    result = subprocess.run(
        ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(harness)],
        capture_output=True,
        text=True,
        check=True,
        timeout=20,
    )
    return json.loads(result.stdout)


def test_process_guard_never_boosts_idle_or_below_normal(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Get-TrayProcessPriorityRank", "Invoke-ProcessGuardTick"],
        """
$script:ProcessGuardNames = @('MockDiscord')
$script:ProcessGuardCeiling = [System.Diagnostics.ProcessPriorityClass]::Normal
$script:ProcessGuardDemotedPIDs = @{}
$script:ProcessGuardTimer = $null
$script:ProcessGuardIdleIntervalMs = 30000
$script:ProcessGuardActiveIntervalMs = 5000
$script:procs = @()
$processId = 100
foreach ($name in @('Idle', 'BelowNormal', 'Normal', 'AboveNormal', 'High', 'RealTime')) {
    $script:procs += [pscustomobject]@{
        Id = $processId++; ProcessName = $name
        PriorityClass = [System.Diagnostics.ProcessPriorityClass]::$name
    }
}
function Get-Process { param($Name, $ErrorAction) return $script:procs }
Invoke-ProcessGuardTick
$states = @{}
foreach ($proc in $script:procs) { $states[$proc.ProcessName] = $proc.PriorityClass.ToString() }
$states | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "Idle": "Idle",
        "BelowNormal": "BelowNormal",
        "Normal": "Normal",
        "AboveNormal": "Normal",
        "High": "Normal",
        "RealTime": "Normal",
    }


def test_rocket_league_literal_fallback_matches_catalog_grouping(tmp_path: Path) -> None:
    """A backend/cache outage still exposes the six correct, canonically bound lanes."""
    from abso.profiles.catalog import get_profile_manifest

    script = TRAY_SCRIPT.with_name("ABSO-Catalog.ps1").read_text(encoding="utf-8")
    fallback = "$script:FallbackProfiles = [ordered]@{" + script.split(
        "$script:FallbackProfiles = [ordered]@{", 1
    )[1].split("foreach ($fallbackProfile", 1)[0]
    result = _run_functions(
        tmp_path, [], fallback + "\n$script:FallbackProfiles | ConvertTo-Json -Depth 5 -Compress"
    )
    rows = [row for row in get_profile_manifest() if row["tray_group"] == "rocket-league"]
    assert len(rows) == 6
    for row in rows:
        actual = result[row["id"]]
        assert actual["Exes"] == row["executables"] == ["RocketLeague.exe"]
        assert actual["Name"] == row["display_name"]
        assert actual["Cat"] == row["tray_category"]
        assert actual["GameGroup"] == row["tray_group"]
        assert actual["GroupName"] == row["tray_group_name"]
        assert actual["Variant"] == row["tray_variant"]
        assert actual["Rank"] == row["tray_rank"]
        assert actual["SyncMode"] == row["sync_mode"]


@pytest.mark.parametrize("outcome", ["success", "failure", "invalid", "timeout", "shutdown"])
def test_catalog_refresh_is_single_flight_and_cleans_up(tmp_path: Path, outcome: str) -> None:
    result = _run_functions(
        tmp_path,
        [
            "Stop-BackgroundCatalogProcess",
            "Stop-BackgroundCatalogRefresh",
            "Start-BackgroundCatalogStage",
            "Complete-BackgroundCatalogIfReady",
            "Start-BackgroundCatalogRefresh",
        ],
        """
Add-Type @'
public class FakeCatalogProcess {
    public bool HasExited = false;
    public int ExitCode = 0;
    public int Handle = 42;
    public bool Disposed = false;
    public bool Killed = false;
    public void Kill() { Killed = true; HasExited = true; }
    public void Dispose() { Disposed = true; }
}
'@
$script:PythonExe = 'not-a-real-backend'
$script:ProjectRoot = $PSScriptRoot
$script:ProfileCatalogCacheFile = Join-Path $PSScriptRoot 'mock-cache.json'
$script:children = @()
$script:tempPaths = @()
$script:writes = 0
$script:adoptions = 0
$script:entries = $null
$script:aliases = $null
function Get-AbsoBackendArgs { param($CommandArgs) return $CommandArgs }
function Start-Process {
    param($FilePath, $ArgumentList, [switch]$NoNewWindow, [switch]$PassThru,
          $WorkingDirectory, $RedirectStandardOutput, $RedirectStandardError)
    if ($FilePath -ne 'not-a-real-backend') { throw 'Unexpected process request' }
    $child = New-Object FakeCatalogProcess
    $script:children += $child
    $script:tempPaths += $RedirectStandardOutput, $RedirectStandardError
    $payload = if ($ArgumentList[0] -eq 'profiles') {
        '{"success":true,"data":[{"id":"mock-profile"}]}'
    } else { '{"success":true,"data":{"old-profile":"mock-profile"}}' }
    [System.IO.File]::WriteAllText($RedirectStandardOutput, $payload)
    [System.IO.File]::WriteAllText($RedirectStandardError, '')
    return $child
}
function Write-ProfileCatalogCache {
    param($Entries, $Aliases, [switch]$ThrowOnFailure)
    $script:writes++
    $script:entries = $Entries
    $script:aliases = $Aliases
    return $true
}
function Set-RefreshedTrayCatalog { param($Entries, $Aliases) $script:adoptions++; return $false }
Start-BackgroundCatalogRefresh
Complete-BackgroundCatalogIfReady
$first = $script:children[0]
$timer = $script:BackgroundCatalogTimer
Start-BackgroundCatalogRefresh
Complete-BackgroundCatalogIfReady
$coalesced = $script:children.Count -eq 1 -and [object]::ReferenceEquals($timer, $script:BackgroundCatalogTimer)
if ('OUTCOME' -eq 'timeout') {
    $script:BackgroundCatalogStartedAt = [DateTime]::UtcNow.AddSeconds(-20)
    Complete-BackgroundCatalogIfReady
} elseif ('OUTCOME' -eq 'shutdown') {
    Stop-BackgroundCatalogRefresh
} else {
    $first.HasExited = $true
    if ('OUTCOME' -eq 'invalid') {
        [System.IO.File]::WriteAllText($script:BackgroundCatalogOutputFile, '{"success":true,"data":[{"id":""}]}')
    }
    Complete-BackgroundCatalogIfReady
    if ('OUTCOME' -ne 'invalid') {
        $second = $script:children[1]
        $second.HasExited = $true
        if ('OUTCOME' -eq 'failure') { $second.ExitCode = 9 }
        Complete-BackgroundCatalogIfReady
    }
}
$remainingPaths = @($script:tempPaths | Where-Object { Test-Path -LiteralPath $_ })
@{
    coalesced = $coalesced; writes = $script:writes
    adoptions = $script:adoptions
    entries = @($script:entries); aliases = $script:aliases
    cleaned = $null -eq $script:BackgroundCatalogProc -and $null -eq $script:BackgroundCatalogTimer
    disposed = @($script:children | Where-Object { -not $_.Disposed }).Count -eq 0
    killed = $first.Killed; remainingPaths = $remainingPaths.Count
} | ConvertTo-Json -Depth 5 -Compress
""".replace("OUTCOME", outcome),
    )
    assert result["coalesced"]
    assert result["cleaned"]
    assert result["disposed"]
    assert result["remainingPaths"] == 0
    assert result["writes"] == (1 if outcome == "success" else 0)
    assert result["adoptions"] == (1 if outcome == "success" else 0)
    assert result["killed"] == (outcome in {"timeout", "shutdown"})
    if outcome == "success":
        assert result["entries"] == [{"id": "mock-profile"}]
        assert result["aliases"] == {"old-profile": "mock-profile"}


@pytest.mark.parametrize("change", ["unchanged", "guidance", "policy", "removed"])
def test_fresh_catalog_replaces_loaded_metadata_without_applying(tmp_path: Path, change: str) -> None:
    result = _run_functions(
        tmp_path,
        ["Set-RefreshedTrayCatalog", "Get-TrayCatalogSessionPolicy", "Convert-CatalogEntriesToProfileMap"],
        """
function Format-TrayDisplayCopy { param($Text) return $Text }
function Normalize-TrayCategory { param($Category) return $Category }
function Stop-LaunchSweepRuntime { param([switch]$KillProcess) $script:sweepsStopped++ }
function Stop-CpuBalancerForGame { $script:governorsStopped++ }
function Clear-AbsoKeepAwake {}
function Reset-ActiveProfileVerificationState { $script:verificationResets++ }
function Update-MenuState { $script:menuUpdates++ }
function Update-TrayQuickPanelVerificationState { $script:panelUpdates++ }
function Apply-Profile { throw 'Refreshing metadata must not apply a profile' }
$entry = '{"id":"ow2","display_name":"OW2","tray_subtitle":"Old guidance","tray_description":"Old guidance","tray_category":"Shooters","tray_group":"ow2","tray_group_name":"Overwatch","executables":["Overwatch.exe"],"cpu_partition_policy":"full","launch_process_killset":{"always_safe":["OldOverlay.exe"]},"settings":{"ow2_config":{"vsync":false}}}' | ConvertFrom-Json
$script:FallbackProfiles = @{}
$script:Profiles = Convert-CatalogEntriesToProfileMap -Entries @($entry) -FallbackProfiles @{}
$script:activeProfile = 'ow2'
$script:ProfileAliases = @{ old = 'wrong-profile' }
$script:profileMenuItems = @([pscustomobject]@{ Tag = 'ow2'; Enabled = $true })
$script:notifyIcon = [pscustomobject]@{ ContextMenuStrip = $true }
$script:QuickPanelVisible = $true
$script:sweepsStopped = 0; $script:governorsStopped = 0; $script:verificationResets = 0
$script:menuUpdates = 0; $script:panelUpdates = 0
if ('CHANGE' -eq 'guidance') { $entry.tray_subtitle = 'In-game VSync ON' }
if ('CHANGE' -eq 'policy') { $entry.launch_process_killset.always_safe = @(); $entry.cpu_partition_policy = 'off' }
if ('CHANGE' -eq 'removed') { $entry.id = 'new-profile' }
$script:MutatingOperationInProgress = $true
$blocked = $false
try { Set-RefreshedTrayCatalog -Entries @($entry) -Aliases @{ old = 'ow2' } } catch { $blocked = $true }
$unchangedWhileBusy = $script:ProfileAliases.old -eq 'wrong-profile' -and $script:menuUpdates -eq 0
$script:MutatingOperationInProgress = $false
$menuChanged = Set-RefreshedTrayCatalog -Entries @($entry) -Aliases @{ old = 'ow2' }
$loaded = $script:Profiles[$entry.id]
@{ blocked = $blocked; unchangedWhileBusy = $unchangedWhileBusy; source = $script:ProfileCatalogLastSource
   active = $script:activeProfile; alias = $script:ProfileAliases.old; subtitle = $loaded.Sub
   policy = $loaded.CpuPartitionPolicy; killsetCount = $loaded.KillsetAlwaysSafe.Count
   containsSettingValues = $loaded.ContainsKey('settings'); menuChanged = $menuChanged
   rowEnabled = $script:profileMenuItems[0].Enabled; resets = $script:verificationResets
   sweepsStopped = $script:sweepsStopped; governorsStopped = $script:governorsStopped
   menuUpdates = $script:menuUpdates; panelUpdates = $script:panelUpdates } | ConvertTo-Json -Compress
""".replace("CHANGE", change),
    )
    assert result["blocked"] and result["unchangedWhileBusy"]
    assert result["source"] == "backend"
    assert result["active"] == "ow2"
    assert result["alias"] == "ow2"
    assert not result["containsSettingValues"]
    assert result["menuChanged"] is (change == "removed")
    assert result["rowEnabled"] is (change != "removed")
    assert result["resets"] == (0 if change == "unchanged" else 1)
    assert result["panelUpdates"] == (0 if change == "unchanged" else 1)
    assert result["menuUpdates"] == 1
    assert result["sweepsStopped"] == result["governorsStopped"] == (1 if change in {"policy", "removed"} else 0)
    if change == "guidance":
        assert result["subtitle"] == "In-game VSync ON"
    if change == "policy":
        assert result["policy"] == "off"
        assert result["killsetCount"] == 0


def test_manual_catalog_refresh_waits_for_backend_success(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Request-TrayCatalogRefresh", "Complete-BackgroundCatalogIfReady"],
        """
function Test-TrayMutationInProgress { param($RequestedAction) return $false }
function Start-BackgroundCatalogRefresh { $script:BackgroundCatalogTimer = $true }
function Stop-BackgroundCatalogRefresh { $script:BackgroundCatalogTimer = $null; $script:BackgroundCatalogProc = $null }
function Set-TrayLastAction { param($Message) $script:LastAction = $Message }
function Show-Notification { param($Title, $Message, $Type, $ActionName, $ActionColor) $script:notices += @{ type = $Type; message = $Message } }
function Update-MenuState {}
function Write-ProfileCatalogCache { param($Entries,$Aliases,[switch]$ThrowOnFailure) return $false }
function Set-RefreshedTrayCatalog { param($Entries,$Aliases) $script:adopted = $true; return $true }
$script:PythonExe = 'mock'; $script:notices = @(); $script:adopted = $false
Request-TrayCatalogRefresh
$earlyNotices = $script:notices.Count
$requestAction = $script:LastAction
$script:BackgroundCatalogStage = 'profile-aliases'
$script:BackgroundCatalogProc = [pscustomobject]@{ HasExited = $true; ExitCode = 0 }
$script:BackgroundCatalogEntries = @(@{ id = 'ow2' })
$script:BackgroundCatalogOutputFile = Join-Path $PSScriptRoot 'aliases.json'
$script:BackgroundCatalogErrorFile = Join-Path $PSScriptRoot 'aliases.err'
Set-Content $script:BackgroundCatalogOutputFile '{"success":true,"data":{}}'
Set-Content $script:BackgroundCatalogErrorFile ''
$script:MutatingOperationInProgress = $true
Complete-BackgroundCatalogIfReady
$blocked = -not $script:adopted -and $script:notices.Count -eq 0
$script:MutatingOperationInProgress = $false
Complete-BackgroundCatalogIfReady
$successAction = $script:LastAction
Request-TrayCatalogRefresh
$script:BackgroundCatalogProc = [pscustomobject]@{ HasExited = $true; ExitCode = 9 }
Complete-BackgroundCatalogIfReady
@{ earlyNotices = $earlyNotices; requestAction = $requestAction; blocked = $blocked
   adopted = $script:adopted; successAction = $successAction; notices = $script:notices
   pending = $script:ProfileCatalogRefreshRequested } | ConvertTo-Json -Depth 4 -Compress
""",
    )
    assert result["earlyNotices"] == 0
    assert result["requestAction"] == "Profile refresh requested; checking backend"
    assert result["blocked"] and result["adopted"]
    assert "Profiles refreshed from backend" in result["successAction"]
    assert "Restart tray" in result["successAction"]
    assert [notice["type"] for notice in result["notices"]] == ["Success", "Error"]
    assert "exit code 9" in result["notices"][1]["message"]
    assert not result["pending"]


def test_hidden_menu_never_starts_animation_timer(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Stop-TrayMenuPulseTimer", "Start-TrayMenuPulseTimer"],
        """
$script:notifyIcon = [pscustomobject]@{
    ContextMenuStrip = [pscustomobject]@{ Visible = $false }
}
Start-TrayMenuPulseTimer
$hiddenStopped = $null -eq $script:TrayMenuPulseTimer
$script:notifyIcon.ContextMenuStrip.Visible = $true
Start-TrayMenuPulseTimer
$visibleRunning = $script:TrayMenuPulseTimer.Enabled
Stop-TrayMenuPulseTimer
@{ hiddenStopped = $hiddenStopped; visibleRunning = $visibleRunning
   closedStopped = $null -eq $script:TrayMenuPulseTimer } | ConvertTo-Json -Compress
""",
    )
    assert result == {"hiddenStopped": True, "visibleRunning": True, "closedStopped": True}


def test_catalog_replace_failure_preserves_previous_cache(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Write-ProfileCatalogCache"],
        """
$script:ProfileCatalogCacheFile = Join-Path $PSScriptRoot 'existing-cache.json'
[System.IO.File]::WriteAllText($script:ProfileCatalogCacheFile, 'previous bytes')
function Read-ProfileCatalogCacheEntries { return @() }
function Read-ProfileAliasMapFromCache { return @{} }
$cacheLock = [System.IO.File]::Open($script:ProfileCatalogCacheFile,
    [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
$threw = $false
try {
    $null = Write-ProfileCatalogCache -Entries @(@{ id = 'new' }) -Aliases @{} -ThrowOnFailure
} catch { $threw = $true }
finally { $cacheLock.Dispose() }
@{ threw = $threw; bytes = [System.IO.File]::ReadAllText($script:ProfileCatalogCacheFile)
   tempCount = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.tmp').Count
} | ConvertTo-Json -Compress
""",
    )
    assert result == {"threw": True, "bytes": "previous bytes", "tempCount": 0}


def test_external_profile_changes_adopt_and_stop_old_session_policy(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Read-TrayBackendProfileState", "Sync-TrayBackendProfileState", "Invoke-LaunchSanitizerTick"],
        """
function Get-InstalledAppRoot { return $PSScriptRoot }
function Resolve-ProfileAlias { param($ProfileId) return $ProfileId }
function Get-TrayProfileDisplayName { param($ProfileId) return $ProfileId }
function Set-LastProfileState {
    param($Config, $Status, $ProfileId, $ProfileName, $Source, $Timestamp)
    $Config.lastProfileState = @{ status = $Status; id = $ProfileId }
    return $Config
}
function Set-TrayLastAction { param($Message) $script:lastAction = $Message }
function Set-IconState { param($State) $script:iconState = $State }
function Update-MenuState { $script:updates++ }
function Stop-LaunchSweepRuntime { param([switch]$KillProcess) $script:stops++ }
function Stop-CpuBalancerForGame { $script:governorStops++ }
function Clear-AbsoKeepAwake { $script:awake = $false }
function Reset-ActiveProfileVerificationState { $script:verifierResets++ }
function Start-LaunchSweepCliProcess { throw 'Must not launch a sweep with unreadable backend state' }
$script:AbsoBackendArgsPrefix = @()
$script:activeProfile = 'overlay-free'
$script:TrayConfig = @{}
$script:QuickPanelVisible = $false
$script:stops = 0; $script:governorStops = 0; $script:updates = 0; $script:verifierResets = 0
$script:awake = $true
$statePath = Join-Path $PSScriptRoot '.abso_state.json'
[System.IO.File]::WriteAllText($statePath,
    '{"current_profile":"capture","applied_at":"2026-09-06T12:00:00","reboot_pending":false}')
$adopted = Sync-TrayBackendProfileState
$afterAdopt = $script:activeProfile
$savedId = $script:TrayConfig.lastProfileState.id
$oldSessionStopped = $script:stops -eq 1 -and $script:governorStops -eq 1 -and -not $script:awake
$resetsBefore = $script:verifierResets
$null = Sync-TrayBackendProfileState
$unchangedStable = $script:stops -eq 1 -and $script:verifierResets -eq $resetsBefore
[System.IO.File]::WriteAllText($statePath, 'malformed')
$invalid = Sync-TrayBackendProfileState
Invoke-LaunchSanitizerTick
$invalidPaused = $script:BackendProfileStateUnavailable -and $script:iconState -eq 'Warning'
Remove-Item -LiteralPath $statePath
$restored = Sync-TrayBackendProfileState
@{ adopted = $adopted; afterAdopt = $afterAdopt; savedId = $savedId
   oldSessionStopped = $oldSessionStopped; unchangedStable = $unchangedStable
   invalid = $invalid; invalidPaused = $invalidPaused; restored = $restored
   activeAfterRestore = $script:activeProfile; savedStatus = $script:TrayConfig.lastProfileState.status
} | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "adopted": True,
        "afterAdopt": "capture",
        "savedId": "capture",
        "oldSessionStopped": True,
        "unchangedStable": True,
        "invalid": False,
        "invalidPaused": True,
        "restored": True,
        "activeAfterRestore": None,
        "savedStatus": "restored",
    }


@pytest.mark.parametrize("source_mode", [True, False])
def test_backend_state_paths_match_packaged_and_source_modes(tmp_path: Path, source_mode: bool) -> None:
    result = _run_functions(
        tmp_path,
        ["Read-TrayBackendProfileState"],
        """
function Get-InstalledAppRoot { return $PSScriptRoot }
$script:ProjectRoot = Join-Path $PSScriptRoot 'repo'
New-Item -ItemType Directory -Path $script:ProjectRoot | Out-Null
$script:AbsoBackendArgsPrefix = if (SOURCE_MODE) { @('-m', 'abso') } else { @() }
[System.IO.File]::WriteAllText((Join-Path $PSScriptRoot '.abso_state.json'),
    '{"current_profile":"installed","applied_at":"2026-09-06T12:00:00"}')
[System.IO.File]::WriteAllText((Join-Path $script:ProjectRoot '.abso_state.json'),
    '{"current_profile":"source-newer","applied_at":"2026-09-06T13:00:00"}')
Read-TrayBackendProfileState | ConvertTo-Json -Compress
""".replace("SOURCE_MODE", "$true" if source_mode else "$false"),
    )
    assert result["current_profile"] == ("source-newer" if source_mode else "installed")


@pytest.mark.parametrize("partition_policy,restraint", [("off", True), ("full", False)])
def test_session_features_work_for_game_without_process_killset(
    tmp_path: Path, partition_policy: str, restraint: bool,
) -> None:
    result = _run_functions(
        tmp_path,
        ["Invoke-LaunchSanitizerTick"],
        """
function Sync-TrayBackendProfileState { return $true }
function Test-LaunchSweepInFlight { return $false }
function Test-IsActiveProfileGameRunning { return $true }
function Test-CpuBalancerRunning { return $false }
function Get-ActiveProfileGamePid { return 123 }
function Set-AbsoKeepAwake { $script:awake = $true }
function Start-CpuBalancerForGame { param($ProfileId, $GamePid) $script:governorGame = $GamePid; return $true }
function Start-LaunchSweepCliProcess { throw 'Empty killset must not launch a backend process' }
function Invoke-GameModeWatch { param($ProfileId) $script:gameModeWatched = $ProfileId }
function Invoke-BackgroundLoadWatch { $script:loadWatched = $true }
$script:activeProfile = 'mock-game'
$script:Profiles = @{ 'mock-game' = @{ Exes = @('game.exe'); KillsetAlwaysSafe = @(); KillsetOptIn = @(); KeepAwakeWhileGaming = $true; CpuPartitionPolicy = 'PARTITION_POLICY' } }
$script:TrayConfig = @{ cpuBalancer = RESTRAINT }
$script:LaunchSanitizerTimer = [pscustomobject]@{ Interval = 30000 }
$script:LaunchSanitizerActiveIntervalMs = 10000
Invoke-LaunchSanitizerTick
@{ awake = $script:awake; governorGame = $script:governorGame
   gameAlive = $script:LaunchSanitizerGameWasAlive; interval = $script:LaunchSanitizerTimer.Interval
   gameModeWatched = $script:gameModeWatched; loadWatched = $script:loadWatched
} | ConvertTo-Json -Compress
""".replace("PARTITION_POLICY", partition_policy).replace("RESTRAINT", "$true" if restraint else "$false"),
    )
    assert result == {
        "awake": True,
        "governorGame": 123,
        "gameAlive": True,
        "interval": 10000,
        "gameModeWatched": "mock-game",
        "loadWatched": True,
    }


def test_backend_adoption_pauses_during_mutating_transaction(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Sync-TrayBackendProfileState"],
        """
$script:MutatingOperationInProgress = $true
$script:activeProfile = 'prior-profile'
function Read-TrayBackendProfileState { throw 'Intermediate state must not be read' }
function Stop-LaunchSweepRuntime { throw 'Mutation guard must not alter session runtime' }
@{ paused = -not (Sync-TrayBackendProfileState); profile = $script:activeProfile } | ConvertTo-Json -Compress
""",
    )
    assert result == {"paused": True, "profile": "prior-profile"}


@pytest.mark.parametrize("malformed_output", [False, True])
def test_failed_apply_invalidates_old_verification_and_refreshes_without_retry(
    tmp_path: Path, malformed_output: bool,
) -> None:
    result = _run_functions(
        tmp_path,
        [
            "Apply-Profile", "Refresh-TrayStateAfterFailedApply",
            "Reset-ActiveProfileVerificationState", "Invoke-JsonSafe",
        ],
        r"""
$script:activeProfile = 'overwatch2-gsync-hdr-capture'
$script:ActiveProfileVerificationStatus = 'active'
$script:ActiveProfileVerificationCheckedAt = 'old-check'
$script:Profiles = @{ 'slippi-melee-universal-hdr' = @{ Name = 'Slippi' } }
$script:PythonExe = 'mock-backend'
$script:ProjectRoot = $PSScriptRoot
$script:Colors = @{}
$script:backendStarts = 0; $script:verifierStops = 0
function Test-TrayMutationInProgress { param($RequestedAction) return $false }
function Sync-TrayBackendProfileState {
    if ($script:MutatingOperationInProgress) { throw 'Must wait for backend exit' }
    # Simulate saved-state adoption trying to replace the failure feedback.
    $script:LastAction = 'Profile state loaded: Overwatch'
    return $true
}
function Resolve-ProfileAlias { param($ProfileId) return $ProfileId }
function Test-NeedsNoSyncOsdReminder { param($FromProfileId, $ToProfileId) return $false }
function Get-TrayProfileObjectDisplayName { param($Profile, $Fallback) return 'Slippi' }
function Stop-ActiveProfileVerificationRuntime { param([switch]$KillProcess) $script:verifierStops++ }
function Set-IconState { param($State) }
function Set-TrayOperationTooltipText { param($Text) }
function Get-TrayProfileToastVisualArgs { param($ProfileId, $Profile) return @{} }
function Show-ProgressOverlay { param($Title, $StepText) }
function Update-ProgressOverlay { param($StepText) }
function Get-AbsoBackendArgs { param($CommandArgs) return $CommandArgs }
function Start-Process {
    param($FilePath, $ArgumentList, [switch]$NoNewWindow, [switch]$PassThru,
          $WorkingDirectory, $RedirectStandardOutput, $RedirectStandardError)
    $script:backendStarts++
    $script:cacheAtLaunch = $script:ActiveProfileVerificationStatus
    if ('MALFORMED' -eq 'yes') {
        Set-Content -LiteralPath $RedirectStandardOutput -Value 'not-json'
    } else {
        Set-Content -LiteralPath $RedirectStandardOutput -Value '{"success":false,"data":{"success":false,"error":"Baseline restore incomplete; recovery incomplete. Verify previous profile.","transaction":{"rollback_attempted":true,"rollback_performed":false}}}'
    }
    $mock = [pscustomobject]@{ HasExited = $true; Handle = 1; ExitCode = 1 }
    $mock | Add-Member ScriptMethod WaitForExit { $script:waited = $true }
    $mock | Add-Member ScriptMethod Dispose { $script:disposed = $true }
    return $mock
}
function Get-ApplyFailureMessage { param($Json, $FailedHandlers, $ExitCode) return "Not applied. $($Json.data.error)" }
function Close-ProgressOverlay {}
function Test-IsVrrPrerequisiteError { param($Message) return $false }
function Play-FailSound {}
function Get-ApplyFailureActionButtons { param($Message, $Json) return @() }
function Show-Notification {
    param($Title, $Message, $Type, $MetaText, $ActionButtons)
    $script:toast = $Message; $script:toastTarget = $MetaText
}
function Update-MenuState {}
function Complete-TrayMutatingChildProcess {
    param($Process, $OperationName)
    if (-not $script:MutatingOperationInProgress) { throw 'Guard released early' }
    return $true
}
function Start-ActiveProfileVerificationProcess {
    param([switch]$Silent, [switch]$PreserveLastAction)
    if ($script:MutatingOperationInProgress) { throw 'Verification overlapped mutation' }
    $script:verifiedProfile = $script:activeProfile
    $script:preserveFailure = [bool]$PreserveLastAction
}
Apply-Profile -ProfileId 'slippi-melee-universal-hdr'
@{
    status = $script:ActiveProfileVerificationStatus
    checkedAt = $script:ActiveProfileVerificationCheckedAt
    cacheAtLaunch = $script:cacheAtLaunch
    lastAction = $script:LastAction; toast = $script:toast; target = $script:toastTarget
    verifiedProfile = $script:verifiedProfile; preserveFailure = $script:preserveFailure
    backendStarts = $script:backendStarts; verifierStops = $script:verifierStops
    guard = $script:MutatingOperationInProgress; disposed = $script:disposed
} | ConvertTo-Json -Compress
""".replace("MALFORMED", "yes" if malformed_output else "no"),
    )
    assert result["status"] is None
    assert result["checkedAt"] is None
    assert result["cacheAtLaunch"] is None
    assert result["lastAction"] == result["toast"]
    assert result["target"] == "slippi-melee-universal-hdr"
    assert result["verifiedProfile"] == "overwatch2-gsync-hdr-capture"
    assert result["preserveFailure"] is True
    assert result["backendStarts"] == 1
    assert result["verifierStops"] == 2
    assert result["guard"] is False
    assert result["disposed"] is True
    assert ("malformed JSON" if malformed_output else "recovery incomplete") in result["toast"]


@pytest.mark.parametrize("status", ["active", "mismatch", "pending_apply", "pending_reboot"])
def test_post_failure_verifier_updates_status_without_replacing_failure(
    tmp_path: Path, status: str,
) -> None:
    result = _run_functions(
        tmp_path,
        ["Apply-ActiveProfileVerificationJson"],
        """
function Sync-TrayBackendProfileState { return $true }
$script:activeProfile = 'overwatch2-gsync-hdr-capture'
$script:LastAction = 'Not applied. Recovery incomplete: NVIDIA unavailable.'
$script:LastActionTime = 'failure-time'
$payload = '{"success":true,"data":{"reboot_pending":false,"verification":{"profile":"overwatch2-gsync-hdr-capture","status":"STATUS","mismatched_handlers":["AudioEngineHandler"],"checked_at":"new-check"}}}' | ConvertFrom-Json
Apply-ActiveProfileVerificationJson -Json $payload -Silent -PreserveLastAction
@{ status = $script:ActiveProfileVerificationStatus; action = $script:LastAction
   actionTime = $script:LastActionTime; checkedAt = $script:ActiveProfileVerificationCheckedAt
   mismatches = $script:ActiveProfileMismatchedHandlers } | ConvertTo-Json -Compress
""".replace("STATUS", status),
    )
    assert result == {
        "status": status,
        "action": "Not applied. Recovery incomplete: NVIDIA unavailable.",
        "actionTime": "failure-time",
        "checkedAt": "new-check",
        "mismatches": ["AudioEngineHandler"],
    }


@pytest.mark.parametrize("backend_state", ["unavailable", "no_active_profile"])
def test_failed_apply_refresh_stays_unverified_when_backend_state_is_unavailable(
    tmp_path: Path, backend_state: str,
) -> None:
    result = _run_functions(
        tmp_path,
        ["Refresh-TrayStateAfterFailedApply", "Reset-ActiveProfileVerificationState"],
        """
$script:activeProfile = 'previous-profile'
$script:ActiveProfileVerificationStatus = 'active'
$script:LastAction = 'Not applied. Restore failed.'
$script:LastActionTime = 'failure-time'
function Stop-ActiveProfileVerificationRuntime { param([switch]$KillProcess) }
function Sync-TrayBackendProfileState {
    if ('BACKEND_STATE' -eq 'unavailable') { return $false }
    $script:activeProfile = $null
    $script:LastAction = 'Backend reports no active profile'
    return $true
}
function Start-ActiveProfileVerificationProcess { throw 'No usable active profile to verify' }
function Update-MenuState {}
Refresh-TrayStateAfterFailedApply
@{ status = $script:ActiveProfileVerificationStatus; action = $script:LastAction
   actionTime = $script:LastActionTime; profile = $script:activeProfile } | ConvertTo-Json -Compress
""".replace("BACKEND_STATE", backend_state),
    )
    assert result == {
        "status": None,
        "action": "Not applied. Restore failed.",
        "actionTime": "failure-time",
        "profile": "previous-profile" if backend_state == "unavailable" else None,
    }


def test_menu_animation_hooks_and_catalog_poll_have_no_waits() -> None:
    script = _read_tray_core_bundle()
    menu_setup = script.split("$menu = New-Object TileMenuStrip", 1)[1]
    opened = menu_setup.split("$menu.Add_Opened({", 1)[1].split("})", 1)[0]
    assert "Start-TrayMenuPulseTimer" in opened
    assert "Start-TrayLoadCueWatch" in opened
    assert "$menu.Add_Closed({ Stop-TrayMenuPulseTimer; Stop-TrayLoadCueWatch })" in menu_setup
    ready = menu_setup.split("$script:notifyIcon.ContextMenuStrip = $menu", 1)[1]
    assert "Start-TrayMenuPulseTimer" not in ready
    catalog_poll = script.split("function Start-BackgroundCatalogStage", 1)[1].split(
        "function Initialize-ProfilesFromCliCatalog", 1
    )[0]
    assert "WaitForExit" not in catalog_poll
    assert "Start-Sleep" not in catalog_poll
    assert "Invoke-CliCatalogRefresh" not in catalog_poll


@pytest.mark.parametrize("satisfied,current_label", [(True, "Enabled + Boost"), (False, "Disabled"), (None, "unknown")])
def test_manual_settings_verification_lifecycle(
    tmp_path: Path, satisfied: bool | None, current_label: str,
) -> None:
    step = {
        "key": "reflex_mode", "label": "NVIDIA Reflex (in-game)",
        "current_label": current_label, "expected_label": "Enabled + Boost", "satisfied": satisfied,
    }
    result = _run_functions(
        tmp_path,
        ["Reset-ActiveProfileVerificationState", "Apply-ActiveProfileVerificationJson",
         "Get-ActiveProfileManualStepText", "Set-ActiveProfileVerificationSeedFromApplyData",
         "Set-ActiveProfileVerificationUnavailableAction"],
        """
function Sync-TrayBackendProfileState { return $true }
function Normalize-TrayLastActionMessage { param($Message) return $Message }
function Get-TrayProfileDisplayName { param($ProfileId) return 'Overwatch 2' }
function Set-TrayLastAction { param($Message) $script:LastAction = $Message }
$script:activeProfile = 'overwatch2-gsync-hdr-capture'
$script:LastAction = ''
$step = 'STEP_JSON' | ConvertFrom-Json
$payload = [pscustomobject]@{ success = $true; data = [pscustomobject]@{
    reboot_pending = $false; verification = [pscustomobject]@{
        profile = $script:activeProfile; status = 'active'; manual_steps = @($step)
        checked_at = (Get-Date).ToString('o')
    }
} }
Apply-ActiveProfileVerificationJson -Json $payload -Silent
$first = @{ text = Get-ActiveProfileManualStepText; status = $script:ActiveProfileVerificationStatus; action = $script:LastAction }
$payload.data.verification.manual_steps = @()
Apply-ActiveProfileVerificationJson -Json $payload -Silent
$cleared = Get-ActiveProfileManualStepText
$clearedAction = $script:LastAction
Set-ActiveProfileVerificationSeedFromApplyData -Data ([pscustomobject]@{ manual_steps = @($step) })
$seeded = Get-ActiveProfileManualStepText
$script:LastAction = 'Check in-game settings: Old profile instruction'
$payload.data.verification.profile = 'slippi-melee-universal-hdr'
$payload.data.verification.manual_steps = @($step)
Apply-ActiveProfileVerificationJson -Json $payload -Silent
$crossProfileCleared = $script:ActiveProfileManualSteps.Count -eq 0 -and $null -eq $script:ActiveProfileVerificationStatus
@{ first = $first; cleared = $cleared; clearedAction = $clearedAction; seeded = $seeded; crossProfileCleared = $crossProfileCleared; crossProfileAction = $script:LastAction } | ConvertTo-Json -Depth 5 -Compress
""".replace("STEP_JSON", json.dumps(step)),
    )
    assert result["first"]["status"] == "active"
    if satisfied:
        assert result["first"]["text"] is None
        assert result["seeded"] is None
    else:
        text = result["first"]["text"]
        assert ("not confirmed" if satisfied is None else "Disabled") in text
        assert "expected Enabled + Boost" in text
        assert result["first"]["action"].startswith("Check in-game settings:")
        assert result["seeded"] == text
    assert result["cleared"] is None
    assert result["clearedAction"] == "Verified active: Overwatch 2"
    assert result["crossProfileCleared"] is True
    assert result["crossProfileAction"] == "Verification not current: profile changed"


@pytest.mark.parametrize("stale", [False, True])
def test_manual_only_active_selection_never_requests_apply(tmp_path: Path, stale: bool) -> None:
    result = _run_functions(
        tmp_path,
        ["Complete-SameActiveProfileSelectionIfHandled", "Get-ActiveProfileManualStepText",
         "Get-ActiveProfilePendingApplyText", "Test-ActiveProfileVerificationStale"],
        """
$script:activeProfile = 'overwatch2-gsync-hdr-capture'
$script:ActiveProfileVerificationStatus = 'active'
$script:ActiveProfileVerificationCheckedAt = [DateTimeOffset]::UtcNow.AddSeconds(AGE).ToString('o')
$script:ActiveProfileManualSteps = @([pscustomobject]@{ key = 'reflex_mode'; label = 'NVIDIA Reflex'; current_label = 'Disabled'; expected_label = 'Enabled + Boost'; satisfied = $false })
function Get-TrayProfileToastVisualArgs { param($ProfileId, $Profile) return @{} }
function Get-TrayProfileObjectDisplayName { param($Profile, $Fallback) return 'Overwatch 2' }
function Get-ActiveProfileRebootPendingText { return $null }
function Apply-PendingProfileFixes { throw 'Manual setting must never trigger writes' }
function Refresh-ActiveProfileVerificationState { param([switch]$Silent) $script:refreshed = $true }
function Start-ActiveProfileVerificationTimer { param($DelayMilliseconds) $script:scheduled = $true }
function Show-Notification { param($Title, $Message, $Type, $MetaText) $script:notice = $Message }
function Set-IconState { param($State) }
function Update-MenuState {}
$handled = Complete-SameActiveProfileSelectionIfHandled -ProfileId $script:activeProfile -Profile @{}
@{ handled = $handled; notice = $script:notice; refreshed = [bool]$script:refreshed; scheduled = [bool]$script:scheduled } | ConvertTo-Json -Compress
""".replace("AGE", "-120" if stale else "0"),
    )
    assert result["handled"] is True  # Apply-Profile returns before reapply.
    assert result["refreshed"] is stale
    if stale:
        assert "Verifying current profile" in result["notice"]
    else:
        assert "Check in-game settings" in result["notice"]
        assert "Disabled; expected Enabled + Boost" in result["notice"]


def test_manual_guidance_distinguishes_game_settings_from_app_setup(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Get-ActiveProfileManualStepText"],
        """
$script:activeProfile = 'ow2'
$game = [pscustomobject]@{ key = 'reflex_mode'; label = 'Reflex'; current = 'Disabled'; expected = 'Enabled + Boost'; satisfied = $false; instruction = 'Open Options > Video > General > NVIDIA Reflex.' }
$binding = [pscustomobject]@{ key = 'applications'; label = 'NVIDIA app binding'; current = 'missing'; expected = 'Overwatch.exe'; satisfied = $true }
$script:ActiveProfileManualSteps = @($game, $binding)
$gameOnly = Get-ActiveProfileManualStepText
$binding.satisfied = 'true' # A non-boolean value must not hide a manual step.
$mixed = Get-ActiveProfileManualStepText
$game.satisfied = $true
$appOnly = Get-ActiveProfileManualStepText
@{ gameOnly = $gameOnly; mixed = $mixed; appOnly = $appOnly } | ConvertTo-Json -Compress
""",
    )
    assert result["gameOnly"].startswith("Check in-game settings:")
    assert "Open Options > Video > General > NVIDIA Reflex." in result["gameOnly"]
    assert "Disabled; expected Enabled + Boost" in result["gameOnly"]
    assert result["mixed"].startswith("Check manual settings:")
    assert "NVIDIA app binding: missing; expected Overwatch.exe" in result["mixed"]
    assert result["appOnly"] == "Check manual settings: NVIDIA app binding: missing; expected Overwatch.exe"


def test_menu_open_verification_is_stale_only_coalesced_and_throttled(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Request-ActiveProfileVerificationIfStale", "Test-ActiveProfileVerificationStale"],
        """
$script:activeProfile = 'ow2'
$script:starts = 0
function Test-ActiveProfileVerificationInFlight { return [bool]$script:inFlight }
function Start-ActiveProfileVerificationTimer { param($DelayMilliseconds) $script:starts++; $script:ActiveProfileVerifyTimer = $true }
$script:ActiveProfileVerificationCheckedAt = [DateTimeOffset]::UtcNow.ToString('o')
$fresh = Request-ActiveProfileVerificationIfStale
$script:ActiveProfileVerificationCheckedAt = [DateTimeOffset]::UtcNow.AddSeconds(-60).ToString('o')
$old = Request-ActiveProfileVerificationIfStale
$coalesced = Request-ActiveProfileVerificationIfStale
$script:ActiveProfileVerifyTimer = $null
$cooldown = Request-ActiveProfileVerificationIfStale
$script:ActiveProfileVerifyLastRequestedAt = [DateTimeOffset]::UtcNow.AddSeconds(-31)
$script:inFlight = $true
$running = Request-ActiveProfileVerificationIfStale
$script:inFlight = $false
$script:MutatingOperationInProgress = $true
$mutating = Request-ActiveProfileVerificationIfStale
$script:MutatingOperationInProgress = $false
$nextOpen = Request-ActiveProfileVerificationIfStale
@{ fresh = $fresh; old = $old; coalesced = $coalesced; cooldown = $cooldown; running = $running; mutating = $mutating; nextOpen = $nextOpen; starts = $script:starts } | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "fresh": False, "old": True, "coalesced": False, "cooldown": False,
        "running": False, "mutating": False, "nextOpen": True, "starts": 2,
    }


def test_quick_panel_verification_refresh_only_renders_changed_visible_state(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Update-TrayQuickPanelVerificationState"],
        """
$script:activeProfile = 'ow2'; $script:TrayConfig = @{}; $script:updates = 0
$script:manual = 'Reflex: Disabled; expected Enabled + Boost'
function Get-ActiveProfilePendingApplyText { return $null }
function Get-ActiveProfileRebootPendingText { return $null }
function Get-ActiveProfileVerificationInProgressText { return $null }
function Get-ActiveProfileManualStepText { return $script:manual }
function Get-QuickPanelEmptyStatus { return @{ Message = ''; ProfileId = '' } }
function Update-QuickPanel { param($Favorites, $Profiles, $ActiveProfile, $ActivePendingApplyText, $ActiveWindowsRestartText, $ActiveVerificationText, $ActiveManualStepText, $EmptyMessage, $EmptyProfileId, $OnApply) $script:updates++; $script:lastManual = $ActiveManualStepText }
function Start-ActiveProfileVerificationProcess { throw 'Rendering must not launch verification' }
Update-TrayQuickPanelVerificationState
$hiddenUpdates = $script:updates
$script:QuickPanelVisible = $true
Update-TrayQuickPanelVerificationState
Update-TrayQuickPanelVerificationState
$unchangedUpdates = $script:updates
$script:manual = $null
Update-TrayQuickPanelVerificationState
# An explicit panel reopen displayed CHECK. The next identical clean result
# must repaint even though it matches the previous verifier completion.
$script:QuickPanelVerificationRenderKey = @('ow2', '', '', 'Checking profile state', '') | ConvertTo-Json -Compress
Update-TrayQuickPanelVerificationState
@{ hiddenUpdates = $hiddenUpdates; unchangedUpdates = $unchangedUpdates; total = $script:updates; lastManual = $script:lastManual } | ConvertTo-Json -Compress
""",
    )
    assert result == {"hiddenUpdates": 0, "unchangedUpdates": 1, "total": 3, "lastManual": None}


def test_quick_panel_manual_guidance_is_distinct_from_automatic_fix(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Get-QuickPanelCardChipText", "Get-QuickPanelCardTooltipText"],
        """
function Format-QuickPanelDisplayCopy { param($Text) return $Text }
function Format-QuickPanelUserFacingText { param($Text) return $Text }
$text = Get-QuickPanelCardTooltipText -Kind active -ProfileId ow2 -ActiveManualStepText 'Check in-game settings: Reflex: not confirmed; expected Enabled + Boost'
@{ chip = Get-QuickPanelCardChipText -Kind active -ManualSteps $true; tooltip = $text } | ConvertTo-Json -Compress
""",
        module=TRAY_SCRIPT.with_name("ABSO-QuickPanel.ps1"),
    )
    assert result["chip"] == "MANUAL"
    assert "Check in-game settings: Reflex: not confirmed" in result["tooltip"]
    assert "without changing manual settings" in result["tooltip"]
    assert "Click applies pending profile fixes" not in result["tooltip"]


def test_quick_panel_active_card_has_no_chip_and_pulsed_controls_are_buffered(tmp_path: Path) -> None:
    """The header chip already says ACTIVE; buffered controls cannot drop out mid-paint."""
    result = _run_functions(
        tmp_path,
        ["Get-QuickPanelCardChipText", "Enable-QuickPanelDoubleBuffer"],
        """
$panel = New-Object System.Windows.Forms.Panel
$getStyle = [System.Windows.Forms.Control].GetMethod('GetStyle', [System.Reflection.BindingFlags]'Instance, NonPublic')
$buffered = [System.Windows.Forms.ControlStyles]::OptimizedDoubleBuffer
$before = $getStyle.Invoke($panel, @($buffered))
Enable-QuickPanelDoubleBuffer -Control $panel
@{
    active = Get-QuickPanelCardChipText -Kind active
    fix = Get-QuickPanelCardChipText -Kind active -PendingApply $true
    before = $before
    after = $getStyle.Invoke($panel, @($buffered))
} | ConvertTo-Json -Compress
""",
        module=TRAY_SCRIPT.with_name("ABSO-QuickPanel.ps1"),
    )
    assert result == {"active": "", "fix": "FIX", "before": False, "after": True}


def test_game_mode_watch_repairs_once_per_change_and_spaces_repairs_apart(tmp_path: Path) -> None:
    """A recording tool switching Game Mode off gets one repair, not one per tick."""
    result = _run_functions(
        tmp_path,
        ["Invoke-GameModeWatch"],
        """
$script:starts = New-Object System.Collections.ArrayList
$script:logs = New-Object System.Collections.ArrayList
function Write-TrayLog { param($Message, $Level) $null = $script:logs.Add("$Message") }
function Get-WindowsGameModeEnabled { return $script:gameMode }
function Start-GameModeRepairCliProcess { param($ProfileId) $null = $script:starts.Add($ProfileId) }
function Complete-GameModeRepair { throw 'No repair process exists in this test' }
$script:GameModeRepairProc = $null
$script:GameModeWatchHandledKey = $null
$script:GameModeWatchNextRepairAt = [DateTime]::MinValue
$script:GameModeRepairCooldownMs = 600000
$steps = [ordered]@{}

$script:gameMode = $true
Invoke-GameModeWatch -ProfileId 'game'; Invoke-GameModeWatch -ProfileId 'game'
$steps.on = $script:starts.Count

$script:gameMode = $false
1..3 | ForEach-Object { Invoke-GameModeWatch -ProfileId 'game' }
$steps.switchedOff = $script:starts.Count

# The backend changed nothing (the profile wants it off): never ask again.
$script:GameModeWatchNextRepairAt = [DateTime]::MinValue
Invoke-GameModeWatch -ProfileId 'game'
$steps.stillOffAfterRepair = $script:starts.Count

$script:gameMode = $true
Invoke-GameModeWatch -ProfileId 'game'
$steps.loggedBackOn = [bool](@($script:logs) -match 'reads on again')

# Switched off again straight away: wait out the gap between repairs.
$script:GameModeWatchNextRepairAt = [DateTime]::UtcNow.AddMinutes(5)
$script:gameMode = $false
Invoke-GameModeWatch -ProfileId 'game'
$steps.insideGap = $script:starts.Count
$script:GameModeWatchNextRepairAt = [DateTime]::MinValue
Invoke-GameModeWatch -ProfileId 'game'
$steps.afterGap = $script:starts.Count
$steps.gapRestarted = $script:GameModeWatchNextRepairAt -gt [DateTime]::UtcNow.AddMinutes(9)

# A different profile may want something else, so it is asked about once.
$script:GameModeWatchNextRepairAt = [DateTime]::MinValue
Invoke-GameModeWatch -ProfileId 'other'
$steps.otherProfile = @($script:starts)[-1]

# No stored value is the Windows default, which is on.
$script:GameModeWatchNextRepairAt = [DateTime]::MinValue
$script:gameMode = $null
Invoke-GameModeWatch -ProfileId 'other'
$steps.total = $script:starts.Count
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "on": 0,
        "switchedOff": 1,
        "stillOffAfterRepair": 1,
        "loggedBackOn": True,
        "insideGap": 1,
        "afterGap": 2,
        "gapRestarted": True,
        "otherProfile": "other",
        "total": 3,
    }


def test_game_mode_watch_pauses_with_the_tick_during_a_profile_change(tmp_path: Path) -> None:
    """An apply or restore owns Game Mode while it runs; the watch must wait."""
    result = _run_functions(
        tmp_path,
        ["Sync-TrayBackendProfileState", "Invoke-LaunchSanitizerTick"],
        """
$script:MutatingOperationInProgress = $true
$script:activeProfile = 'game'
$script:watched = 0
function Invoke-GameModeWatch { param($ProfileId) $script:watched++ }
Invoke-LaunchSanitizerTick
@{ watched = $script:watched } | ConvertTo-Json -Compress
""",
    )
    assert result == {"watched": 0}


def test_game_mode_watch_failure_does_not_escape_into_the_sanitizer_tick(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        ["Invoke-GameModeWatch"],
        """
$script:logs = New-Object System.Collections.ArrayList
function Write-TrayLog { param($Message, $Level) $null = $script:logs.Add("$Level $Message") }
function Get-WindowsGameModeEnabled { throw 'registry unavailable' }
$script:GameModeRepairProc = $null
Invoke-GameModeWatch -ProfileId 'game'
@{ logs = @($script:logs) } | ConvertTo-Json -Compress
""",
    )
    assert result == {"logs": ["WARN GameModeWatch error: registry unavailable"]}


@pytest.mark.parametrize(
    "stdout,expected_log",
    [
        (
            '{"success": true, "data": {"profile": "game", "changed": true, "error": null}}',
            " GameModeWatch: backend switched Game Mode back on for 'game'",
        ),
        (
            '{"success": true, "data": {"profile": "game", "changed": false,'
            ' "detail": "Game Mode: already disabled", "error": null}}',
            " GameModeWatch: backend changed nothing (Game Mode: already disabled)",
        ),
        (
            '{"success": false, "data": {"profile": "game", "changed": false,'
            ' "error": "Game Mode: access denied"}}',
            "WARN GameModeWatch: repair failed: Game Mode: access denied",
        ),
        ("", "WARN GameModeWatch: repair returned no result"),
    ],
)
def test_game_mode_repair_result_is_logged_and_its_files_removed(
    tmp_path: Path, stdout: str, expected_log: str
) -> None:
    """The backend wraps results in {success, data}; the log must read inside it."""
    (tmp_path / "repair.out").write_text(stdout, encoding="utf-8")
    (tmp_path / "repair.out.err").write_text("", encoding="utf-8")
    result = _run_functions(
        tmp_path,
        ["Invoke-JsonSafe", "Complete-GameModeRepair"],
        """
$script:logs = New-Object System.Collections.ArrayList
function Write-TrayLog { param($Message, $Level) $null = $script:logs.Add("$Level $Message") }
$proc = [pscustomobject]@{ HasExited = $true }
$proc | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $script:disposed = $true }
$script:GameModeRepairProc = $proc
$script:GameModeRepairOutputFile = Join-Path $PSScriptRoot 'repair.out'
Complete-GameModeRepair
@{ log = @($script:logs)[-1]; disposed = [bool]$script:disposed
   cleared = ($null -eq $script:GameModeRepairProc) -and ($null -eq $script:GameModeRepairOutputFile)
   leftovers = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter 'repair.out*').Count
} | ConvertTo-Json -Compress
""",
    )
    assert result == {"log": expected_log, "disposed": True, "cleared": True, "leftovers": 0}


def test_game_mode_repair_runs_the_narrow_backend_command_and_reads_it_back(tmp_path: Path) -> None:
    """Start and completion against a real child process (a stand-in for the backend)."""
    result = _run_functions(
        tmp_path,
        ["Invoke-JsonSafe", "Start-GameModeRepairCliProcess", "Complete-GameModeRepair"],
        """
$script:logs = New-Object System.Collections.ArrayList
function Write-TrayLog { param($Message, $Level) $null = $script:logs.Add("$Message") }
function Get-AbsoBackendArgs {
    param($CommandArgs)
    $script:commandArgs = $CommandArgs
    return @('/c', 'echo', '{"success":true,"data":{"profile":"game","changed":true}}')
}
$script:PythonExe = $env:ComSpec
$script:ProjectRoot = $PSScriptRoot
$script:GameModeRepairProc = $null
Start-GameModeRepairCliProcess -ProfileId 'game'
$outputFile = $script:GameModeRepairOutputFile
$null = $script:GameModeRepairProc.WaitForExit(10000)
Complete-GameModeRepair
@{ commandArgs = @($script:commandArgs); log = @($script:logs)[-1]
   cleaned = -not (Test-Path -LiteralPath $outputFile) -and -not (Test-Path -LiteralPath "$outputFile.err")
} | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "commandArgs": ["repair-game-mode", "game", "--json"],
        "log": "GameModeWatch: backend switched Game Mode back on for 'game'",
        "cleaned": True,
    }


def test_game_mode_watch_stays_off_the_verification_paths() -> None:
    """The watch may read one registry value and call one narrow command.

    Unattended profile verification reads display and driver state, which the
    tray startup path deliberately avoids.
    """
    script = TRAY_SCRIPT.with_name("ABSO-SessionWatch.ps1").read_text(encoding="utf-8")
    section = script.split("function Get-WindowsGameModeEnabled", 1)[1].split(
        "function Invoke-LaunchSanitizerTick", 1
    )[0]

    assert "[Microsoft.Win32.Registry]::GetValue(" in section
    assert '"AutoGameModeEnabled"' in section
    for forbidden in ("--verify", "apply-pending", "Start-ActiveProfileVerificationProcess",
                      "Apply-PendingProfileFixes", "Get-ItemProperty"):
        assert forbidden not in section, forbidden


def test_recent_menu_section_follows_profiles_applied_after_startup(tmp_path: Path) -> None:
    """The RECENT section was built once at startup and then never changed.

    A profile applied later was saved to the recent list but did not show in
    the menu until the tray restarted. The section is now rebuilt in place,
    above the separator that opens the PROFILES section.
    """
    result = _run_functions(
        tmp_path,
        ["Get-TrayRecentMenuProfileIds", "Update-TrayRecentMenuSection"],
        """
Add-Type -AssemblyName System.Drawing
$script:imagesBuilt = 0
function Get-GameGroup { param($ProfileId) return ($ProfileId -split '-')[0] }
function Get-TraySectionHeaderTint { param($Section) return [System.Drawing.Color]::White }
function Get-TraySectionHeaderSummaryChips { param($ItemCount, $ItemSingular, $ItemPlural, $GameCount) return "$ItemCount rows / $GameCount games" }
function Set-TraySectionHeaderVisualState { param($Item, $ChipText) $Item.ToolTipText = $ChipText }
function Get-TrayProfileObjectDisplayName { param($Profile, $Fallback) return $Profile.Name }
function New-TrayProfileMenuImage { param($ProfileId, $IsActive, $ShowSyncBadge) $script:imagesBuilt++; return $null }
function Get-TrayProfileMenuAccent { param($ProfileId, $Profile) return [System.Drawing.Color]::Gray }
function Dim-Color { param($Color, $Alpha) return $Color }
function Set-TrayProfileMenuItemMetadata {
    param($Item, $ProfileId, $Profile, $ExtraChipText)
    $Item.AccessibleDescription = "$ExtraChipText active=$($ProfileId -eq $script:activeProfile)"
}
$script:faces = @()
function Set-TrayMenuTileFace {
    param($Item, $ProfileId, [switch]$ShowVariant)
    $script:faces += "$ProfileId variant=$ShowVariant checked=$($Item.Checked)"
}
function Register-TrayProfileHoverPreview { param($Item, $ProfileId) }
function Set-MenuItemImageSafe { param($Item, $NewImage) }
function Apply-Profile { param($ProfileId) }
$script:Colors = @{ Background = [System.Drawing.Color]::Black }
$script:FontSectionHeader = New-Object System.Drawing.Font('Segoe UI', 9)
$script:FontMenuRow = New-Object System.Drawing.Font('Segoe UI', 10)
$script:Profiles = [ordered]@{}
foreach ($id in 'ow-a', 'slippi-a', 'slippi-b', 'rivals-a', 'fav-a') { $script:Profiles[$id] = @{ Name = "name:$id" } }
$script:TrayConfig = @{
    favorites = @('fav-a')
    recentProfiles = @(@{ id = 'ow-a' }, @{ id = 'fav-a' }, @{ id = 'not-in-catalog' },
                       @{ id = 'slippi-a' }, @{ id = 'slippi-b' }, @{ id = 'rivals-a' })
}
$script:activeProfile = 'ow-a'

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$anchor = New-Object System.Windows.Forms.ToolStripSeparator
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripMenuItem 'ABOVE'))
$null = $menu.Items.Add($anchor)
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripMenuItem 'PROFILES'))
$script:RecentMenuSectionMenu = $menu
$script:RecentMenuSectionAnchor = $anchor
$script:RecentMenuSectionItems = @()
$script:RecentMenuSectionKey = $null
function Get-MenuLayout {
    (@($menu.Items) | ForEach-Object { if ($_ -is [System.Windows.Forms.ToolStripSeparator]) { '---' } else { $_.Text } }) -join ' > '
}
$steps = [ordered]@{}

Update-TrayRecentMenuSection
$steps.atStartup = Get-MenuLayout
$steps.squareFaces = $script:faces -join ' | '
$steps.headerChip = $menu.Items[1].ToolTipText
$firstRow = $menu.Items[2]

# Nothing changed: the rows are left alone, not rebuilt on every state update.
Update-TrayRecentMenuSection
$steps.untouchedWhenUnchanged = [object]::ReferenceEquals($firstRow, $menu.Items[2]) -and $script:imagesBuilt -eq 3

# A profile is applied after startup: it leads the saved list and is active.
$script:TrayConfig.recentProfiles = @(@{ id = 'rivals-a' }) + $script:TrayConfig.recentProfiles
$script:activeProfile = 'rivals-a'
Update-TrayRecentMenuSection
$steps.afterApply = Get-MenuLayout
$steps.newRowMarkedActive = $menu.Items[2].AccessibleDescription
$steps.oldRowRemoved = -not $menu.Items.Contains($firstRow)

# The active profile changes with the same list (an apply from the CLI).
$script:activeProfile = 'ow-a'
Update-TrayRecentMenuSection
$steps.activeMarkerMoved = "$($menu.Items[2].AccessibleDescription) | $($menu.Items[3].AccessibleDescription)"

$script:TrayConfig.recentProfiles = @()
Update-TrayRecentMenuSection
$steps.whenEmpty = Get-MenuLayout
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "atStartup": "ABOVE > RECENT > name:ow-a > name:slippi-a > name:slippi-b > --- > PROFILES",
        # Each recent is a square: the active one is checked, and all show their variant.
        "squareFaces": (
            "ow-a variant=True checked=True | slippi-a variant=True checked=False | "
            "slippi-b variant=True checked=False"
        ),
        "headerChip": "3 rows / 2 games",
        "untouchedWhenUnchanged": True,
        "afterApply": "ABOVE > RECENT > name:rivals-a > name:ow-a > name:slippi-a > --- > PROFILES",
        "newRowMarkedActive": "RECENT active=True",
        "oldRowRemoved": True,
        "activeMarkerMoved": "RECENT active=False | RECENT active=True",
        "whenEmpty": "ABOVE > --- > PROFILES",
    }


def test_settings_themed_controls_keep_the_stock_controls_contract(tmp_path: Path) -> None:
    """The themed settings controls replace stock ones without changing how they are read.

    Show-SettingsPanel reads Checked, Value, SelectedIndex and subscribes to
    ValueChanged. The themed slider must clamp like TrackBar and raise
    ValueChanged only on a real change, and a machine where the themed types do
    not compile must still get a working stock control.
    """
    settings = TRAY_SCRIPT.with_name("ABSO-Settings.ps1")
    result = _run_functions(
        tmp_path,
        ["New-SettingsThemedControl"],
        """
$source = [System.IO.File]::ReadAllText('SETTINGS_PATH')
$block = [regex]::Match($source, '(?s)-TypeDefinition @"\\r?\\n(using System;\\r?\\nusing System\\.Drawing;.*?)\\r?\\n"@')
if (-not $block.Success) { throw 'themed control source not found' }
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $block.Groups[1].Value

$slider = New-SettingsThemedControl -TypeName 'ComputaSlider' -FallbackTypeName 'System.Windows.Forms.TrackBar'
$script:changes = 0
$slider.Add_ValueChanged({ $script:changes++ })
$slider.Minimum = 0
$slider.Maximum = 100
$slider.Value = 20
$slider.Value = 20
$slider.Value = 250
$clampedHigh = $slider.Value
$slider.Value = -5
$clampedLow = $slider.Value

$toggle = New-SettingsThemedControl -TypeName 'ComputaToggle' -FallbackTypeName 'System.Windows.Forms.CheckBox'
$toggle.Checked = $true
$combo = New-SettingsThemedControl -TypeName 'ComputaComboBox' -FallbackTypeName 'System.Windows.Forms.ComboBox'
$null = $combo.Items.Add('(None)')
$combo.SelectedIndex = 0
$stock = New-SettingsThemedControl -TypeName 'NoSuchComputaControl' -FallbackTypeName 'System.Windows.Forms.CheckBox'

[ordered]@{
    slider = $slider.GetType().Name; changes = $script:changes; clampedHigh = $clampedHigh; clampedLow = $clampedLow
    toggleIsCheckBox = ($toggle -is [System.Windows.Forms.CheckBox]); toggleChecked = $toggle.Checked
    comboIsComboBox = ($combo -is [System.Windows.Forms.ComboBox]); comboStyle = "$($combo.DropDownStyle)"
    comboSelected = $combo.SelectedIndex; stock = $stock.GetType().FullName
} | ConvertTo-Json -Compress
""".replace("SETTINGS_PATH", str(settings).replace("'", "''")),
        module=settings,
    )
    assert result == {
        "slider": "ComputaSlider",
        "changes": 3,
        "clampedHigh": 100,
        "clampedLow": 0,
        "toggleIsCheckBox": True,
        "toggleChecked": True,
        "comboIsComboBox": True,
        "comboStyle": "DropDownList",
        "comboSelected": 0,
        "stock": "System.Windows.Forms.CheckBox",
    }


_COMPILE_MENU_RENDERER = """
$rendererSource = [System.IO.File]::ReadAllText('TRAY_PATH')
$classAt = $rendererSource.IndexOf('public class DarkThemeRenderer')
$blockAt = $rendererSource.LastIndexOf('Add-Type -TypeDefinition @"', $classAt)
$codeFrom = $rendererSource.IndexOf('@"', $blockAt) + 2
$codeTo = $rendererSource.IndexOf("`n`"@", $codeFrom)
Add-Type -TypeDefinition $rendererSource.Substring($codeFrom, $codeTo - $codeFrom) `
    -ReferencedAssemblies System.Windows.Forms, System.Drawing
Add-Type -AssemblyName System.Drawing
""".replace("TRAY_PATH", str(TRAY_SCRIPT.with_name("ABSO-Menu.ps1")).replace("'", "''"))


def test_menu_rows_sit_on_one_panel_per_group(tmp_path: Path) -> None:
    """Consecutive rows share one bordered panel; headers and separators end it.

    Drawn by the shipped renderer into a bitmap (nothing is shown on screen)
    and checked by pixel: a lit top line on the first row, a hairline down both
    sides of every row, a closing line under the last row only. A row hidden by
    the search filter must not split the panel.
    """
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + """
$ink = [System.Drawing.Color]::FromArgb(255, 7, 24, 29)
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.Renderer = New-Object DarkThemeRenderer
$menu.BackColor = $ink
$header = New-Object System.Windows.Forms.ToolStripMenuItem 'HEADER'
$header.Enabled = $false
$header.BackColor = $ink
$header.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$null = $menu.Items.Add($header)
$rows = foreach ($name in 'a', 'b', 'c') {
    $row = New-Object System.Windows.Forms.ToolStripMenuItem "row $name"
    $row.BackColor = $ink
    $null = $menu.Items.Add($row)
    $row
}
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$solo = New-Object System.Windows.Forms.ToolStripMenuItem 'solo'
$solo.BackColor = $ink
$null = $menu.Items.Add($solo)
$null = $menu.Handle

function Read-RowPanel {
    param($Row)
    $menu.PerformLayout()
    $bitmap = New-Object System.Drawing.Bitmap($menu.Width, $menu.Height)
    $menu.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(0, 0, $menu.Width, $menu.Height)))
    $box = $Row.Bounds
    $names = @{ '24,78,84' = 'lift'; '18,60,66' = 'edge'; '9,31,37' = 'fill' }
    $read = {
        param($x, $y)
        $c = $bitmap.GetPixel($x, $y)
        $key = "$($c.R),$($c.G),$($c.B)"
        if ($names.ContainsKey($key)) { $names[$key] } else { 'other' }
    }
    $inner = $box.Width - 24
    $summary = "top=$(& $read $inner ($box.Y + 1)) left=$(& $read 2 ($box.Y + 10)) body=$(& $read $inner ($box.Y + 10)) right=$(& $read ($box.Width - 3) ($box.Y + 10)) bottom=$(& $read $inner ($box.Bottom - 3))"
    $bitmap.Dispose()
    return $summary
}

$steps = [ordered]@{}
$steps.first = Read-RowPanel $rows[0]
$steps.middle = Read-RowPanel $rows[1]
$steps.last = Read-RowPanel $rows[2]
$steps.alone = Read-RowPanel $solo
$rows[1].Visible = $false
$steps.firstWithMiddleHidden = Read-RowPanel $rows[0]
$rows[2].Visible = $false
$steps.firstWhenOnlyRowLeft = Read-RowPanel $rows[0]
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "first": "top=lift left=edge body=fill right=edge bottom=fill",
        "middle": "top=fill left=edge body=fill right=edge bottom=fill",
        "last": "top=fill left=edge body=fill right=edge bottom=edge",
        "alone": "top=lift left=edge body=fill right=edge bottom=edge",
        "firstWithMiddleHidden": "top=lift left=edge body=fill right=edge bottom=fill",
        "firstWhenOnlyRowLeft": "top=lift left=edge body=fill right=edge bottom=edge",
    }


def test_hover_detail_repaints_the_footer_strip_without_touching_items(tmp_path: Path) -> None:
    """Hovering a profile row hands its summary to the renderer and repaints one item."""
    result = _run_functions(
        tmp_path,
        ["Set-TrayProfileHoverPreview", "Clear-TrayProfileHoverPreview"],
        _COMPILE_MENU_RENDERER
        + """
function Format-TrayDisplayCopy { param($Text) return "$Text".Trim() }
$script:Profiles = [ordered]@{
    'ow-stream' = @{ Sub = 'HDR Streaming | Borderless VRR | Keeps OBS/Medal/Overlays' }
    'no-summary' = @{ Sub = '   ' }
}
$strip = New-Object System.Windows.Forms.ToolStripMenuItem '  Ready'
$script:statusBarItem = $strip
$steps = [ordered]@{}

Set-TrayProfileHoverPreview -ProfileId 'ow-stream'
$steps.detail = [DarkThemeRenderer]::HoverDetail
$steps.host = [object]::ReferenceEquals([DarkThemeRenderer]::HoverDetailHost, $strip)
$steps.stripTextUntouched = $strip.Text

Clear-TrayProfileHoverPreview
$steps.afterLeave = [DarkThemeRenderer]::HoverDetail

Set-TrayProfileHoverPreview -ProfileId 'not-in-catalog'
Set-TrayProfileHoverPreview -ProfileId 'no-summary'
$steps.unknownOrEmptyShowNothing = [DarkThemeRenderer]::HoverDetail
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "detail": "HDR Streaming | Borderless VRR | Keeps OBS/Medal/Overlays",
        "host": True,
        "stripTextUntouched": "  Ready",
        "afterLeave": "",
        "unknownOrEmptyShowNothing": "",
    }


def test_menu_marks_are_drawn_on_a_scaled_grid(tmp_path: Path) -> None:
    """Marks keep their 16-unit drawing code but render onto a larger canvas."""
    icons = TRAY_SCRIPT.with_name("ABSO-Icons.ps1")
    assert "$script:TrayMenuMarkSize = 32" in icons.read_text(encoding="utf-8")

    result = _run_functions(
        tmp_path,
        ["New-TrayMenuMarkBitmap", "Get-TrayMenuMarkGraphics"],
        """
Add-Type -AssemblyName System.Drawing
$script:TrayMenuMarkSize = 32
$bitmap = New-TrayMenuMarkBitmap
$graphics = Get-TrayMenuMarkGraphics -Bitmap $bitmap
$scaled = $graphics.Transform.Elements[0]
$graphics.Dispose()
$plain = New-Object System.Drawing.Bitmap(16, 16)
$plainGraphics = Get-TrayMenuMarkGraphics -Bitmap $plain
@{ size = "$($bitmap.Width)x$($bitmap.Height)"; scale = $scaled; plainScale = $plainGraphics.Transform.Elements[0] } | ConvertTo-Json -Compress
""",
        module=icons,
    )
    assert result == {"size": "32x32", "scale": 2.0, "plainScale": 1.0}


def test_recent_menu_section_is_built_in_one_place_and_refreshed_with_menu_state() -> None:
    script = _read_tray_core_bundle()
    assert script.count('$recentLabel.Text = "RECENT"') == 1

    start_app = script.split("function Start-TrayApp {", 1)[1]
    assert '$recentLabel.Text = "RECENT"' not in start_app, "RECENT must not be built inline at startup"
    assert "$script:RecentMenuSectionAnchor = $profilesSeparator" in start_app

    menu_state = script.split("function Update-MenuState {", 1)[1].split("\nfunction ", 1)[0]
    assert "try { Update-TrayRecentMenuSection }" in menu_state


_FAKE_LOAD_HELPER = """
Add-Type @'
public class FakeLoadHelper {
    public bool HasExited = false;
    public int ExitCode = 0;
    public int Handle = 42;
    public bool HonorStop = true;
    public string StopPath = "";
    public bool SawStop = false;
    public bool Killed = false;
    public bool Disposed = false;
    public System.Diagnostics.ProcessPriorityClass PriorityClass = System.Diagnostics.ProcessPriorityClass.Normal;
    public bool WaitForExit(int milliseconds) {
        SawStop = System.IO.File.Exists(StopPath);
        if (HonorStop && SawStop) { HasExited = true; }
        return HasExited;
    }
    public void Kill() { Killed = true; HasExited = true; }
    public void Dispose() { Disposed = true; }
}
'@
$script:PythonExe = 'not-a-real-backend'
$script:ProjectRoot = $PSScriptRoot
$script:BackgroundLoadHelpers = @{}
$script:BackgroundLoadFreshSeconds = 30
$script:CpuBalancerGamePid = $null
$script:starts = @()
function Get-AbsoBackendArgs { param($CommandArgs) return $CommandArgs }
function Start-Process {
    param($FilePath, $ArgumentList, [switch]$NoNewWindow, [switch]$PassThru,
          $WorkingDirectory, $RedirectStandardOutput, $RedirectStandardError)
    if ($FilePath -ne 'not-a-real-backend') { throw 'Unexpected process request' }
    $child = New-Object FakeLoadHelper
    $child.StopPath = $ArgumentList[[array]::IndexOf($ArgumentList, '--stop-file') + 1].Trim('"')
    $script:starts += ,@{ Child = $child; Args = @($ArgumentList) }
    return $child
}
"""

_LOAD_HELPER_FUNCTIONS = [
    "Invoke-JsonSafe",
    "Test-BackgroundLoadHelperRunning",
    "Start-BackgroundLoadHelper",
    "Stop-BackgroundLoadHelper",
    "Stop-AllBackgroundLoadHelpers",
    "Read-BackgroundLoadSnapshot",
    "Get-BackgroundLoadGamePid",
]


def test_background_load_helper_is_one_per_role_and_stops_through_its_stop_file(
    tmp_path: Path,
) -> None:
    """The read-only `load` stream starts once per role, is read without blocking, and ends cleanly."""
    result = _run_functions(
        tmp_path,
        _LOAD_HELPER_FUNCTIONS,
        _FAKE_LOAD_HELPER
        + """
$steps = [ordered]@{}
$script:CpuBalancerGamePid = 4100
$steps.started = Start-BackgroundLoadHelper -Role 'panel' -IntervalMs 2000 -Top 12 -GamePid (Get-BackgroundLoadGamePid)
$steps.startedAgain = Start-BackgroundLoadHelper -Role 'panel'
$steps.childCount = $script:starts.Count
$first = $script:starts[0]
$steps.args = ($first.Args -join ' ').Replace($PID.ToString(), 'TRAYPID')
$steps.priority = $first.Child.PriorityClass.ToString()
$helper = $script:BackgroundLoadHelpers['panel']
$steps.noSnapshotYet = $null -eq (Read-BackgroundLoadSnapshot -Role 'panel')
[System.IO.File]::WriteAllText($helper.Out, '{"success": true, "data": {"cpu_percent": 90.5}}')
$steps.cpu = (Read-BackgroundLoadSnapshot -Role 'panel').cpu_percent
[System.IO.File]::WriteAllText($helper.Out, '{"success": true, "data": ')
[System.IO.File]::SetLastWriteTimeUtc($helper.Out, [DateTime]::UtcNow.AddSeconds(1))
$steps.keepsLastGoodOnBadJson = (Read-BackgroundLoadSnapshot -Role 'panel').cpu_percent
[System.IO.File]::SetLastWriteTimeUtc($helper.Out, [DateTime]::UtcNow.AddSeconds(-120))
$steps.staleIsNull = $null -eq (Read-BackgroundLoadSnapshot -Role 'panel')

Stop-BackgroundLoadHelper -Role 'panel'
$steps.stopFileWritten = $first.Child.SawStop
$steps.killedAfterStopFile = $first.Child.Killed
$steps.disposed = $first.Child.Disposed
$steps.dirRemoved = -not (Test-Path -LiteralPath $helper.Dir)
$steps.roleCleared = -not $script:BackgroundLoadHelpers.ContainsKey('panel')
Stop-BackgroundLoadHelper -Role 'panel'

$null = Start-BackgroundLoadHelper -Role 'session' -GamePid 4100
$null = Start-BackgroundLoadHelper -Role 'menu' -Samples 1
$stubborn = $script:starts[1].Child
$stubborn.HonorStop = $false
$steps.sessionGamePid = Get-BackgroundLoadGamePid
$dirs = @($script:BackgroundLoadHelpers.Values | ForEach-Object { $_.Dir })
Stop-AllBackgroundLoadHelpers
$steps.stubbornKilled = $stubborn.Killed
$steps.allCleared = $script:BackgroundLoadHelpers.Count -eq 0
$steps.allDirsRemoved = @($dirs | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 0
$steps.menuArgs = ($script:starts[2].Args -join ' ') -match '--samples 1'

$script:PythonExe = $null
$steps.noBackend = Start-BackgroundLoadHelper -Role 'panel'
$steps.noBackendStarts = $script:starts.Count
$steps | ConvertTo-Json -Compress
""",
    )
    args = result.pop("args")
    assert args.startswith('load --stream-to "')
    assert '\\snapshot.json" --stop-file "' in args
    assert args.endswith('\\stop" --owner-pid TRAYPID --interval-ms 2000 --top 12 --game-pid 4100')
    assert result == {
        "started": True,
        "startedAgain": True,
        "childCount": 1,
        "priority": "BelowNormal",
        "noSnapshotYet": True,
        "cpu": 90.5,
        "keepsLastGoodOnBadJson": 90.5,
        "staleIsNull": True,
        "stopFileWritten": True,
        "killedAfterStopFile": False,
        "disposed": True,
        "dirRemoved": True,
        "roleCleared": True,
        "sessionGamePid": 4100,
        "stubbornKilled": True,
        "allCleared": True,
        "allDirsRemoved": True,
        "menuArgs": True,
        "noBackend": False,
        "noBackendStarts": 3,
    }


def test_load_cue_is_painted_only_into_free_strip_space(tmp_path: Path) -> None:
    """A notable load adds a chip and detail to a short strip; a full strip stays pixel-identical."""
    result = _run_functions(
        tmp_path,
        ["Set-TrayLoadCueFromSnapshot"],
        _COMPILE_MENU_RENDERER
        + """
$strip = New-Object System.Windows.Forms.ToolStripMenuItem '  Ready'
$strip.AccessibleName = '__status_bar__'
$strip.AccessibleDescription = 'READY'
$strip.AutoSize = $false
$strip.Size = New-Object System.Drawing.Size(470, 26)
$bar = New-Object System.Windows.Forms.ToolStrip
$bar.Renderer = New-Object DarkThemeRenderer
$bar.AutoSize = $false
$bar.GripStyle = [System.Windows.Forms.ToolStripGripStyle]::Hidden
$bar.Size = New-Object System.Drawing.Size(520, 30)
[void]$bar.Items.Add($strip)
$bar.PerformLayout()
$script:statusBarItem = $strip
function Get-StripPixels {
    $bitmap = New-Object System.Drawing.Bitmap(520, 30)
    $bar.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(0, 0, 520, 30)))
    $stream = New-Object System.IO.MemoryStream
    $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Bmp)
    $bitmap.Dispose()
    return [Convert]::ToBase64String($stream.ToArray())
}
$busy = '{"cpu_percent": 90.2, "cue": {"notable": true, "detail": "python.exe x20 using 22 of 32 CPUs"}}' | ConvertFrom-Json
$quiet = '{"cpu_percent": 6.0, "cue": {"notable": false, "detail": "chrome.exe using 0.6 of 32 CPUs"}}' | ConvertFrom-Json
$steps = [ordered]@{ laidOut = $strip.Placement.ToString() }

Set-TrayLoadCueFromSnapshot -Snapshot $quiet
$steps.quietChip = [DarkThemeRenderer]::LoadCueChip
$shortQuiet = Get-StripPixels
Set-TrayLoadCueFromSnapshot -Snapshot $busy
$steps.busyChip = [DarkThemeRenderer]::LoadCueChip
$steps.busyDetail = [DarkThemeRenderer]::LoadCue
$steps.host = [object]::ReferenceEquals([DarkThemeRenderer]::LoadCueHost, $strip)
$steps.shortStripChanges = $shortQuiet -ne (Get-StripPixels)

$strip.Text = '  Check manual settings: NVIDIA driver Low Latency Mode is not confirmed; expected On.'
$strip.AccessibleDescription = 'ACTION|BACKUP'
$fullBusy = Get-StripPixels
Set-TrayLoadCueFromSnapshot -Snapshot $null
$steps.clearedChip = [DarkThemeRenderer]::LoadCueChip
$steps.fullStripUnchanged = $fullBusy -eq (Get-StripPixels)
$steps.stripTextUntouched = $strip.Text.StartsWith('  Check manual settings')
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "laidOut": "Main",
        "quietChip": "",
        "busyChip": "CPU 90%",
        "busyDetail": "python.exe x20 using 22 of 32 CPUs",
        "host": True,
        "shortStripChanges": True,
        "clearedChip": "",
        "fullStripUnchanged": True,
        "stripTextUntouched": True,
    }


def test_background_load_toast_fires_once_per_game_session(tmp_path: Path) -> None:
    """The tick's watch toasts once after 20 s of notable load, then stops sampling."""
    result = _run_functions(
        tmp_path,
        _LOAD_HELPER_FUNCTIONS + ["Stop-BackgroundLoadSession", "Invoke-BackgroundLoadWatch"],
        _FAKE_LOAD_HELPER
        + """
$script:BackgroundLoadToastSustainSeconds = 20
$script:BackgroundLoadSession = $null
$script:Colors = @{ AccentAmber = [System.Drawing.Color]::Orange }
$script:toasts = @()
$script:pidLookups = 0
function Get-ActiveProfileGamePid { $script:pidLookups++; return 4100 }
function Show-Notification {
    param($Title, $Message, $Type, $ActionName, $ActionColor)
    $script:toasts += ,@{ Title = $Title; Message = $Message; Type = $Type; Action = $ActionName }
}
function Write-Snapshot([double]$Sustained, [bool]$Notable) {
    $helper = $script:BackgroundLoadHelpers['session']
    $payload = @{ success = $true; data = @{
        cpu_percent = 90.2; game = @{ pid = 4100; image = 'shooter.exe'; processes = 2 }
        cue = @{ notable = $Notable; detail = 'python.exe x20 using 22 of 32 CPUs'; tag = 'protected'; sustained_s = $Sustained }
    } } | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($helper.Out, $payload)
    $script:stamp = $script:stamp.AddSeconds(5)
    [System.IO.File]::SetLastWriteTimeUtc($helper.Out, $script:stamp)
}
$script:stamp = [DateTime]::UtcNow.AddSeconds(-25)
$steps = [ordered]@{}

Invoke-BackgroundLoadWatch
$steps.sessionPid = $script:BackgroundLoadSession.GamePid
$steps.helperArgs = ($script:starts[0].Args -join ' ') -match '--interval-ms 5000 --top 3 --game-pid 4100$'
Write-Snapshot 10 $true
Invoke-BackgroundLoadWatch
$steps.toastsAt10s = $script:toasts.Count
Write-Snapshot 15 $false
Invoke-BackgroundLoadWatch
$steps.toastsWhenQuiet = $script:toasts.Count
Write-Snapshot 24 $true
Invoke-BackgroundLoadWatch
Invoke-BackgroundLoadWatch
$steps.toasts = @($script:toasts)
$steps.helperStoppedAfterToast = -not $script:BackgroundLoadHelpers.ContainsKey('session')
$steps.pidLookups = $script:pidLookups
$steps.childCount = $script:starts.Count

Stop-BackgroundLoadSession
Invoke-BackgroundLoadWatch
$script:starts[1].Child.HasExited = $true
Invoke-BackgroundLoadWatch
$script:starts[2].Child.HasExited = $true
Invoke-BackgroundLoadWatch
Invoke-BackgroundLoadWatch
$steps.restartsThenGivesUp = $script:starts.Count
$steps.gaveUp = $script:BackgroundLoadSession.Done
$steps | ConvertTo-Json -Depth 5 -Compress
""",
    )
    assert result == {
        "sessionPid": 4100,
        "helperArgs": True,
        "toastsAt10s": 0,
        "toastsWhenQuiet": 0,
        "toasts": [{
            "Title": "Background load: CPU 90%",
            "Message": (
                "python.exe x20 using 22 of 32 CPUs while shooter.exe runs. computa leaves it "
                "alone (protected). Details: Actions > Background Load."
            ),
            "Type": "Warning",
            "Action": "Load",
        }],
        "helperStoppedAfterToast": True,
        "pidLookups": 1,
        "childCount": 1,
        "restartsThenGivesUp": 3,
        "gaveUp": True,
    }


_BUILD_SQUARES_MENU = """
$ink = [System.Drawing.Color]::FromArgb(255, 7, 24, 29)
$menu = New-Object TileMenuStrip
$menu.Renderer = New-Object DarkThemeRenderer
$menu.BackColor = $ink
$menu.MaximumSize = New-Object System.Drawing.Size(520, 0)
function Add-Row {
    param([string]$Text, [string]$Name = '', [bool]$Enabled = $true)
    $item = New-Object System.Windows.Forms.ToolStripMenuItem $Text
    $item.AccessibleName = $Name
    $item.Enabled = $Enabled
    $item.BackColor = $ink
    $null = $menu.Items.Add($item)
    return $item
}
"""


def test_root_menu_places_squares_in_rows_between_full_width_rows(tmp_path: Path) -> None:
    """Runs of square items fill rows of five; every other item keeps its own row.

    Checked on the real layout class: square size and positions, a header
    splitting two runs, the menu asking for exactly the height its items take,
    a hidden square closing the gap, and the same item names inside a flyout
    not being squares.
    """
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + _BUILD_SQUARES_MENU
        + """
$header = Add-Row 'SHOOTERS' '__category_header__' $false
$squares = foreach ($n in 1..7) { Add-Row "game $n" '__profile_menu_item__' }
$second = Add-Row 'OTHER' '__category_header__' $false
$group = Add-Row 'grouped game' '__game_group_row__'
$choice = New-Object System.Windows.Forms.ToolStripMenuItem 'choice'
$choice.AccessibleName = '__profile_menu_item__'
$null = $group.DropDownItems.Add($choice)
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$commands = foreach ($name in 'Actions', 'Settings') { Add-Row $name '__flyout_command__' }
$commands += foreach ($name in 'Restart', 'About', 'Exit') { Add-Row $name '__menu_command__' }
$null = $menu.Handle
$menu.PerformLayout()

function Get-Box { param($Item) $b = $Item.Bounds; "$($b.X),$($b.Y - $header.Bounds.Bottom) $($b.Width)x$($b.Height)" }
$steps = [ordered]@{}
$steps.menuWidth = $menu.Width
$steps.leftPadding = $menu.Padding.Left
$steps.squareSize = $menu.TileSize
$steps.header = "$($header.Bounds.X) $($header.Bounds.Width)"
$steps.firstRow = ($squares[0..4] | ForEach-Object { Get-Box $_ }) -join ' | '
$steps.secondRow = ($squares[5..6] | ForEach-Object { Get-Box $_ }) -join ' | '
$steps.nextHeaderBelowSquares = $second.Bounds.Y - $squares[5].Bounds.Bottom
$steps.groupUnderItsHeader = "$($group.Bounds.X),$($group.Bounds.Y - $second.Bounds.Bottom)"
$steps.commandsShareARow = (@($commands | ForEach-Object { $_.Bounds.Y } | Sort-Object -Unique)).Count
$steps.commandColumns = ($commands | ForEach-Object { $_.Bounds.X }) -join ','
$lowest = ($menu.Items | ForEach-Object { $_.Bounds.Bottom } | Measure-Object -Maximum).Maximum
$steps.heightIsLowestItemPlusGapAndPadding = $menu.Height - $lowest
$steps.flyoutChoiceIsASquare = [TileMenuStrip]::IsTile($choice)
$steps.groupIsASquare = [TileMenuStrip]::IsTile($group)

$heightBefore = $menu.Height
$squares[1].Visible = $false
$squares[6].Visible = $false
$menu.PerformLayout()
$steps.hiddenSquareClosesTheGap = "$(Get-Box $squares[2]) then $(Get-Box $squares[5])"
$steps.oneRowLessWhenARowEmpties = $heightBefore - $menu.Height
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "menuWidth": 520,
        "leftPadding": 0,
        "squareSize": 92,
        "header": "0 520",
        "firstRow": "12,0 92x92 | 112,0 92x92 | 212,0 92x92 | 312,0 92x92 | 412,0 92x92",
        "secondRow": "12,100 92x92 | 112,100 92x92",
        "nextHeaderBelowSquares": 8,
        "groupUnderItsHeader": "12,0",
        "commandsShareARow": 1,
        "commandColumns": "12,112,212,312,412",
        "heightIsLowestItemPlusGapAndPadding": 10,
        "flyoutChoiceIsASquare": False,
        "groupIsASquare": True,
        "hiddenSquareClosesTheGap": "112,0 92x92 then 412,0 92x92",
        "oneRowLessWhenARowEmpties": 100,
    }


def test_flyout_is_as_wide_as_its_rows_need(tmp_path: Path) -> None:
    """The popup and every row share one width that fits the label and its chip.

    A fixed minimum used to leave an empty strip right of the rows, and without
    it WinForms made the popup too narrow for the painted chips.
    """
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + """
$font = New-Object System.Drawing.Font('Segoe UI', 11.6)
$graphics = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
function New-Flyout {
    param([string[]]$Rows)
    $flyout = New-Object System.Windows.Forms.ContextMenuStrip
    $flyout.ShowImageMargin = $true
    foreach ($row in $Rows) {
        $name, $text, $chip = $row.Split('/')
        $item = New-Object System.Windows.Forms.ToolStripMenuItem $text
        $item.Font = $font
        $item.AccessibleName = $name
        $item.AccessibleDescription = $chip
        $null = $flyout.Items.Add($item)
    }
    return , $flyout
}
function Measure-Flyout {
    param($Flyout)
    [DarkThemeRenderer]::FitFlyout($Flyout, 420, 520)
    $null = $Flyout.Handle
    $Flyout.PerformLayout()
    $widths = @($Flyout.Items | ForEach-Object { $_.Width } | Sort-Object -Unique)
    $longest = ($Flyout.Items | ForEach-Object { $graphics.MeasureString($_.Text, $font).Width } | Measure-Object -Maximum).Maximum
    [pscustomobject]@{ Width = $Flyout.Width; Rows = $widths; Strip = $Flyout.Width - $widths[0]; Longest = $longest; Left = $Flyout.Padding.Left }
}
$commands = New-Flyout '__flyout_command__/Restore Previous Settings/RESTORE', '__flyout_command__/Audit/AUDIT', '/No chip/'
$first = Measure-Flyout $commands
$again = Measure-Flyout $commands
$game = Measure-Flyout (New-Flyout '__game_flyout_header__/Game|2 choices/1 HDR', '__profile_menu_item__/SDR/SDR')
$commands.Items[0].Text = 'A label far too long for any menu on this screen, whatever its font, so it has to be cut short'
$long = Measure-Flyout $commands
$steps = [ordered]@{
    oneRowWidth = $first.Rows.Count
    strip = $first.Strip
    narrowerThanTheOldMinimum = $first.Width -lt 420
    # 42 is the narrowest chip, 8 the gap before it and 24 the margin after it.
    labelFitsBesideItsChip = $first.Rows[0] -ge ($first.Left + $first.Longest + 8 + 42 + 24)
    sameWhenOpenedAgain = $again.Width -eq $first.Width
    gameWidth = $game.Width
    gameStrip = $game.Strip
    longestWidth = $long.Width
}
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "oneRowWidth": 1,
        "strip": 1,
        "narrowerThanTheOldMinimum": True,
        "labelFitsBesideItsChip": True,
        "sameWhenOpenedAgain": True,
        "gameWidth": 420,
        "gameStrip": 1,
        "longestWidth": 520,
    }


def test_root_menu_shrinks_its_squares_when_it_is_taller_than_the_screen(tmp_path: Path) -> None:
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + _BUILD_SQUARES_MENU
        + """
$few = foreach ($n in 1..10) { Add-Row "game $n" '__profile_menu_item__' }
$null = $menu.Handle
$menu.PerformLayout()
$steps = [ordered]@{ fitsTheScreen = $menu.TileSize }
foreach ($n in 11..200) { $null = Add-Row "game $n" '__profile_menu_item__' }
$menu.PerformLayout()
$steps.tallerThanTheScreen = $menu.TileSize
$steps.sixthColumn = @($menu.Items)[5].Bounds.X
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {"fitsTheScreen": 92, "tallerThanTheScreen": 76, "sixthColumn": 432}


def test_square_paints_its_panel_and_marks_only_the_active_one(tmp_path: Path) -> None:
    """Read by pixel from the real renderer.

    Every square has the same panel fill and edge. The active one (a checked
    profile, or a game whose flyout holds the checked profile) has its edge in
    the item's own colour instead. A paint error would leave the square
    unpainted, which this also catches.
    """
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + _BUILD_SQUARES_MENU
        + """
$accent = [System.Drawing.Color]::FromArgb(255, 250, 140, 20)
$plain = Add-Row 'plain' '__profile_menu_item__'
$active = Add-Row 'active' '__profile_menu_item__'
$active.Checked = $true
$game = Add-Row 'game' '__game_group_row__'
$choice = New-Object System.Windows.Forms.ToolStripMenuItem 'choice'
$choice.Checked = $true
$null = $game.DropDownItems.Add($choice)
foreach ($item in $plain, $active, $game) { $item.ForeColor = $accent }
$art = New-Object System.Drawing.Bitmap(96, 96)
$paint = [System.Drawing.Graphics]::FromImage($art)
$paint.Clear([System.Drawing.Color]::FromArgb(255, 200, 30, 30))
$paint.Dispose()
[DarkThemeRenderer]::SetTileFace($plain, 'Plain Game', '', 'plain-game', $art)
$null = $menu.Handle
$menu.PerformLayout()
$bitmap = New-Object System.Drawing.Bitmap($menu.Width, $menu.Height)
$menu.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(0, 0, $menu.Width, $menu.Height)))
function Read-Pixel { param($Item, $X, $Y) $c = $bitmap.GetPixel($Item.Bounds.X + $X, $Item.Bounds.Y + $Y); "$($c.R),$($c.G),$($c.B)" }
$steps = [ordered]@{}
foreach ($entry in @{ plain = $plain; active = $active; game = $game }.GetEnumerator()) {
    $steps[$entry.Key] = "fill=$(Read-Pixel $entry.Value 3 70) edge=$(Read-Pixel $entry.Value 1 46)"
}
$steps.logoDrawn = Read-Pixel $plain 46 24
$steps.pulses = "$([DarkThemeRenderer]::IsPulsingItem($active))"
$bitmap.Dispose()
$steps | ConvertTo-Json -Compress
""",
    )
    assert result == {
        "plain": "fill=9,31,37 edge=18,60,66",
        "active": "fill=9,31,37 edge=250,140,20",
        "game": "fill=9,31,37 edge=250,140,20",
        "logoDrawn": "200,30,30",
        "pulses": "False",
    }


def test_game_logo_is_read_from_an_executable_once_and_loaded_at_square_size(tmp_path: Path) -> None:
    """The logo reader finds the executable below a folder, saves its icon as a
    PNG, leaves an up-to-date PNG alone, and loads it at the size squares use.
    PowerShell's own executable stands in for a game; it is only read.
    """
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + """
$windowsPowerShell = Split-Path -Parent (Split-Path -Parent (Get-Command powershell.exe).Source)
$png = Join-Path 'OUT_DIR' 'stand-in.exe.png'
$missing = Join-Path 'OUT_DIR' 'missing.exe.png'
$entries = [string[]]@("$windowsPowerShell|powershell.exe|$png", "$windowsPowerShell|no-such-game.exe|$missing")
$steps = [ordered]@{}
$first = [GameLogo]::SaveAllAsync($entries)
$steps.written = @($first.Result | ForEach-Object { Split-Path -Leaf $_ })
$steps.missingGameWritesNothing = -not (Test-Path $missing)
$second = [GameLogo]::SaveAllAsync($entries)
$steps.unchangedGameIsNotReadAgain = @($second.Result).Count
$logo = [GameLogo]::Load($png)
$steps.loadedSize = "$($logo.Width)x$($logo.Height)"
$logo.Dispose()
Remove-Item -LiteralPath $png
$steps.fileNotHeldOpen = -not (Test-Path $png)
$steps | ConvertTo-Json -Compress
""".replace("OUT_DIR", str(tmp_path).replace("'", "''")),
    )
    assert result == {
        "written": ["stand-in.exe.png"],
        "missingGameWritesNothing": True,
        "unchangedGameIsNotReadAgain": 0,
        "loadedSize": "96x96",
        "fileNotHeldOpen": True,
    }


def test_game_logo_comes_from_a_shortcut_for_a_game_the_backend_does_not_detect(tmp_path: Path) -> None:
    """A game with no detection rule (a user's own profile, say) takes the icon
    of its desktop or Start menu shortcut: a .lnk matched by its target
    executable or by the game's name (a launcher shortcut such as Riot's), or
    a Steam .url matched by the start of its name, where the game's own
    shortcut beats a longer one such as its editor's. PowerShell's executable stands in for the
    icon files; everything is written under tmp_path.
    """
    result = _run_functions(
        tmp_path,
        [],
        _COMPILE_MENU_RENDERER
        + """
$out = 'OUT_DIR'
$shortcuts = Join-Path $out 'Desktop'
New-Item -ItemType Directory -Force -Path (Join-Path $shortcuts 'Games') | Out-Null
$powershell = (Get-Command powershell.exe).Source
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut((Join-Path $shortcuts 'Some Game.lnk'))
$link.TargetPath = $powershell
$link.Save()
$link = $shell.CreateShortcut((Join-Path $shortcuts 'Games/VALORANT.lnk'))
$link.TargetPath = (Get-Command cmd.exe).Source
$link.IconLocation = "$powershell,0"
$link.Save()
Set-Content -LiteralPath (Join-Path $shortcuts 'PUBG BATTLEGROUNDS.url') -Value @('[InternetShortcut]', 'URL=steam://rungameid/578080', "IconFile=$powershell", 'IconIndex=0')
Set-Content -LiteralPath (Join-Path $shortcuts 'broken.lnk') -Value 'not a shortcut'
Set-Content -LiteralPath (Join-Path $shortcuts 'PUBG BATTLEGROUNDS Editor.url') -Value @('[InternetShortcut]', 'URL=steam://rungameid/1', 'IconFile=C:/no/such/editor.ico')
$wants = [string[]]@(
    "SomeGame.exe;powershell.exe|Not The Name|$out/by-exe.png",
    "|Valorant|$out/by-name.png",
    "TslGame.exe|PUBG|$out/steam-url.png",
    "r5apex.exe|Apex Legends|$out/not-installed.png"
)
$steps = [ordered]@{}
$first = [GameLogo]::SaveAllAsync([string[]]@(), [string[]]@($shortcuts, (Join-Path $out 'missing-folder')), $wants)
$steps.written = @($first.Result | ForEach-Object { Split-Path -Leaf $_ } | Sort-Object)
$second = [GameLogo]::SaveAllAsync([string[]]@(), [string[]]@($shortcuts), $wants)
$steps.unchangedIsNotReadAgain = @($second.Result).Count
$steps | ConvertTo-Json -Compress
""".replace("OUT_DIR", str(tmp_path).replace("'", "''")),
    )
    assert result == {
        "written": ["by-exe.png", "by-name.png", "steam-url.png"],
        "unchangedIsNotReadAgain": 0,
    }
