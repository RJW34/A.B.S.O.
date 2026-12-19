# Changelog

All notable changes to computa will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

---

## [Unreleased]

## [1.4.2] - 2026-12-18

### Added
- Emissary, the Project+ online engine inside Brawl Online, is now covered by
  the Brawl Online example profiles: `WiiCompiled.exe` shares the Dolphin
  driver profile and a new `EmissaryConfigHandler` sets its `Config.toml`
  vsync and display mode (refused while the game runs).

### Changed
- The Brawl Online example profiles no longer ask for Low Latency Mode: Emissary
  draws with Vulkan or Direct3D 12, which ignore it. The manual-step text for
  other profiles now says which part computa writes and which only the NVIDIA
  App can.
- The tray's Actions and Settings lists use slightly larger text.
- A Smash Ultimate profile for OpenSmash (`ssbu-opensmash`) has its own icon in
  the tray's lists.

### Fixed
- Tray lists no longer open wider than their rows, with an empty strip on the
  right; long backup names and game headers are cut short less often, and the
  Backups arrow no longer sits on top of its badge.

## [1.4.1] - 2026-12-16

### Fixed
- Updating no longer drops your own YAML profiles from the tray menu until a
  second restart.

## [1.4.0] - 2026-12-16

### Added
- **Report a Problem** (tray -> Actions, or `computa feedback "..."`): describe
  a problem in your own words; it is sent to the developers with your hardware
  details and recent tray log, user name removed.
- **Brawl Online** and **Melee Unlocked** config handlers for user YAML
  profiles (examples in `docs/examples/user-profiles/`).

### Fixed
- **Auto-update now reaches PCs that are never restarted.** It checks every few
  hours instead of once per Windows boot (with Fast Startup, "Shut down" is not
  a new boot).
- **Updates no longer install while a game is running.**
- Setup no longer claims that uninstalling undoes everything: NVIDIA driver
  settings and removed Windows updates are not restored.
- Removing a Windows update during setup is now off unless you tick it, and the
  unticked box no longer looks ticked.

### Upgrading
From 1.2.0 or older, download and run `computa-setup.exe` once; those versions
cannot update themselves. Leave "Run first-time setup now" ticked.

## [1.3.1] - 2026-12-10

### Changed
- **Redesigned Quick Panel popup:** Replaced the retro-HUD neon rails, corner
  brackets, animated light sweeps, and colliding active/thermometer indicators
  with a clean, human-oriented Windows 11 card (`368 px` wide, Segoe UI
  typography, crisp `38x38` cached game artwork, plain headers, minimal vector
  close button, and one balanced rounded status pill).
- **Startup Quick Panel auto-hide:** The initial bottom-right Quick Panel popup
  now automatically dismisses after 5 seconds (pausing while hovered or dragged)
  while preserving `showQuickPanel` in `tray-config.json`.

### Fixed
- **Profile display titles across tray menu and Quick Panel:** Moved
  `Format-TrayDisplayCopy` and `Format-TrayUserFacingText` into `ABSO-Tray.ps1`
  before `ABSO-Catalog.ps1` loads so profile titles and variants render cleanly
  (e.g., `Overwatch 2` / `Streaming G-SYNC (HDR)`) instead of falling back to
  raw slugs.
- **64-bit Program Files installer & split-layout health check:** Added
  `ArchitecturesAllowed=x64compatible` and
  `ArchitecturesInstallIn64BitMode=x64compatible` to `scripts/installer.iss` and
  updated `health.py` to check `%ProgramFiles%\computa\abso\tray` in split
  installs.

## [1.3.0] - 2026-12-10

### Added
- **Boot-time verified auto-updating (`computa update`):** On the first tray
  launch after Windows boots, the tray performs one non-blocking background
  check against GitHub Releases (gated per Windows boot session via
  `GetTickCount64`), downloads `computa-setup.exe` + `SHA256SUMS.txt` strictly
  over HTTPS from trusted GitHub hosts, verifies the SHA-256 digest with
  `hmac.compare_digest`, and silently upgrades installed copies when no game or
  profile mutation is active — then relaunches the tray via `/RELAUNCHTRAY`.
  Configurable via `autoUpdate` in `tray-config.json` (enabled by default).
