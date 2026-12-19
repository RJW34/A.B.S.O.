# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

> **Freshly cloned onto a new PC? Read
> [`docs/NEW_MACHINE_SETUP.md`](docs/NEW_MACHINE_SETUP.md) first** — it explains
> what ABSO is, how to set up the dev environment, how to establish this
> machine's real state, and why the live-state docs may describe a different box.
>
> **On an already-configured machine, read
> [`docs/CURRENT_AGENT_BRIEFING.md`](docs/CURRENT_AGENT_BRIEFING.md) first, then
> [`docs/AGENT_PROTOCOL.md`](docs/AGENT_PROTOCOL.md).** The briefing is the
> live-machine truth for the active profile, installed build, monitor-flicker
> status, LocalAppData deployment state, and reboot-gated work — but it is
> **machine-local and gitignored** (see
> [`docs/LOCAL_ONLY_FILES.md`](docs/LOCAL_ONLY_FILES.md)); on a fresh clone it
> does not exist and its role is served by `NEW_MACHINE_SETUP.md` until this
> machine writes its own. The protocol is the durable workflow and
> architecture guide. Everything below is a short-form orientation, not the
> authoritative source.

## Project Overview

**computa** (formerly A.B.S.O.; the Python package and internal paths keep the legacy `abso` name) is a CLI-first Windows 11 gaming optimization tool that:
- Auto-detects gaming hardware (GPU, CPU, monitor, etc.)
- Audits system configuration for gaming optimization issues
- Applies game-specific optimization profiles
- Manages backups and rollbacks of all changes
- Includes a system tray app for easy profile switching

**Target:** Single enthusiast gamer. Aggressive latency optimization with comprehensive backup/rollback for safety.

## Available Profiles

Do not keep a hand-written profile list in sync here. Use:

```bash
python -m abso profiles
```

The catalog (54 built-in profiles on 2026-11-28; the command above is the
source of truth) covers Desktop/Productivity, Rivals 2, Slippi Melee, Ryujinx
SSBU, Deadlock, Fortnite, Marvel Rivals, Overwatch 2, Counter-Strike 2,
Diablo 4, Rocket League, Pokemon Auto Chess, and PACDeluxe, with SDR/HDR,
no-sync, G-SYNC, and capture-safe (streaming) variants where supported. User
YAML profiles load from `%USERPROFILE%\.abso\profiles\` through
`abso/profiles/yaml_loader.py`. A YAML profile can add a per-game config handler its
base lacks by naming it under `settings` (`_YAML_OPT_IN_HANDLERS`: today
`MeleeUnlockedConfigHandler`, `BrawlOnlineConfigHandler` and `EmissaryConfigHandler`). The owner's Melee
Unlocked and Brawl Online (Project+ netplay) profiles are kept in
`docs/examples/user-profiles/`.

## Build & Run Commands

```bash
# Environment setup (use the .venv name — build/deploy commands assume it)
python -m venv .venv
.\.venv\Scripts\activate
pip install -r requirements-dev.txt   # runtime deps + pytest/pyinstaller/ruff

# CLI commands (requires admin elevation)
python -m abso detect              # Hardware detection
python -m abso audit               # Configuration audit
python -m abso audit --verbose     # Detailed audit
python -m abso apply <profile>     # Apply game profile
python -m abso apply <profile> --no-backup  # Skip backup (not recommended)
python -m abso state --json            # Active profile from the state file (cheap, no read-back)
python -m abso state --json --verify   # Full read-back; never while a game is running (constraint 6)
python -m abso health --json           # Also runs the full read-back when a profile is active
python -m abso health --json --full-verify
python -m abso health --json --full-backups
python -m abso apply-pending <profile> --json
python -m abso repair-game-mode <profile> --json   # Game Mode only; no verification (tray calls it)
python -m abso load [--json] [--game-pid N]       # Read-only: programs using the CPU, grouped and tagged; safe while a game runs, no elevation
python -m abso restore latest      # Restore last backup
python -m abso feedback --preview  # What a bug report would send; `feedback "text"` sends it (core/feedback.py)
python -m abso profiles            # List available profiles

# Bug reports post to a Discord webhook read from ~/.abso/feedback-webhook.txt
# at build time (abso.spec copies it in). Never commit it: the repo is public.

# Builds (build.py subcommands: cli | gui | all | installer | deploy | deploy-existing | dev)
.\.venv\Scripts\python.exe build.py cli                # PyInstaller -> dist\computa\ (one-dir) + dist\computa-portable.exe
.\.venv\Scripts\python.exe build.py installer          # Inno Setup -> computa-setup.exe
.\.venv\Scripts\python.exe build.py deploy             # Build CLI, then deploy to LocalAppData
.\.venv\Scripts\python.exe build.py deploy-existing    # Deploy the current dist\computa\ build

