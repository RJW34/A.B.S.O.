<#
.SYNOPSIS
Renders the tray's real UI code to PNG files without touching the live tray.

.DESCRIPTION
Tray visuals must be looked at before they ship, and the live tray is an
elevated process that cannot be driven from a normal session. This tool runs a
patched copy of abso\tray in a temp sandbox and saves each surface as an image:
the main menu, some game flyouts, the Actions, Backups and Settings flyouts, the
quick panel, toasts, the settings window and the Background Load panel (with fixed sample data).

The sandboxed copy differs from the real tray in these ways only:
- no elevation and its own mutex name, so it starts beside the live tray;
- LOCALAPPDATA, APPDATA and TEMP point into the sandbox, which is seeded with
  copies of this user's tray-config.json, active-profile state, catalog cache,
  newest backup manifests and game logos, so nothing of the real install is written;
- no backend process is ever started, no hotkeys are registered, no timers for
  game watching run, no sounds play, and the tray icon is never shown;
- windows are drawn with zero opacity, so nothing appears on screen, and a
  fatal error goes to the log instead of the tray's error dialog;
- instead of entering the message loop it captures the images and exits.

Run from a normal (non-elevated) Windows PowerShell 5.1:
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render_tray_preview.ps1 -OutDir C:\t\tray-preview

.PARAMETER OutDir
Folder that receives the PNG files and preview.log.

.PARAMETER TrayDir
The tray source folder to render. Defaults to this repository's abso\tray.

.PARAMETER LogoDir
Folder of game logos to show on the menu's squares. Defaults to this user's
own game-logos folder; a game with no file there shows its drawn mark.

.PARAMETER KeepSandbox
Leave the temp sandbox in place (its path is printed) for debugging.

.PARAMETER CheckOnly
Build and patch the sandbox, then stop without starting it. Fails if a patch
anchor has moved or a folder lookup is not redirected; the test suite runs this.
#>
param(
    [Parameter(Mandatory = $true)][string]$OutDir,
    [string]$TrayDir = "",
    [string]$LogoDir = "",
    [switch]$KeepSandbox,
    [switch]$CheckOnly
)