- **Pre-compiled native tray helpers:** Compiled `ComputaTray.dll` (shared C#
  Win32 interop types) and `computa-tray.exe` (Win32 GUI-subsystem launcher
  replacing `wscript.exe` / `ABSO-Tray.vbs` with zero console flash and full
  VBS fallback).
- **Modular tray architecture:** Split `ABSO-Tray.ps1` (13,807 LOC -> 3,094 LOC)
  into five dependency-ordered modules (`ABSO-Catalog.ps1`, `ABSO-Apply.ps1`,
  `ABSO-Menu.ps1`, `ABSO-Dialogs.ps1`, `ABSO-SessionWatch.ps1`), all tracked in
  `TRAY_RUNTIME_MODULES` and runtime hash manifests.
- **Hardware-calibrated generic gaming profiles & shared bases:** Added
  `generic-gaming` / `generic-gaming-gsync` and `CompetitiveFpsBaseProfile`;
  removed hardcoded machine-specific color/vibrance/mouse/HDR-nit assumptions
  so each setup calibrates cleanly to its own display and hardware.
- **Release checksums (`build.py checksums` / `SHA256SUMS.txt`):** Automatic
  SHA-256 manifest generation for all built release artifacts.

### Security
- **Elevated Program Files installation (`%ProgramFiles%\computa`):** Moved
  installer default from user-writable `%LOCALAPPDATA%` to Admin-ACL
  `%ProgramFiles%\computa` with automatic migration of legacy binaries while
  preserving user state, config, and backups.
- **Hardened command/path/process surfaces:** Eliminated `shell=True` and
  interpolated PowerShell strings across installer, uninstall, updater,
  scheduler, tray theme-pack path resolution, and helper scripts; validated
  `ABSO_UPDATE_REPO`, process/service names, and Tauri IPC payloads.

### Fixed
- **Correctness & reliability across handlers and runtime:** Fixed registry
  type/rollback fidelity, transaction state persistence, NVAPI / CCD display
  routing (`nvapi_core.py`, `ccd_display.py`), HDMI 2.1 / DisplayID 2.0 EDID
  VRR detection, >4 GB VRAM detection, locale-invariant Windows handler parsing,
  narrowed default launch killset, and COM GC safety in `BiosDetector`.
- **Tray & GUI fixes:** Fixed PowerShell 5.1 scope closures in Settings UI,
  `Install-Startup.ps1 -OutputFile` elevation capture, theme-pack path
  traversal guards, tray/GUI profile state reconciliation, and Tauri sidecar
  process cleanup.
- **Hermetic test suite & CI:** Isolated user state in `tests/conftest.py`,
  expanded unit coverage across 12 previously untested modules, and untracked
  personal/generated repo artifacts.

## [1.2.0] - 2026-12-05

### Fixed (2026-12-05 - release 1.2.0)
- The tray and the package report one version, 1.2.0; the tray header said
  2.5.0 while the installer and `update-check` said 1.1.0.
- `build.py installer` refuses to package a backend that bundles a theme
  pack other than `default`, so a build from a working folder with a
  personal pack cannot ship it.
- `docs/RELEASING.md`: both version strings, the real asset names, and
  updating by running the new `computa-setup.exe` over the installed copy.

### Added (2026-12-05 - logos from shortcuts)
- A game the backend has no detection rule for, such as one a user wrote
  their own profile for (Valorant, League of Legends, Apex Legends, PUBG),
  now gets its logo from its own shortcut. After reading the installed
  games' executables, the tray looks through the desktop and Start menu
  shortcuts (the user's and the shared ones, `.lnk` and Steam's `.url`) for
  each remaining game: the shortcut whose target is one of the profile's
  executables, else the one with the game's name, else the shortest one
  whose name starts with the game's (or the other way round). The icon the
  shortcut shows is saved like the others in `game-logos`; nothing is
  downloaded.