# Installed runtime lives in %LOCALAPPDATA%\AdaptiveBattleStationOptimizer:
#   computa.exe + _internal\ (backend CLI, one-directory build; abso.exe no longer exists),
#   abso-gui.exe (Tauri GUI), abso\tray\*.ps1 (tray), abso.yaml (config),
#   .abso_state.json (active profile), tray-runtime.json (tray marker), backups\, deploy-backups\
# Elsewhere: tray log %TEMP%\abso_tray.log, tray options %APPDATA%\ABSO\tray-config.json,
#   user YAML profiles %USERPROFILE%\.abso\profiles\

# Run tests (default addopts deselect `-m integration`; the hermetic suite is safe to run)
pytest tests/
pytest tests/test_detector.py -v      # Single test file
ruff check .

# Tray app (PowerShell 5.1 WinForms, requires admin; ABSO-Tray.vbs is the hidden launcher)
powershell -File abso\tray\ABSO-Tray.ps1

# GUI (Tauri + React, in gui/): see gui/README.md; gui\dev.bat for the dev loop
```

## Architecture

```
abso/
├── main.py                 # CLI entry (Click-based)
├── core/
│   ├── detector.py         # Hardware detection (WMI, nvidia-smi, pynvml)
│   ├── auditor.py          # Scans settings, compares to optimal
│   ├── applier.py          # Applies profile settings with validation pipeline
│   ├── app_paths.py        # Installed LocalAppData path helpers
│   ├── backup.py           # Timestamped backup/restore system
│   ├── backup_actions.py   # Shared backup command actions
│   ├── compliance.py       # Post-apply compliance / severity escalation
│   ├── capabilities.py     # Profile preflight: VRR / HDR / OS-build / monitor checks
│   ├── handler_registry.py # Central HandlerEntry registry (audit + backup tags)
│   ├── pending_apply.py    # Narrow targeted remediation path
│   ├── profile_status.py   # Shared state/verify summaries
│   ├── state_reconcile.py  # Reboot-pending reconciliation
│   ├── state_store.py      # Active-profile state read/write helpers
│   ├── kb_checker.py       # Known-bad Windows updates + supersession tracking
│   ├── bios_detector.py    # BIOS/firmware + Secure Boot cert state
│   ├── linter.py           # ProfileLinter - static validation
│   ├── rollback_guard.py   # RollbackGuard - online netcode protection
│   ├── stability_gate.py   # StabilityGate - gated aggressive settings
│   ├── cpu_sets.py         # CPU Sets topology (P/E cores, X3D LLC classify)
│   ├── partition_steer.py  # Automatic core partitioning while a game runs
│   ├── cpu_balancer.py     # ProBalance-style governor (tray spawns it per game)
│   ├── background_load.py  # Read-only `load` snapshot: programs grouped and tagged
│   ├── process_janitor.py  # Launch-time process sweep / kill-set resolution
│   ├── launch_sweep.py     # LaunchSanitizer policy shared with the tray
│   ├── game_watcher.py     # WMI process start/stop watcher (tasklist fallback)
│   ├── game_detector.py    # Installed-game discovery (Steam, Battle.net, registry)
│   ├── health.py           # `health --json` checks (tray marker, display events)
│   ├── display_diagnostics.py / display_stability.py / display_events.py
│   └── ...                 # ~65 modules; see docs/API.md
├── data/
│   ├── hardware_db.py      # OEM / chassis / G-Sync model lookup tables
│   ├── monitor_osd.py      # Per-monitor OSD recommendations
│   └── debloat_tweaks.yaml # Opt-in debloat preset definitions
├── profiles/
│   ├── base.py             # BaseProfile (+ xbox_mode / ai_agents / min_os_build fields)
│   ├── profile_bases.py    # ReflexShooter / EmulatorLatency / Rivals2 base classes
│   ├── catalog.py          # Profile catalog / aliases (source of `profiles` output)
│   ├── yaml_loader.py      # User YAML profiles (user_profile_template.py)
│   └── <game>.py           # Game-specific profiles (data + logic)
├── settings/               # One module per settings domain
│   ├── base.py             # SettingsHandler interface (+ is_critical_verify)
│   ├── nvidia/             # Nvidia Profile Inspector + NVAPI DRS package
│   ├── windows.py          # Game Mode, HAGS, VBS status, HDR, FSO
│   ├── registry.py         # Registry read/write (+ WIN32_PRIORITY_* constants)
│   ├── power.py            # Power plan management (powercfg)
│   ├── network.py          # Nagle, TCP optimizations
│   ├── services.py         # Windows services control
│   ├── mouse.py            # Mouse acceleration settings
│   ├── xbox_mode.py        # 25H2 Xbox Mode rollout (detect-only)
│   ├── ai_agents.py        # 25H2 AI taskbar agents rollout (detect-only)
│   ├── nic_driver.py / interrupt_mode.py / audio_engine.py / game_dvr.py /
│   │   pagefile.py / defender_exclusions.py / debloat.py / amd.py ...
│   ├── <game>_config.py    # Per-game config handlers (ow2, rivals2, fortnite, d4, ...)
│   ├── brawl_online_config.py # Brawl Online's bundled Dolphin ini files (YAML opt-in)
│   ├── emissary_config.py  # Emissary (Project+ online engine) Config.toml: vsync, display mode (YAML opt-in)
│   ├── melee_unlocked_config.py # Melee Unlocked port-settings.ini fps line (YAML opt-in)
│   └── ...                 # ~45 modules; 47 HandlerEntry rows in handler_registry.py
├── tray/
│   ├── ABSO-Tray.ps1       # System tray app (PowerShell 5.1 WinForms, ~12k lines)
│   ├── ABSO-Tray.vbs       # Hidden launcher (wscript -> powershell -ExecutionPolicy Bypass)
│   ├── ABSO-QuickPanel.ps1 / ABSO-Settings.ps1 / ABSO-Notifications.ps1 / ABSO-Icons.ps1
│   ├── ABSO-Theme.ps1 / ABSO-ThemePack.ps1 + themes/   # Theme packs (only default/ ships)
│   ├── ABSO-FirstRun.ps1   # Installer first-run survey window
│   ├── ABSO-StartupState.ps1 / ABSO-StartupLaunch.ps1 / Install-Startup.ps1
│   └── profile-catalog-cache.json
├── builders/               # Auto-profile synthesis helpers
├── interactive.py          # Interactive setup / menu flow
└── utils/
    ├── admin.py            # UAC elevation handling
    ├── os_release.py       # OsRelease.at_least(build, ubr) — single source of truth
    ├── registry.py         # Safe registry read/write helpers
    ├── validation.py       # Input validation helpers
    ├── atomic_io.py        # Atomic JSON write helpers
    └── verify.py           # Post-apply verification helpers