$ErrorActionPreference = "Stop"
if (-not $TrayDir) {
    $TrayDir = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "..\abso\tray"
}
$TrayDir = (Resolve-Path $TrayDir).Path
$OutDir = [System.IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("computa-preview-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$root = Join-Path $sandbox "root"
$trayCopy = Join-Path $root "abso\tray"
$sandboxLocal = Join-Path $sandbox "LocalAppData"
$sandboxRoaming = Join-Path $sandbox "Roaming"
$sandboxTemp = Join-Path $sandbox "Temp"
foreach ($dir in @($trayCopy, (Join-Path $sandboxLocal "AdaptiveBattleStationOptimizer"), (Join-Path $sandboxRoaming "ABSO"), $sandboxTemp)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}
Copy-Item -Path (Join-Path $TrayDir "*") -Destination $trayCopy -Recurse -Force

# Seed the sandbox with copies of this user's data so the render shows their
# recents, theme and active profile. The originals are only read.
$realConfig = Join-Path $env:APPDATA "ABSO\tray-config.json"
if (Test-Path $realConfig) { Copy-Item $realConfig (Join-Path $sandboxRoaming "ABSO\tray-config.json") }
if (-not $LogoDir) { $LogoDir = Join-Path $env:APPDATA "ABSO\game-logos" }
if (Test-Path $LogoDir) { Copy-Item -Path $LogoDir -Destination (Join-Path $sandboxRoaming "ABSO\game-logos") -Recurse }
$realAppRoot = Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer"
$realState = Join-Path $realAppRoot ".abso_state.json"
if (Test-Path $realState) {
    Copy-Item $realState (Join-Path $root ".abso_state.json")
    Copy-Item $realState (Join-Path $sandboxLocal "AdaptiveBattleStationOptimizer\.abso_state.json")
}
$realCache = @($realAppRoot, (Join-Path $env:ProgramFiles "computa")) |
    ForEach-Object { Join-Path $_ "abso\tray\profile-catalog-cache.json" } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if ($realCache) { Copy-Item $realCache (Join-Path $trayCopy "profile-catalog-cache.json") -Force }
foreach ($backup in @(Get-ChildItem (Join-Path $realAppRoot "backups") -Directory -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 5)) {
    # The menu reads only a backup's name and manifest.
    $backupCopy = New-Item -ItemType Directory -Force -Path (Join-Path $sandboxLocal "AdaptiveBattleStationOptimizer\backups\$($backup.Name)")
    Copy-Item (Join-Path $backup.FullName "manifest.json") $backupCopy.FullName -ErrorAction SilentlyContinue
}

# The tray resolves some folders through the .NET API instead of the environment,
# which the redirect below cannot reach. Rewrite those calls in every sandboxed
# script, and refuse to run if a call this tool does not know about remains:
# the first version of this tool missed them and overwrote the live tray's
# tray-runtime.json.
$sandboxUserProfile = Join-Path $sandbox "UserProfile"
New-Item -ItemType Directory -Force -Path $sandboxUserProfile | Out-Null
foreach ($scriptFile in Get-ChildItem -Path $trayCopy -Filter "*.ps1") {
    $source = [System.IO.File]::ReadAllText($scriptFile.FullName)
    $rewritten = $source.
        Replace('[Environment]::GetFolderPath("LocalApplicationData")', '$env:LOCALAPPDATA').
        Replace('[Environment]::GetFolderPath("ApplicationData")', '$env:APPDATA').
        Replace('[Environment]::GetFolderPath("Startup")', '(Join-Path $env:APPDATA "Startup")').
        Replace('[Environment]::GetFolderPath("Desktop")', '(Join-Path $env:USERPROFILE "Desktop")').
        Replace('[Environment]::GetFolderPath("CommonDesktopDirectory")', '(Join-Path $env:USERPROFILE "PublicDesktop")').
        Replace('[Environment]::GetFolderPath("Programs")', '(Join-Path $env:APPDATA "Start Menu\Programs")').
        Replace('[Environment]::GetFolderPath("CommonPrograms")', '(Join-Path $env:USERPROFILE "CommonPrograms")')
    if ($rewritten -match 'GetFolderPath\(') {
        throw "Preview sandbox: $($scriptFile.Name) resolves a folder through GetFolderPath that this tool does not redirect. Add it to render_tray_preview.ps1 before running."
    }
    if ($rewritten -ne $source) {
        [System.IO.File]::WriteAllText($scriptFile.FullName, $rewritten, (New-Object System.Text.UTF8Encoding($true)))
    }
}

# Fingerprint the live tray's files so a leak out of the sandbox is reported.
function Get-LiveFileFingerprint {
    $paths = @(
        (Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer\tray-runtime.json"),
        (Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer\.abso_state.json"),
        (Join-Path $env:LOCALAPPDATA "AdaptiveBattleStationOptimizer\abso\tray\profile-catalog-cache.json"),
        (Join-Path $env:APPDATA "ABSO\tray-config.json"),
        (Join-Path $env:TEMP "abso_tray.log")
    )
    $result = [ordered]@{}
    foreach ($path in $paths) {
        $result[$path] = if (Test-Path -LiteralPath $path) {
            $item = Get-Item -LiteralPath $path
            "$($item.Length)|$($item.LastWriteTimeUtc.Ticks)"
        } else { "missing" }
    }
    return $result
}
$liveBefore = Get-LiveFileFingerprint

function Edit-SandboxScript {
    param([string]$Text, [string]$Old, [string]$New, [string]$What, [string]$TargetName = "ABSO-Tray.ps1")
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "Preview patch '$What' expected its anchor once in $TargetName but found it $count time(s)." }
    return $Text.Replace($Old, $New)
}

$trayScript = Join-Path $trayCopy "ABSO-Tray.ps1"
$text = [System.IO.File]::ReadAllText($trayScript)
$nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
$captureScript = Join-Path $sandbox "preview-capture.ps1"

$text = Edit-SandboxScript $text `
    ('param(' + $nl + '    [switch]$Hidden,' + $nl + '    [string]$RestartToken = ""' + $nl + ')') `
    ('param(' + $nl + '    [switch]$Hidden,' + $nl + '    [string]$RestartToken = ""' + $nl + ')' + $nl +
     "`$env:LOCALAPPDATA = '$sandboxLocal'; `$env:APPDATA = '$sandboxRoaming'; `$env:TEMP = '$sandboxTemp'; `$env:TMP = '$sandboxTemp'; `$env:USERPROFILE = '$sandboxUserProfile'") `
    "environment redirect"
$text = Edit-SandboxScript $text 'if (-not $isAdmin) {' 'if ($false) {' "elevation"
$text = Edit-SandboxScript $text '$script:mutexName = "Global\ABSO_Tray_SingleInstance_v2"' '$script:mutexName = "Local\computa_tray_preview_$PID"' "mutex name"
$catalogScript = Join-Path $trayCopy "ABSO-Catalog.ps1"
$catalogText = [System.IO.File]::ReadAllText($catalogScript)
$catalogNl = if ($catalogText.Contains("`r`n")) { "`r`n" } else { "`n" }
$catalogText = Edit-SandboxScript $catalogText `
    ($catalogNl + 'Initialize-ProfilesFromCliCatalog' + $catalogNl) `
    ($catalogNl + '$script:PythonExe = $null' + $catalogNl + 'function Start-BackgroundCatalogRefresh { }' + $catalogNl + 'Initialize-ProfilesFromCliCatalog' + $catalogNl) `
    "catalog load without the backend" "ABSO-Catalog.ps1"
[System.IO.File]::WriteAllText($catalogScript, $catalogText, (New-Object System.Text.UTF8Encoding($true)))
$text = Edit-SandboxScript $text `
    ('    [System.Windows.Forms.Application]::Run()' + $nl + '    $script:notifyIcon.Visible = $false') `
    ('    Invoke-TrayPreviewCapture -Menu $menu' + $nl + '    $script:notifyIcon.Visible = $false') `
    "capture instead of the message loop"
$text = $text.Replace('$script:notifyIcon.Visible = $true', '$script:notifyIcon.Visible = $false')
# A failed preview is reported from the tray log; the real tray's fatal-error
# dialog would land on the desktop of whoever runs this tool.
$text = Edit-SandboxScript $text `
    ('        [System.Windows.Forms.MessageBox]::Show(' + $nl + '            "computa Tray encountered a fatal error') `
    ('        Write-Output (' + $nl + '            "computa Tray encountered a fatal error') `
    "no fatal-error dialog"
$startCall = $nl + '    Start-TrayApp' + $nl
$text = Edit-SandboxScript $text $startCall ($nl + "    . '$captureScript'" + $startCall) "capture functions"
[System.IO.File]::WriteAllText($trayScript, $text, (New-Object System.Text.UTF8Encoding($true)))

$capture = @'
# Loaded inside the sandboxed tray just before Start-TrayApp. Everything here
# overrides the real functions for the preview run only.
$script:PreviewOutDir = '__OUTDIR__'
$script:PythonExe = $null
function Start-ProcessGuardTimer { }
function Start-LaunchSanitizerTimer { }
function Start-BootAutoUpdateCheck { }
function Invoke-TrayCommandFile { }
function Invoke-RestartSuccessSoundIfPending { }
function Start-StartupIconSelfHeal { }
function Start-BackgroundCatalogRefresh { }
function Start-TrayGameLogoRefresh { }
function Register-GlobalHotkeys { param($WindowHandle, $Config, $Actions) return $null }
function Play-SoundFile { }
function Play-SuccessSound { }
function Play-FailSound { }
function Play-VrrWarningSound { }
function Play-RestartSound { }
function Play-SystemSoundCue { }
function Request-ActiveProfileVerificationIfStale { return $false }
function Start-ActiveProfileVerificationTimer { param($DelayMilliseconds) }
function Apply-Profile { param($ProfileId) }

function Write-PreviewLog {
    param([string]$Message)
    Add-Content -Path (Join-Path $script:PreviewOutDir "preview.log") -Value $Message -Encoding UTF8
}

function Save-PreviewControlImage {
    param(
        [System.Windows.Forms.Control]$Control,
        [string]$Name,
        # Optional part of the control to keep, for example one menu row.
        [System.Drawing.Rectangle]$Crop = [System.Drawing.Rectangle]::Empty
    )
    if (-not $Control -or $Control.Width -le 0 -or $Control.Height -le 0) {
        Write-PreviewLog "skipped $Name (no control)"
        return
    }
    $bitmap = New-Object System.Drawing.Bitmap($Control.Width, $Control.Height)
    try {
        $Control.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(0, 0, $Control.Width, $Control.Height)))
        $image = $bitmap
        if (-not $Crop.IsEmpty) { $image = $bitmap.Clone($Crop, $bitmap.PixelFormat) }
        $image.Save((Join-Path $script:PreviewOutDir "$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
        Write-PreviewLog "saved $Name.png ($($image.Width)x$($image.Height))"
        if ($image -ne $bitmap) { $image.Dispose() }
    }
    finally { $bitmap.Dispose() }
}

function Save-PreviewMenuWithFlyout {
    # The menu and an open flyout in one picture, placed as they are on
    # screen, to show where the flyout opens against the menu.
    param([System.Windows.Forms.Control]$Menu, [System.Windows.Forms.Control]$Flyout, [string]$Name)
    $area = [System.Drawing.Rectangle]::Union($Menu.Bounds, $Flyout.Bounds)
    $bitmap = New-Object System.Drawing.Bitmap($area.Width, $area.Height)
    try {
        foreach ($control in @($Menu, $Flyout)) {
            $control.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(($control.Left - $area.Left), ($control.Top - $area.Top), $control.Width, $control.Height)))
        }
        $bitmap.Save((Join-Path $script:PreviewOutDir "$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
        Write-PreviewLog "saved $Name.png ($($bitmap.Width)x$($bitmap.Height))"
    }
    finally { $bitmap.Dispose() }
}

function Invoke-PreviewStep {
    param([string]$Name, [scriptblock]$Action)
    try { & $Action }
    catch { Write-PreviewLog "FAILED ${Name}: $($_.Exception.Message) @ $($_.InvocationInfo.ScriptLineNumber)" }
}

function Invoke-TrayPreviewCapture {
    param([System.Windows.Forms.ContextMenuStrip]$Menu)

    Set-Content -Path (Join-Path $script:PreviewOutDir "preview.log") -Value "active profile: $script:activeProfile" -Encoding UTF8
    $pump = { [System.Windows.Forms.Application]::DoEvents() }

    Invoke-PreviewStep "menu" {
        $Menu.Opacity = 0
        $Menu.Show((New-Object System.Drawing.Point(60, 60)))
        & $pump
        Update-MenuState
        & $pump
        Save-PreviewControlImage -Control $Menu -Name "01-menu"

        # The squares: how many, how large, and whether the height the menu
        # asked for is the height its items were arranged into.
        $squares = @($Menu.Items | Where-Object { $_.Available -and [TileMenuStrip]::IsTile($_) })
        $lowest = ($Menu.Items | Where-Object { $_.Available } | ForEach-Object { $_.Bounds.Bottom } | Measure-Object -Maximum).Maximum
        Write-PreviewLog ("   squares: {0} of {1} px in a menu {2}x{3}; lowest item ends at {4}, left padding {5}; screen work area {6} px tall" -f `
            $squares.Count, $Menu.TileSize, $Menu.Width, $Menu.Height, $lowest, $Menu.Padding.Left, `
            [System.Windows.Forms.Screen]::FromControl($Menu).WorkingArea.Height)
        $offGrid = @($squares | Where-Object { $_.Width -ne $Menu.TileSize -or $_.Height -ne $Menu.TileSize -or $_.Bounds.Right -gt ($Menu.Width - [TileMenuStrip]::EdgePadding) })
        Write-PreviewLog "   squares off the grid: $($offGrid.Count)"

        # What one pulse frame costs through the menu's own paint code, against
        # repainting every row. The pulse runs about 11 times a second while the
        # menu is open. Painted into the kind of buffer a window paint uses, one
        # clip per animated row, because a menu that is not on screen does not
        # answer Update().
        $paintMethods = foreach ($name in "InvokePaintBackground", "InvokePaint") {
            [System.Windows.Forms.Control].GetMethod($name, [System.Reflection.BindingFlags]"Instance, NonPublic")
        }
        $screen = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
        $buffer = [System.Drawing.BufferedGraphicsManager]::Current.Allocate($screen, $Menu.ClientRectangle)
        $graphics = $buffer.Graphics
        $paintClip = {
            param([System.Drawing.Rectangle]$Clip)
            $graphics.SetClip($Clip)
            $paintArgs = [System.Windows.Forms.PaintEventArgs]::new($graphics, $Clip)
            foreach ($method in $paintMethods) { [void]$method.Invoke($Menu, @($Menu, $paintArgs)) }
            $paintArgs.Dispose()
        }
        $pulsing = @($Menu.Items | Where-Object { $_.Available -and [DarkThemeRenderer]::IsPulsingItem($_) })
        $frames = 20
        & $paintClip $Menu.ClientRectangle
        $timing = [System.Diagnostics.Stopwatch]::StartNew()
        foreach ($i in 1..$frames) { & $paintClip $Menu.ClientRectangle }
        $everyRowMs = $timing.Elapsed.TotalMilliseconds / $frames
        $timing.Restart()
        foreach ($i in 1..$frames) { foreach ($item in $pulsing) { & $paintClip $item.Bounds } }
        Write-PreviewLog ("   menu pulse frame: {0:N1} ms for {1} animated rows (repainting all {2} rows: {3:N1} ms)" -f `
            ($timing.Elapsed.TotalMilliseconds / $frames), $pulsing.Count, @($Menu.Items | Where-Object { $_.Available }).Count, $everyRowMs)

        # Repainting only the animated rows must leave the picture a full repaint
        # would: a row that animates without being one of them would stand still.
        $picture = {
            $bitmap = New-Object System.Drawing.Bitmap($Menu.Width, $Menu.Height)
            $target = [System.Drawing.Graphics]::FromImage($bitmap)
            $buffer.Render($target)
            $stream = New-Object System.IO.MemoryStream
            $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Bmp)
            $target.Dispose()
            $bitmap.Dispose()
            [Convert]::ToBase64String($stream.ToArray())
        }
        $still = & $picture
        [DarkThemeRenderer]::PulseFrame = 30
        foreach ($item in $pulsing) { & $paintClip $item.Bounds }
        $rowByRow = & $picture
        & $paintClip $Menu.ClientRectangle
        Write-PreviewLog ("   menu pulse frame is the picture of a full repaint: {0} (and differs from the still frame: {1})" -f `
            ($rowByRow -eq (& $picture)), ($rowByRow -ne $still))
        [DarkThemeRenderer]::PulseFrame = 0
        $buffer.Dispose()
        $screen.Dispose()

        $itemLines = foreach ($item in @($Menu.Items)) {
            "{0,-22} enabled={1,-5} visible={2,-5} bold={3,-5} name='{4}' tag='{5}' text='{6}'" -f `
                $item.GetType().Name, $item.Enabled, $item.Visible, ($item.Font -and $item.Font.Bold), `
                $item.AccessibleName, $item.Tag, $item.Text
        }
        Set-Content -Path (Join-Path $script:PreviewOutDir "menu-items.txt") -Value $itemLines -Encoding UTF8

        $flyoutIndex = 0
        foreach ($item in @($Menu.Items)) {
            if ($item -isnot [System.Windows.Forms.ToolStripMenuItem] -or -not $item.HasDropDownItems) { continue }
            if ($flyoutIndex -ge 6) { break }
            $flyoutIndex++
            $slug = ("$($item.Text)" -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant()
            if (-not $slug) { $slug = "item$flyoutIndex" }
            # A menu that is not the foreground window closes itself, and the
            # tray places a flyout against the open menu only.
            if (-not $Menu.Visible) {
                $Menu.Show((New-Object System.Drawing.Point(60, 60)))
                & $pump
            }
            $item.DropDown.Opacity = 0
            $item.Select()
            $item.ShowDropDown()
            & $pump
            if ($flyoutIndex -eq 1) { Save-PreviewControlImage -Control $Menu -Name "02-menu-row-selected" }
            if ($flyoutIndex -eq 3) {
                # Mouse events do not fire here, so call the hover handler the
                # way a pointer over the flyout's second row would.
                $hoverRow = @($item.DropDown.Items | Where-Object { $_.AccessibleName -eq "__profile_menu_item__" })[1]
                if ($hoverRow) {
                    $hoverRow.Select()
                    Set-TrayProfileHoverPreview -ProfileId "$($hoverRow.Tag)"
                    & $pump
                    Save-PreviewControlImage -Control $Menu -Name "02b-menu-hover-detail"
                    Save-PreviewControlImage -Control $item.DropDown -Name "03b-flyout-row-hovered"
                    Clear-TrayProfileHoverPreview
                }
            }
            Save-PreviewControlImage -Control $item.DropDown -Name ("03-flyout-{0:d2}-{1}" -f $flyoutIndex, $slug)
            Save-PreviewMenuWithFlyout -Menu $Menu -Flyout $item.DropDown -Name ("03c-menu-with-flyout-{0:d2}-{1}" -f $flyoutIndex, $slug)
            Write-PreviewLog ("   flyout {0}: mark size {1}, row height {2}" -f $slug, $item.DropDown.ImageScalingSize, $(if ($item.DropDown.Items.Count -gt 1) { $item.DropDown.Items[1].Height } else { 0 }))
            Write-PreviewLog ("   flyout {0}: opens {1} at {2} against its square at {3}" -f $slug, $item.DropDownDirection, $item.DropDown.Bounds, $Menu.RectangleToScreen($item.Bounds))
            $item.HideDropDown()
        }
        $Menu.Close()
        & $pump
    }

    Invoke-PreviewStep "actions flyout" {
        $Menu.Opacity = 0
        $Menu.Show((New-Object System.Drawing.Point(60, 60)))
        & $pump
        $actions = @($Menu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] -and $_.Text -eq "Actions" })[0]
        $actions.DropDown.Opacity = 0
        $actions.Select()
        $actions.ShowDropDown()
        & $pump
        $loadRow = @($actions.DropDownItems | Where-Object { $_.Text -eq "Background Load" })[0]
        if ($loadRow) { $loadRow.Select(); & $pump }
        else { Write-PreviewLog "Actions flyout has no Background Load row" }
        Save-PreviewControlImage -Control $actions.DropDown -Name "07-actions-flyout"
        Save-PreviewMenuWithFlyout -Menu $Menu -Flyout $actions.DropDown -Name "07c-menu-with-actions-flyout"
        Write-PreviewLog ("   actions flyout: opens {0} at {1} against its square at {2}" -f $actions.DropDownDirection, $actions.DropDown.Bounds, $Menu.RectangleToScreen($actions.Bounds))
        $backups = @($actions.DropDownItems | Where-Object { $_.Text -like "Backups (*" })[0]
        $backups.DropDown.Opacity = 0
        $backups.ShowDropDown()
        & $pump
        Save-PreviewControlImage -Control $backups.DropDown -Name "07b-backups-flyout"
        $backups.HideDropDown()
        $actions.HideDropDown()
        $settings = @($Menu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] -and $_.Text -eq "Settings" })[0]
        $settings.DropDown.Opacity = 0
        $settings.Select()
        $settings.ShowDropDown()
        & $pump
        Save-PreviewControlImage -Control $settings.DropDown -Name "07d-settings-flyout"
        $settings.HideDropDown()
        $Menu.Close()
        & $pump
    }

    Invoke-PreviewStep "background load panel" {
        # Fixed samples in the backend's `load --json` shape; generic names.
        $busy = @"
{"logical_cpus": 32, "cpu_percent": 90.2, "cores_in_use": 28.9, "ram_total_bytes": 34144000000, "ram_available_bytes": 2684000000,
 "process_count": 412, "unreadable_processes": 37, "game": {"pid": 4100, "image": "shooter.exe", "processes": 2},
 "groups": [
  {"image": "python.exe", "processes": 20, "cores": 22.04, "cpu_percent": 68.9, "tag": "protected", "started_by": "node.exe", "started_by_processes": 20},
  {"image": "shooter.exe", "processes": 2, "cores": 3.1, "cpu_percent": 9.7, "tag": "game", "started_by": "launcher.exe", "started_by_processes": 2},
  {"image": "chrome.exe", "processes": 34, "cores": 1.42, "cpu_percent": 4.4, "tag": "moved", "started_by": "explorer.exe", "started_by_processes": 34},
  {"image": "obs64.exe", "processes": 1, "cores": 0.61, "cpu_percent": 1.9, "tag": "moved", "started_by": "explorer.exe", "started_by_processes": 1},
  {"image": "MsMpEng.exe", "processes": 1, "cores": 0.48, "cpu_percent": 1.5, "tag": "protected", "started_by": "services.exe", "started_by_processes": 1},
  {"image": "Discord.exe", "processes": 6, "cores": 0.33, "cpu_percent": 1.0, "tag": "protected", "started_by": "explorer.exe", "started_by_processes": 6},
  {"image": "dwm.exe", "processes": 1, "cores": 0.29, "cpu_percent": 0.9, "tag": "protected", "started_by": "winlogon.exe", "started_by_processes": 1},
  {"image": "svchost.exe", "processes": 88, "cores": 0.2, "cpu_percent": 0.6, "tag": "protected", "started_by": "services.exe", "started_by_processes": 88},
  {"image": "System", "processes": 1, "cores": 0.18, "cpu_percent": 0.6, "tag": "protected", "started_by": null, "started_by_processes": 0},
  {"image": "Code.exe", "processes": 12, "cores": 0.12, "cpu_percent": 0.4, "tag": null, "started_by": "explorer.exe", "started_by_processes": 11},
  {"image": "explorer.exe", "processes": 1, "cores": 0.05, "cpu_percent": 0.2, "tag": null, "started_by": "userinit.exe", "started_by_processes": 1},
  {"image": "audiodg.exe", "processes": 1, "cores": 0.04, "cpu_percent": 0.1, "tag": "protected", "started_by": "svchost.exe", "started_by_processes": 1}
 ],
 "cue": {"notable": true, "text": "CPU 90% - python.exe x20 using 22 of 32 CPUs", "detail": "python.exe x20 using 22 of 32 CPUs", "image": "python.exe",
         "processes": 20, "cores": 22.04, "tag": "protected", "sustained_s": 24.0}}
"@
        $quiet = @"
{"logical_cpus": 32, "cpu_percent": 5.8, "cores_in_use": 1.9, "ram_total_bytes": 34144000000, "ram_available_bytes": 19870000000,
 "process_count": 297, "unreadable_processes": 31, "game": null,
 "groups": [
  {"image": "chrome.exe", "processes": 21, "cores": 0.64, "cpu_percent": 2.0, "tag": null, "started_by": "explorer.exe", "started_by_processes": 21},
  {"image": "dwm.exe", "processes": 1, "cores": 0.21, "cpu_percent": 0.7, "tag": "protected", "started_by": "winlogon.exe", "started_by_processes": 1},
  {"image": "svchost.exe", "processes": 81, "cores": 0.17, "cpu_percent": 0.5, "tag": "protected", "started_by": "services.exe", "started_by_processes": 81},
  {"image": "Discord.exe", "processes": 6, "cores": 0.09, "cpu_percent": 0.3, "tag": "protected", "started_by": "explorer.exe", "started_by_processes": 6},
  {"image": "explorer.exe", "processes": 1, "cores": 0.04, "cpu_percent": 0.1, "tag": null, "started_by": "userinit.exe", "started_by_processes": 1}
 ],
 "cue": {"notable": false, "text": "CPU 6% - chrome.exe x21 using 0.6 of 32 CPUs", "detail": "chrome.exe x21 using 0.6 of 32 CPUs", "image": "chrome.exe",
         "processes": 21, "cores": 0.64, "tag": null, "sustained_s": 0.0}}
"@
        $script:PreviewLoadSamples = @{ busy = ($busy | ConvertFrom-Json); quiet = ($quiet | ConvertFrom-Json) }
        foreach ($name in @("busy", "quiet")) {
            Show-BackgroundLoadPanel -Opacity 0
            & $pump
            Set-BackgroundLoadPanelSnapshot -Snapshot $script:PreviewLoadSamples[$name] -UpdatedAt (Get-Date -Year 2026 -Month 12 -Day 4 -Hour 14 -Minute 32 -Second 5)
            & $pump
            Save-PreviewControlImage -Control $script:BackgroundLoadForm -Name "08-background-load-$name"
            $script:BackgroundLoadForm.Close()
            & $pump
        }
    }

    Invoke-PreviewStep "report problem panel" {
        Show-ReportProblemPanel -Opacity 0
        & $pump
        Save-PreviewControlImage -Control $script:ReportPanelForm -Name "09-report-problem-empty"
        $script:ReportPanelState.Input.Text = "Picked the Overwatch profile and my second monitor went black for a few seconds. AMD 7800 XT."
        $script:ReportPanelState.Status.ForeColor = $script:Colors.AccentAmber
        $script:ReportPanelState.Status.Text = "Not sent. Couldn't reach the report service. Your report is saved as report-20261216-143205.txt."
        & $pump
        Save-PreviewControlImage -Control $script:ReportPanelForm -Name "09-report-problem-failed"
        $script:ReportPanelForm.Close()
        & $pump
    }

    Invoke-PreviewStep "footer load cue" {
        $Menu.Opacity = 0
        $Menu.Show((New-Object System.Drawing.Point(60, 60)))
        & $pump
        Update-MenuState
        Stop-TrayLoadCueWatch
        $strip = $script:statusBarItem
        $crop = New-Object System.Drawing.Rectangle(0, $strip.Bounds.Y, $Menu.Width, $strip.Bounds.Height)
        $ownText = $strip.Text
        Write-PreviewLog "   footer strip text: '$ownText' chips: '$($strip.AccessibleDescription)'"
        $ownChips = $strip.AccessibleDescription
        # The strip as this machine has it, then a full strip (a long status
        # with two chips), where the cue must not appear at all.
        foreach ($label in @("own", "full")) {
            if ($label -eq "full") {
                $strip.Text = "  Check manual settings: NVIDIA driver Low Latency Mode is not confirmed; expected On."
                $strip.AccessibleDescription = "ACTION|BACKUP"
            }
            foreach ($name in @("quiet", "busy")) {
                Set-TrayLoadCueFromSnapshot -Snapshot $script:PreviewLoadSamples[$name]
                & $pump
                Save-PreviewControlImage -Control $Menu -Name "09-footer-$label-text-$name" -Crop $crop
            }
        }
        $strip.Text = $ownText
        $strip.AccessibleDescription = $ownChips
        Set-TrayLoadCueFromSnapshot -Snapshot $null
        $Menu.Close()
        & $pump
    }

    Invoke-PreviewStep "load toast" {
        # The real watch raises the toast; only its sampling is replaced by
        # the busy sample (24 s notable, so past the 20 s threshold).
        $script:EnableBalloonNotifications = $true
        function script:Test-BackgroundLoadHelperRunning { param($Role) return $true }
        function script:Read-BackgroundLoadSnapshot { param($Role) return $script:PreviewLoadSamples.busy }
        function script:Stop-BackgroundLoadHelper { param($Role) }
        $script:BackgroundLoadSession = @{ GamePid = 4100; Starts = 1; Done = $false }
        Invoke-BackgroundLoadWatch
        if ($script:ActiveToasts.Count -gt 0) {
            Save-PreviewControlImage -Control $script:ActiveToasts[$script:ActiveToasts.Count - 1].Form -Name "10-toast-background-load"
        }
        else { Write-PreviewLog "background load toast was not shown" }
        Close-ThemedToast
        & $pump
        $script:BackgroundLoadSession = $null
    }

    Invoke-PreviewStep "quick panel" {
        $empty = Get-QuickPanelEmptyStatus
        Show-QuickPanel -Favorites $script:TrayConfig.favorites -Profiles $script:Profiles `
            -ActiveProfile $script:activeProfile `
            -ActivePendingApplyText (Get-ActiveProfilePendingApplyText) `
            -ActiveWindowsRestartText (Get-ActiveProfileRebootPendingText) `
            -ActiveVerificationText (Get-ActiveProfileVerificationInProgressText) `
            -ActiveManualStepText (Get-ActiveProfileManualStepText) `
            -EmptyMessage $empty.Message -EmptyProfileId $empty.ProfileId -OnApply { param($id) }
        Stop-QuickPanelFadeTimer
        Save-PreviewControlImage -Control $script:QuickPanelForm -Name "04-quick-panel"
        Close-QuickPanel
    }

    Invoke-PreviewStep "toasts" {
        $script:EnableBalloonNotifications = $true
        $samples = @(
            @{ Type = "Success"; Title = "Overwatch 2 - G-SYNC HDR Streaming"; Message = "Applied. HDR Streaming | Borderless VRR | Keeps OBS/Medal/Overlays." },
            @{ Type = "Warning"; Title = "Rivals 2 - G-SYNC HDR Streaming"; Message = "Applied. Check manual settings: NVIDIA driver Low Latency Mode is not confirmed; expected On." },
            @{ Type = "Error"; Title = "Fortnite - G-SYNC HDR"; Message = "Apply failed: G-SYNC is not reported as available on the primary display." },
            @{ Type = "Info"; Title = "computa"; Message = "Default profile ready. Open tray menu to apply." }
        )
        $index = 0
        foreach ($sample in $samples) {
            $index++
            # Profile toasts go through the tray's own Show-Notification with
            # the game visual, as a real apply does; the plain one does not.
            $sampleProfileId = if ($index -le 3) { "$script:activeProfile" } else { "" }
            if ($sampleProfileId -and $script:Profiles.Contains($sampleProfileId)) {
                $visual = Get-TrayProfileToastVisualArgs -ProfileId $sampleProfileId -Profile $script:Profiles[$sampleProfileId] -ActiveBadge
                Show-Notification @visual -Title $sample.Title -Message $sample.Message -Type $sample.Type -MetaText $sampleProfileId
            }
            else {
                Show-ThemedToast -Title $sample.Title -Message $sample.Message -Type $sample.Type -Duration 60000 -MetaText "preview"
            }
            if ($script:ActiveToasts.Count -gt 0) {
                $toast = $script:ActiveToasts[$script:ActiveToasts.Count - 1]
                Save-PreviewControlImage -Control $toast.Form -Name ("05-toast-{0}-{1}" -f $index, $sample.Type.ToLowerInvariant())
            }
            else { Write-PreviewLog "toast $($sample.Type) was queued, not shown" }
        }
        foreach ($toast in @($script:ActiveToasts)) { try { $toast.Form.Close() } catch {} }
    }

    Invoke-PreviewStep "settings" {
        Show-SettingsPanel -Config $script:TrayConfig -OnSave { param($config) }
        if ($script:SettingsForm) {
            Save-PreviewControlImage -Control $script:SettingsForm -Name "06-settings"
            $script:SettingsForm.Close()
        }
        else { Write-PreviewLog "settings form was not created" }
    }

    Write-PreviewLog "done"
}
'@
$capture = $capture.Replace("__OUTDIR__", $OutDir.Replace("'", "''"))
[System.IO.File]::WriteAllText($captureScript, $capture, (New-Object System.Text.UTF8Encoding($true)))

if ($CheckOnly) {
    Remove-Item -Path $sandbox -Recurse -Force -ErrorAction SilentlyContinue
    Write-Output "Preview sandbox patches apply cleanly."
    return
}

$stdout = Join-Path $OutDir "preview-stdout.txt"
$stderr = Join-Path $OutDir "preview-stderr.txt"
$process = Start-Process -FilePath "powershell.exe" `
    -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$trayScript`"", "-Hidden") `
    -WorkingDirectory $root -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr
if (-not $process.WaitForExit(120000)) {
    try { $process.Kill() } catch {}
    Write-Output "Preview run did not finish within 120 s and was stopped."
}

$log = Join-Path $OutDir "preview.log"
if (Test-Path $log) { Get-Content $log }
else {
    Write-Output "No preview.log was written; the sandboxed tray failed before capture."
    $trayLog = Join-Path $sandboxTemp "abso_tray.log"
    if (Test-Path $trayLog) { Get-Content $trayLog -Tail 25 }
    if (Test-Path $stderr) { Get-Content $stderr -Tail 25 }
}

$liveAfter = Get-LiveFileFingerprint
foreach ($path in $liveBefore.Keys) {
    if ($liveBefore[$path] -ne $liveAfter[$path]) {
        Write-Output "WARNING: a live tray file changed during the preview run: $path (the live tray may have written it itself; check before trusting this run)"
    }
}

if ($KeepSandbox) { Write-Output "Sandbox kept: $sandbox" }
else { Remove-Item -Path $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