### Changed (2026-12-05 - tray menu header)
- The top of the tray menu is two parts instead of three. The brand line
  carries the mark, name and version, with the GPU and displays on its
  right; the separate GPU strip and its GPU / DISPLAY / MIXED chips are gone.
- The active profile is a card drawn like the squares and lined up with
  them: the game's own logo (its drawn mark when there is none), an eyebrow
  that names the state (ACTIVE PROFILE, PENDING PROFILE FIX, RESTART
  WINDOWS, CHECKING, ...) in the state's color, the game in bold and the
  variant or the state's detail under it. The pulsing glow, orbit and sweep
  are gone, so the card is no longer repainted by the menu's pulse.
- Rows with a fixed height now span the menu's full width.

### Fixed (2026-12-05 - tray menu header)
- The preview tool no longer shows the tray's fatal-error dialog when the
  sandboxed copy fails; the error is in its log.

### Changed (2026-12-05 - tray menu as squares)
- The tray menu shows squares instead of rows. Each recent profile, each game
  and each command (Actions, Settings, Restart Tray, About, Exit) is a square;
  the RECENT and category headers stay as full-width lines and split the
  squares into their sections, one category per band, five squares to a row.
  The commands share one band at the bottom and the status strip sits under
  them. A square shows the game's mark, its name, and for a recent or a
  favorite the variant; the active profile's square and its game's square
  carry an accent edge and a dot, and a square that opens a list of choices
  has a corner mark.
- Every square is still an ordinary menu item, so clicks, the choice lists,
  hover detail, search and the recent list work as before. A game's choices
  now open under its square (over it when there is more room above) instead
  of beside the menu.
- If the menu would be taller than the screen, it uses six smaller squares to
  a row.
- Squares show the game's own logo where there is one. The tray reads the
  icon out of each installed game's executable once per start, in the
  background, and keeps it as a PNG in `game-logos` beside `tray-config.json`
  (`<game group>.exe.png`); a game is read again only when its executable is
  newer. A picture saved there as `<game group>.png` wins over the one read
  from the game. No logo ships with computa and none is downloaded, so a game
  that is not installed keeps its drawn mark.

### Fixed (2026-12-05 - tray menu as squares)
- A failure while choosing which side a choice list opens on is now written
  to the tray log instead of silently falling back to the default side.
- The preview tool keeps its hidden menu open while it opens choice lists
  (the tray places them against the open menu only), pictures each list
  against the menu, logs the squares' geometry, and shows logos from a folder
  copied into its sandbox (`-LogoDir`).

### Changed (2026-12-05 - tray responsiveness)
- The tray no longer runs at the priority Task Scheduler started it with. A
  task registered with the default priority (7) starts its program at
  below-normal CPU priority with low disk and low memory priority, and a tray
  restarted from that one inherits all three, so on a busy PC its startup,
  clicks and hover waited behind everything else. The tray now sets itself to
  above-normal CPU priority and normal disk and memory priority when it
  starts (it idles at about 0.2% of one core). The programs it starts get
  normal priority unless the tray lowers them itself, and a game that a
  profile runs at high priority still outranks it.
- The startup task is registered at normal priority (4). An existing task
  keeps priority 7 until it is registered again; the tray corrects itself
  either way.
- Open menu: each animation frame (about 11 a second) repaints only the rows
  that animate (the banner, the status lines, the active profile row) instead
  of every row in the menu and its open flyouts. In the preview sandbox a
  frame costs 3.7 ms instead of 12.0 ms.
- The restart sound no longer holds the tray's startup for the length of the
  clip: it plays while startup carries on and its device is closed by a
  one-shot timer after it ends.

### Fixed (2026-12-05 - tray responsiveness)
- Menu chips: each row sets its own text rendering mode. Chip labels in the
  status lines used whatever the row painted before them left behind, so they
  changed face when a status line was repainted on its own.
- The preview tool logs the cost of a menu animation frame and checks that
  repainting only the animated rows gives the picture of a full repaint.