gui/                        # Tauri (Rust, src-tauri/) + React/Vite/Tailwind desktop GUI
scripts/                    # install.ps1, Inno Setup .iss, release helpers
tests/                      # pytest; default addopts deselect `-m integration`
```

There is no separate watcher script. Game process watching runs inside
`ABSO-Tray.ps1` (LaunchSanitizer sweep, ProcessGuard), which spawns the backend
`cpu-balance` governor / core-partition steerer only while a game is alive.
The same tick runs the Game Mode watch (`Invoke-GameModeWatch`): one registry
read, and the narrow `repair-game-mode` command when a recording tool (Medal
does this at every start) has switched Windows Game Mode off. It also runs the
read-only background-load watch (`Invoke-BackgroundLoadWatch`): a backend
`load --stream-to` helper per game session and at most one toast when non-game
load stays high. The Actions > Background Load window and the menu footer cue
read the same helper output; none of it changes another process.

### Key Design Patterns

**Settings Handler Interface** — Each settings module implements:
```python
class SettingsHandler:
    def detect() -> dict        # Current state
    def audit() -> list[Issue]  # Problems found
    def apply(settings) -> dict # Apply settings, returns result
    def backup() -> dict        # Export current state
    def restore(data) -> bool   # Restore from backup
```

**Profiles** — Contain both target settings (data) and game-specific logic. Include validation metadata:
- `is_online_profile` — Whether the game is played online against other people
  (RollbackGuard then refuses driver LLM Ultra and Fast Sync, and the session
  governor limits watchdog rules to the reversible "demote" action)
- `is_emulator_profile` — Whether this is for an emulator
- `optimization_target` — What the profile optimizes for

**Backup System** — Creates timestamped folders in `backups/` under the app
root (the repo in source mode, the LocalAppData install otherwise; format
`YYYY-MM-DD_HHMMSS`) with `manifest.json` tracking all components.
Every state-mutating settings handler is backed up; the canonical list
is the `audit + backup` set in `abso/core/handler_registry.py`. Adding
a handler is one `HandlerEntry` row there — both auditor and backup
pipelines pick it up automatically.

**Validation Pipeline** — Profile application runs through:
1. ProfileLinter (static validation)
2. MultiMonitorDetector (environment checks)
3. RollbackGuard (online netcode protection)
4. StabilityGate (gate aggressive settings)
5. NetworkScopeManager (per-game network tuning)

**Targeted Pending Apply** — `apply-pending` is the safe repair path when
`state --json --verify` reports supported missing settings. It must stay
narrow: no full backup/baseline/display reset path, and no repeated full apply
when the active profile is already verified.

## Critical Constraints

1. **Always backup before apply** — Never modify system state without creating a restore point first (use `--no-backup` flag only if you understand the risks)
2. **Require admin elevation** — Check at startup, re-launch elevated if needed
3. **Fail gracefully** — Registry/WMI errors must not crash the tool; log and continue
4. **Idempotent operations** — Applying the same profile twice must be safe
5. **Online safety** — Profiles with `is_online_profile=True` have stricter validation
6. **Live monitor-flicker safety** — On this PC, do not run full profile apply,
   live display reset, HDR cycling, DWM restart, or driver reset just because
   the secondary monitor flickers. Read the current briefing first. The
   verification read-back (`state --json --verify`, `health --json`, anything
   that calls `verify_profile`) queries display and driver state and has
   correlated with black blinks here: never run it while a game is running,
   and the tray must not run it unattended. To check one setting, read that
   one registry value or the tray log instead.
7. **Local deploy discipline** — Use `.\.venv\Scripts\python.exe build.py
   deploy` or `.\.venv\Scripts\python.exe build.py deploy-existing` so the
   backend, installed GUI executable, GUI sidecars, tray assets, config, and
   backup mirror stay aligned in LocalAppData. After tray script changes,
   `health --json` may warn `tray_runtime_marker` until the live tray restarts
   and writes its installed-script hash marker.
8. **Hermetic mutation tests** — Tests that invoke restore/apply/launch paths
   must redirect `STATE_FILE`, `_state_file_targets`, or `LOCALAPPDATA` to
   `tmp_path`; never let tests mutate this PC's real LocalAppData state.

## Technical Notes

### Nvidia Settings
- Use Nvidia Profile Inspector (`nvidiaProfileInspector.exe`) for profile management
- The NVIDIA Control Panel no longer exists on current drivers and the NVIDIA
  App has no named-profile picker, so NPI is the only way to bind a profile to
  a game; user-facing text must say "NVIDIA driver settings", not "NVCP"
- Some settings require driver restart or reboot to take effect
- G-Sync detection requires NVAPI or EDID parsing
- LLM Ultra can cause rollback contention in online games

### Windows Settings
- HAGS (`HwSchMode` registry key): Game-dependent, make per-profile
- VBS/Memory Integrity: read-only in normal profiles/backups; explicit
  acknowledgement-gated changes require a reboot
- Fullscreen optimizations: Tune per-executable via AppCompatFlags
- MPO changes are registry-target writes that only become live after reboot;
  verification can prove the target is written, not that DWM has committed the
  compositor path before reboot.

### Registry Paths
- Game priority: `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games`
- Network: `HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\{GUID}`
- Scheduler: `HKLM\SYSTEM\CurrentControlSet\Control\PriorityControl\Win32PrioritySeparation`

### Tray App
- Requires admin elevation (auto-elevates via UAC; uses `-ExecutionPolicy Bypass` to re-launch under a single-user trust model)
- Single instance enforced via named mutex (`Global\ABSO_Tray_SingleInstance_v2`)
- Game watching runs inside `ABSO-Tray.ps1` (LaunchSanitizer sweep on launch, ProcessGuard priority ceiling) and spawns the backend `cpu-balance` governor / core-partition steerer only while a game process is alive; no fixed wall-clock timeout, runs until the tray exits
- The tray log is `%TEMP%\abso_tray.log`. "Restart Tray" in the tray menu is the only way to restart it; the tray is elevated, so scripted clicks from a non-elevated session do not reach it
- The tray writes `tray-runtime.json` (PID + installed script/module hashes) at startup; `health --json` compares it. A marker whose PID no longer exists means the tray died or was closed, not that a profile apply failed
- Startup is the `ABSO-Tray-Startup` scheduled task (installed by `Install-Startup.ps1`); the mutex plus a `-RestartToken` handshake handle self-restart

## Code Style

- Python 3.11+ with type hints everywhere
- Google-style docstrings for public functions
- Use `Path` objects, no hardcoded paths
- Use `logging` module with configurable verbosity

## Dependencies

- `wmi`, `pywin32` — Windows system access
- `pynvml` — Nvidia GPU queries
- `click` — CLI framework
- `rich` — Pretty terminal output
- `pyyaml` — Configuration files