### Fixed (2026-12-05 - quick panel flicker)
- Quick panel: the panel, its header chip and the cards are now drawn
  off-screen and shown whole. The pulse repaints them about 12 times a second
  from script; unbuffered, Windows blanked each one first and the pieces came
  back one by one, so the card's dot and chip visibly dropped out on a busy
  PC. Measured on screen with the card's own paint code: missing in 8 to 10%
  of samples before, none after.
- Quick panel: the active card no longer repeats ACTIVE in a chip beside the
  title; the header chip already says it. Chips that carry state the header
  does not (FIX, RESTART, CHECK, MANUAL) are unchanged.

### Added (2026-12-04 - background load cues)
- Tray menu footer: when total CPU is at least 55% and one non-game program
  group (protected programs included) uses at least 8% of the machine, the
  strip shows an amber `CPU NN%` chip and, where it fits, the culprit
  (`python.exe x20 using 22 of 32 CPUs`). Both are painted only into space the
  strip leaves free: its own text and chips are never moved or cut, so a
  full strip shows no cue and a quiet machine's strip is unchanged. The
  numbers come from a fresh snapshot, or from one background sample started
  after the menu has painted (at most one per 30 s).
- While the active profile's game runs, one sampling helper (every 5 s)
  feeds a single toast per game session once that load has lasted 20 s,
  naming the program group and saying when computa leaves it alone because
  it is protected. It respects the toast setting. Nothing is throttled,
  moved or closed; the governor's behaviour is unchanged.
- The preview tool renders the footer strip with and without the cue (this
  machine's strip and a full one) and the toast.

### Added (2026-12-04 - Background Load panel)
- Tray: Actions > Background Load opens a read-only window with the heaviest
  programs (up to 12): name and process count, cores used, who started them,
  and a GAME / MOVED / PROTECTED tag, under one line of CPU in use and RAM free.
  It refreshes every 2 s while open and changes nothing.
- The window reads one `load --stream-to` helper started for it (below-normal
  priority). The helper ends when the window closes, when the tray exits, and
  on its own if the tray process disappears (`--owner-pid`). `load` JSON gains
  `cue.detail` (the cue without the CPU figure).
- The preview tool renders the Actions flyout and the panel with fixed busy
  and quiet samples.

### Added (2026-12-04 - background load command)
- `computa load` shows which programs are using the CPU, grouped by program
  and heaviest first: process count, cores used (1.00 = one logical CPU),
  memory, I/O rate, who started it where the parent chain shows it, and what
  computa does about it (`game`, `moved` to the background cores, or
  `protected`, meaning computa never closes it or lowers its priority).
  `--json` for scripts and the tray; `--stream-to` keeps sampling into a file.
- It is read-only: it reads the process list and per-process counters only,
  never changes a process, makes no display, driver or registry query, and
  runs without elevation (processes it cannot open are counted, not errors).
- Its "notable load" cue counts protected programs too. The session governor
  skips protected images, which is why a pile of agent `python.exe` workers
  could take most of the CPU during a game without computa saying anything.
- The governor's process sampling (`enumerate_processes`,
  `read_process_times`, `read_system_times`) moved to module functions in
  `cpu_balancer.py` so both use one sampler; what the governor restrains or
  steers is unchanged.

### Changed (2026-12-03 - tray menu visuals)
- Rows in the tray menu and its flyouts sit on bordered panels, one per group
  (a section's profiles, a game's variants, the command rows), and the frame
  has corner accents. Every row gets the same treatment.
- Game and profile marks are drawn as vectors at twice their old resolution.
  The root menu shows them at 20 pixels instead of 16 without moving any text;
  flyouts keep their size. Marks on headers and status rows keep their colours
  instead of the system's grey "disabled" rendering.
- Hovering a profile row, in the menu or in a flyout, shows that profile's
  summary in the footer strip. Nothing is re-laid out: the strip is only
  repainted, and it returns to the last-action text when the pointer leaves.
- Menu and flyout sizes are unchanged (520 pixels wide; flyouts as before).

### Fixed (2026-12-03 - Deadlock descriptions)
- Two Deadlock tray descriptions still told you to set Reflex to On + Boost;
  they now say Boost is optional, like the rest of the Deadlock text.

### Changed (2026-12-03 - tray settings window)
- The settings window's stock controls now use the tray palette: the default
  profile drop-down is dark with themed rows, the three checkboxes are
  switches, and the volume slider is drawn in the palette. They keep the stock
  controls' behaviour (keyboard, focus, the same values read on Save) and fall
  back to the stock controls if the themed ones fail to load.

### Added (2026-12-03 - tray preview tool)
- `scripts/render_tray_preview.ps1 -OutDir <dir>` renders the tray's real menu,
  game flyouts, quick panel, toasts and settings window to PNG files from a
  sandboxed copy of the tray, so visual changes can be looked at before they
  ship. It starts no backend, hotkeys, timers or sounds and shows nothing on
  screen.

### Fixed (2026-12-03 - tray Recent list)
- The tray menu's RECENT section was built once when the tray started and never
  again, so a profile applied later was saved to the recent list but did not
  show in the menu until the next tray restart. The section is now rebuilt in
  place whenever the recent list or the active profile changes, including
  when a profile is applied from outside the tray.

### Fixed (2026-11-28 - profile accuracy audit)
- Slippi profiles wrote four `Dolphin.ini` keys that no Dolphin build reads.
  `ReduceTimingDispersion` does not exist; `ImmediateXFBEnable` is a `GFX.ini`
  setting on mainline and absent on Ishiiruka; `RushPresentation` and
  `SmoothPresentation` are really `RushFramePresentation` and
  `SmoothEarlyPresentation`. The first two were described as latency settings
  and reported by `audit`. They are no longer written or claimed. The
  smooth-presentation key now uses its real name (mainline only), and Rush
  Frame Presentation is left to the user instead of being forced off. Names
  were checked against Dolphin's source and an installed Ishiiruka binary.
  Keys already written to an existing `Dolphin.ini` are left in place; they
  are inert.
- The "online game" label is now set for Slippi, Overwatch 2, Counter-Strike 2,
  Fortnite, Deadlock, Marvel Rivals and Diablo 4 (37 profiles), which only
  Rivals 2 and Rocket League carried. For these profiles the online-play guard
  now refuses driver LLM Ultra and Fast Sync, including as `abso.yaml`
  overrides, and watchdog rules are limited to "demote". No shipped profile
  uses either setting.
- Deadlock no longer states Reflex On + Boost as the setting (Boost is
  optional, as in the other shooters). Marvel Rivals descriptions say what the
  profile sets instead of "Best-performance", and its guidance now says that
  both the in-game and the driver frame-rate cap are set.
- Guidance in 24 profiles no longer points at the NVIDIA Control Panel, which
  current drivers do not have; it says "NVIDIA driver settings".
- The two Overwatch 2 SDR G-SYNC profiles carry the same "SDR" label as every
  other SDR profile.

### Added (2026-11-28 - Game Mode stays on)
- The tray now notices when Windows Game Mode has been switched off under an
  active profile and puts it back. Recording software (Medal is the observed
  case) turns Game Mode off every time it starts, so on a PC that runs one the
  setting was off after every restart until the next profile apply. The check
  is one registry read on the tray's existing 10-30 second tick; the repair is
  the new `repair-game-mode <profile>` command, which writes that one setting
  and runs no profile verification. It acts once per change and leaves at
  least ten minutes between repairs, so a tool that keeps switching Game Mode
  off cannot make the tray start a backend process on every tick.

### Fixed (2026-11-27 - tray profile list)
- The tray could not update its profile catalog cache once one existed, so a
  profile added after install (a user YAML profile, for example) never
  appeared in the tray menu. The swap of the staged file passed `$null` as the
  backup path, which PowerShell hands to .NET as an empty string and Windows
  rejects as an illegal path. A test now runs the tray's own function in
  Windows PowerShell against a temp cache.

### Changed (2026-11-27 - lower load while a game runs)
- The backend is a one-directory build again (`dist/computa/computa.exe` plus
  `_internal/`), re-applying the August change that was left out of the
  v1.1.0 merge. A one-file build unpacks its whole archive on every call;
  measured start-up of `computa.exe --version` went from about 790 ms to about
  210 ms. `dist/computa-portable.exe` is the same backend as one file, used
  for the GUI sidecars and as the portable download. Deploy mirrors the
  payload, prunes stale `_internal` files, and replaces the launcher last.
- The session governor (`cpu-balance`) now re-asserts the game's process
  priority every five minutes itself. The tray no longer launches a backend
  process for that mid-match while the governor is running; it still sweeps
  when a killset target respawns, and keeps the periodic sweep for sessions
  without a governor.

### Changed (2026-11-27 - audit follow-up)
- `apply-pending` now repairs three more drifted settings with single-key
  writes: `GraphicsSettingsHandler.game_dvr_behavior`,
  `GraphicsSettingsHandler.disable_auto_color_management`, and per-device GPU
  MSI mode (reboot-gated, like MPO). Previously any of these left the active
  profile unrepairable until you switched away and back. Other keys still fail
  closed, as does MSI when no GPU PCI instance can be resolved.
- A same-profile apply or `reapply` now takes a `pre_reapply` snapshot first,
  so `restore latest` can undo it. The snapshot is never used as a baseline,
  and a failed reapply is not rolled back: handlers already repaired stay
  repaired. `apply --no-backup` still skips it.
- Six `abso.yaml` keys that nothing ever read are gone from the default
  template, the example file and `config --show`: `backup_dir`, `auto_backup`,
  `log_level`, `default_profile`, `custom_profiles`, `confirm_destructive`.
  Files that still set them load as before and log one warning naming them.
- Verification output now lists `unverified_handlers`: handlers that were
  given settings but have no readback (color profile and vibrance, display
  color range, CPU affinity, NVIDIA notifications, and AMD driver settings on
  a Radeon machine). `all_active` keeps its meaning. Shown by `state --verify`,
  `verify` and the health payload; the tray and GUI do not show it yet.
- Two profile-authoring rules that existed only as tests of built-in profiles
  are now linter warnings for every profile, including user YAML: Reflex
  guidance must say the setting is manual unless the profile writes it, and a
  strict lane must not switch on the windowed compositor flags. They never
  block an apply; their text is included in the apply warnings.
- Tests: the tray state-resolution fixtures hardcoded a `-04:00` offset and
  only passed on a machine in US Eastern time. CI: the mypy allowance moved
  from the job to the step so the check reports without showing red.

### Fixed (2026-11-27 - independent audit corrections)
- `uninstall` could not find the setup baseline. The state reader dropped
  `baseline_backup_id`, a profile apply rewrote the state file without it, and
  routine pruning deleted the baseline snapshot after ten profile switches.
  The state keys now survive reads and applies, and `baseline` backups are
  exempt from pruning and from the retention count.
- A handler listed in `disabled_handlers` was skipped by apply but still
  verified and pre-checked, so disabling a critical handler rolled back every
  apply. Verify and preflight now skip it too.
- `launch --restore-on-exit` reported failure on every NVIDIA machine because
  the never-restorable NVIDIA component counted as an incomplete restore. It
  now fails only on handlers computa promises to restore and lists the rest
  as a warning.
- The launch-time process sweep ran with an empty protect list when
  `abso.yaml` could not be loaded. It now stops nothing and reports why.
- Tests: the suite errored on every test in a fresh clone (missing
  `.pytest-runtime/`), picked up the developer's `~/.abso/profiles`, and had
  one disk-speed-dependent timing assertion.
- CI: the matrix job ran on Linux where pywin32 cannot install, lint required
  Black formatting the project does not use, and mypy's existing backlog
  failed every run (now reported without failing the run).

### Added (2026-05 — Win11 25H2 26200.8457 cumulative adaptation)
- `abso/utils/os_release.py` — `OsRelease` snapshot with
  `at_least(build, ubr)` build-floor comparisons; cached per-process.
- `abso/settings/xbox_mode.py` — detect-only handler for the Xbox Mode
  rollout in KB5089549. `apply()` refuses until Microsoft documents
  stable registry keys.
- `abso/settings/ai_agents.py` — detect-only handler for the "Agents
  on the Taskbar" rollout in KB5089549; surfaces Copilot policy state
  as an adjacent signal.
- `core/bios_detector.py::SecureBootCertState` — reads `SecureBoot\
  Servicing` for the June 2026 PCA2023 / UEFI CA 2023 cert rollout.
  Recommendation impact escalates past 2026-06-01.
- `core/kb_checker.py` — `superseded_by`, `fixed_in_build`,
  `discovered_in_build` fields plus `LAST_REVIEWED_UTC` staleness
  cadence. KB5083769 entry auto-suppresses when KB5089549 is present.
- `BaseProfile` fields: `min_os_build`, `validated_os_build`,
  `xbox_mode`, `ai_agents`. Reflex shooters / emulators / Rivals 2
  declare `xbox_mode="off"`, `ai_agents="off"`; Diablo 4 declares
  `ai_agents="off"`.
- `core/capabilities.py` — `OS_BUILD_BELOW_FLOOR`,
  `OS_BUILD_UNTESTED_ON_PROFILE`, `OS_RELEASE_UNAVAILABLE` findings.
- `core/linter.py::_check_xbox_mode_conflicts` — fails closed when a
  profile declares `xbox_mode="on"` against a fullscreen-only VRR
  contract.
- `docs/AGENT_PROTOCOL.md` — single forward-looking entry point for
  future agents.

### Added (2026-05 — crude duplication refactor)
- `abso/core/handler_registry.py` — central `HandlerEntry` registry
  with `audit` / `backup` tags. Replaces the parallel handler lists
  that used to live in `auditor._get_handlers()` and
  `backup._get_backup_handlers()`.
- `abso/data/hardware_db.py` — extracted OEM / chassis / G-Sync
  reference tables that were inline in `core/detector.py`.
- `SettingsHandler.is_critical_verify` property. `ComplianceEngine`
  resolves the critical-handler set lazily from the registry instead
  of carrying a hardcoded class-name set.
- Module-level `WIN32_PRIORITY_GAMING_OFFLINE` (`0x2A`) and
  `WIN32_PRIORITY_GAMING_ONLINE` (`0x26`) named constants exported
  from `abso/settings/registry.py`. All callers updated.
- 9 new tests in `tests/test_core/test_handler_registry.py`
  + targeted live registry probes for the May 2026 surfaces.
- Test count: 1331 → 1340 tests.

### Changed
- `core/detector.py` slimmed from 1539 → 1408 lines (data tables
  moved out to `abso/data/hardware_db.py`).
- `core/bios_detector.py::_read_reg_dword` / `_read_reg_value` are
  now thin wrappers over `abso.utils.registry.read_registry_dword` /
  `read_registry_value` (40 lines of duplicate winreg glue removed).
- `ComplianceEngine.CRITICAL_VERIFY_HANDLERS` removed; replaced by
  property-driven resolution.
- README project-structure section updated to match current layout
  (`nvidia/` package, `data/`, `utils/os_release.py`, etc.).
- Three dated handoff docs moved to `docs/archive/` with deprecation
  banners; `docs/AGENT_PROTOCOL.md` is the current entry point.

### Fixed
- Profile switches now restore only native game-config keys owned by each
  handler instead of replacing whole stale files. This preserves Slippi's
  user-selected renderer and unmanaged controls, audio, quality, and future
  game settings across unrelated profile switches.
- Slippi backend detection reads `GFXBackend` from the Ishiiruka build's real
  `Dolphin.ini` location. Guidance now preserves the user's renderer and uses
  D3D11 only as the documented compatibility baseline, not a forced target.
- Stateful peripheral daemons (Logitech G HUB, Corsair iCUE) are never
  launch-kill targets; closing them mid-game can drop DPI/button mappings.
- The launch sanitizer takes one bulk process snapshot per sweep instead of
  one `tasklist` call per killset image (~4.2s -> ~0.3s per sweep).
- `config --show` renders every `profile_overrides` section from the schema
  (registry, cpu_affinity and the per-game config sections were hidden).
- Ordinary profile application, switching, rollback, and uninstall restore no
  longer write Memory Integrity from `WindowsSettingsHandler`. New backups omit
  the legacy `vbs` field, old backups ignore it during restore, and direct or
  configured generic HVCI targets fail closed in favor of the explicit
  acknowledgement-gated VBS opt-in handler.
- Em-dash / en-dash in user-visible CLI strings (cp1252 mojibake in
  `abso bios` and `abso audit` output). `bios_detector.py` and
  `multimon_detector.py` strings replaced with hyphens.

### Earlier in this cycle
- Game detection system — detects games from Steam, Epic, Battle.net,
  standalone.
- `abso games` command to list detected games and suggest profiles.
- `abso timer` command with `--resolution` and `--keep-alive` options.
- `abso config` command to create/manage `abso.yaml` configuration.
- Profile customization via `abso.yaml`.
- Handler disabling via `disabled_handlers` config option.
- G-Sync/VRR detection improvements: known monitor database matching,
  EDID FreeSync range parsing, NVIDIA registry queries, refresh-rate
  heuristics.
- GitHub Actions CI pipeline (`ci.yml`); pre-commit hooks (Black,
  Ruff, pytest); `pyproject.toml` modern packaging; mypy annotations.
- Handler unit tests across the full handler set; CLI smoke tests.

### Changed (earlier)
- Refactored `nvidia.py` (822 lines) into `abso/settings/nvidia/`
  package: `__init__.py`, `npi.py`, `profiles.py`, `presets.py`,
  `parsing.py`.

---

## [1.0.0] - 2025-12-27

### Added
- CCD API for accurate high refresh rate detection (240Hz+, VRR displays)
- Max refresh rate detection for monitors
- NPI (NVIDIA Profile Inspector) silent import support
- Correct NIP XML format generation (decimal IDs/values)

### Fixed
- NPI import using correct `-silent` flag (was `-import`)
- Monitor detection pywintypes.error handling
- NIP XML format now matches real NPI format

### Changed
- Renamed package from `gametune` to `abso`
- Cleaned up .gitignore (removed garbage entries, added reports/, tools/)

---

## [0.3.0] - 2025-12-26

### Added
- Polish and code quality improvements
- Comprehensive test suite (274 tests)
- Rich terminal UI for interactive mode

### Changed
- Profile settings verified against technical documentation
- Improved error messages and user feedback

---

## [0.2.0] - 2025-12-25

### Added
- Input validation to prevent registry injection attacks
- Custom exception hierarchy (26 exception types)
- Registry utilities with safe read/write operations
- Validation module for user inputs

### Security
- Added path traversal protection
- Added null byte injection protection
- Added DWORD value range validation

---

## [0.1.0] - 2025-12-24

### Added
- Initial release of A.B.S.O.
- Hardware detection (GPU, CPU, RAM, monitors)
- Configuration auditor (15+ system areas)
- Game profiles: Slippi Melee, Rivals of Aether 2, CoD BO7, Diablo 4
- Settings handlers: Windows, Power, Registry, NVIDIA, Network, Timer, Mouse, Graphics, Services, Memory, Visual, Audio, Storage, Updates, Tasks, Process Priority
- Backup and restore system with timestamped backups
- CLI interface with Click
- Interactive menu mode
- In-game settings report generation

---

## Version History Summary

| Version | Date | Highlights |
|---------|------|------------|
| 1.0.0 | 2025-12-27 | CCD API, NPI fixes, package rename |
| 0.3.0 | 2025-12-26 | Polish, 274 tests, verified profiles |
| 0.2.0 | 2025-12-25 | Security hardening, validation |
| 0.1.0 | 2025-12-24 | Initial release |
