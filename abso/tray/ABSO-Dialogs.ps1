# ABSO-Dialogs.ps1 - Toasts, audit, folders, startup, backups, About & Load panels
# Dot-sourced by ABSO-Tray.ps1.

# ============================================================================
# NOTIFICATION SYSTEM
# ============================================================================

$script:EnableBalloonNotifications = $true
$script:NotificationTooltipRestoreTimer = $null
$script:NotificationTooltipRestoreDelayMs = 4500

function Set-NotifyIconTooltipText {
    param([AllowNull()][string]$Text)

    if (-not $script:notifyIcon) { return }

    $tooltipText = if ([string]::IsNullOrWhiteSpace($Text)) { "computa" } else { $Text.Trim() }
    if ($tooltipText.Length -gt 63) {
        $tooltipText = $tooltipText.Substring(0, 60) + "..."
    }
    $script:notifyIcon.Text = $tooltipText
}

function Get-TrayStateTooltipText {
    $activeRecord = Get-ActiveTrayProfileRecord
    if ($activeRecord.Id) {
        $profileName = if (
            $activeRecord.InCatalog -and
            $activeRecord.Profile -and
            -not [string]::IsNullOrWhiteSpace("$($activeRecord.Profile.Name)")
        ) {
            Format-TrayDisplayCopy -Text "$($activeRecord.Profile.Name)"
        }
        else {
            "$($activeRecord.DisplayName)"
        }
        $pendingApplyText = Get-ActiveProfilePendingApplyText
        $rebootPendingText = Get-ActiveProfileRebootPendingText
        if ($pendingApplyText) {
            if ($script:ActiveProfileVerificationStatus -eq "mismatch") {
                return "computa - Profile mismatch: $profileName"
            }
            return "computa - Pending profile fix: $profileName"
        }
        if ($rebootPendingText) {
            return "computa - Windows restart required: $profileName"
        }
        if (Get-ActiveProfileVerificationInProgressText) {
            return "computa - Checking profile state: $profileName"
        }
        if (Get-ActiveProfileManualStepText) {
            return "computa - Manual setup: $profileName"
        }
    }
    if ($activeRecord.Id -and $activeRecord.InCatalog) {
        $p = $activeRecord.Profile
        return "computa - $(Get-TrayProfileObjectDisplayName -Profile $p -Fallback $activeRecord.Id)"
    }
    if ($activeRecord.Id) {
        return "computa - Profile missing from current list: $($activeRecord.DisplayName)"
    }
    return "computa - Ready"
}

function Restore-TrayTooltipFromState {
    param([switch]$Force)

    if ($script:NotificationTooltipRestoreTimer -and -not $Force) { return }
    Set-NotifyIconTooltipText -Text (Get-TrayStateTooltipText)
}

function Stop-NotificationTooltipRestoreTimer {
    if ($script:NotificationTooltipRestoreTimer) {
        try { $script:NotificationTooltipRestoreTimer.Stop() } catch {}
        try { $script:NotificationTooltipRestoreTimer.Dispose() } catch {}
        $script:NotificationTooltipRestoreTimer = $null
    }
}

function Start-NotificationTooltipRestoreTimer {
    if (-not $script:notifyIcon) { return }
    Stop-NotificationTooltipRestoreTimer
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = $script:NotificationTooltipRestoreDelayMs
    $timer.Add_Tick({
        Stop-NotificationTooltipRestoreTimer
        Restore-TrayTooltipFromState -Force
    })
    $script:NotificationTooltipRestoreTimer = $timer
    $timer.Start()
}

function Set-TrayOperationTooltipText {
    param([AllowNull()][string]$Text)

    Stop-NotificationTooltipRestoreTimer
    Set-NotifyIconTooltipText -Text $Text
}

function Set-TransientNotificationTooltip {
    param(
        [string]$Title,
        [string]$Message
    )

    Set-NotifyIconTooltipText -Text "$Title - $Message"
    Start-NotificationTooltipRestoreTimer
}

function Show-TrayToast {
    param(
        [string]$Title = "computa",
        [string]$Message = "",
        [ValidateSet("Info","Warning","Error","Success")]
        [string]$Type = "Info",
        [int]$Duration = 4500,
        [string]$MetaText = "",
        [switch]$BypassDedup,
        [string]$ProfileGameGroup = "",
        [string]$ProfileCategory = "Other",
        [System.Drawing.Color]$ProfileColor = [System.Drawing.Color]::Empty,
        [switch]$ProfileActiveBadge,
        [string]$ProfileModeBadge = "",
        [switch]$ProfileFavoriteBadge,
        [string]$ActionName = "",
        [System.Drawing.Color]$ActionColor = [System.Drawing.Color]::Empty,
        [object[]]$ActionButtons = @()
    )

    Set-TransientNotificationTooltip -Title $Title -Message $Message

    if ($script:EnableBalloonNotifications) {
        Show-ThemedToast `
            -Title $Title `
            -Message $Message `
            -Type $Type `
            -Duration $Duration `
            -MetaText $MetaText `
            -BypassDedup:$BypassDedup `
            -ProfileGameGroup $ProfileGameGroup `
            -ProfileCategory $ProfileCategory `
            -ProfileColor $ProfileColor `
            -ProfileActiveBadge:$ProfileActiveBadge `
            -ProfileModeBadge $ProfileModeBadge `
            -ProfileFavoriteBadge:$ProfileFavoriteBadge `
            -ActionName $ActionName `
            -ActionColor $ActionColor `
            -ActionButtons @($ActionButtons)
    }
}

function Show-Notification {
    param(
        [string]$Title,
        [string]$Message,
        [ValidateSet("Info", "Warning", "Error", "Success")]
        [string]$Type = "Info",
        [string]$MetaText = "",
        [string]$ProfileGameGroup = "",
        [string]$ProfileCategory = "Other",
        [System.Drawing.Color]$ProfileColor = [System.Drawing.Color]::Empty,
        [switch]$ProfileActiveBadge,
        [string]$ProfileModeBadge = "",
        [switch]$ProfileFavoriteBadge,
        [string]$ActionName = "",
        [System.Drawing.Color]$ActionColor = [System.Drawing.Color]::Empty,
        [object[]]$ActionButtons = @()
    )

    # Pass Type through verbatim. Prior versions mapped Success -> Info,
    # which meant every "successful apply" toast was rendering as the
    # blue Info variant instead of the green phosphor Success accent.
    $toastType = if ($Type -in @("Info","Warning","Error","Success")) { $Type } else { "Info" }
    Show-TrayToast `
        -Title $Title `
        -Message $Message `
        -Type $toastType `
        -MetaText $MetaText `
        -ProfileGameGroup $ProfileGameGroup `
        -ProfileCategory $ProfileCategory `
        -ProfileColor $ProfileColor `
        -ProfileActiveBadge:$ProfileActiveBadge `
        -ProfileModeBadge $ProfileModeBadge `
        -ProfileFavoriteBadge:$ProfileFavoriteBadge `
        -ActionName $ActionName `
        -ActionColor $ActionColor `
        -ActionButtons @($ActionButtons)
}

function Get-TrayToastActionValue {
    param(
        [AllowNull()][object]$Action,
        [string[]]$Names
    )

    if (-not $Action) { return $null }
    foreach ($name in @($Names)) {
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        if ($Action -is [hashtable] -and $Action.ContainsKey($name)) {
            return $Action[$name]
        }
        $prop = $Action.PSObject.Properties[$name]
        if ($prop) { return $prop.Value }
    }
    return $null
}

function New-TrayToastActionButton {
    param(
        [AllowNull()][string]$Kind,
        [AllowNull()][string]$Label,
        [AllowNull()][string]$ProfileName = "",
        [AllowNull()][string]$Executable = "",
        [AllowNull()][string]$Text = "",
        [AllowNull()][string]$Uri = ""
    )

    $safeKind = if ([string]::IsNullOrWhiteSpace($Kind)) { "" } else { "$Kind".Trim().ToLowerInvariant() }
    $safeLabel = if ([string]::IsNullOrWhiteSpace($Label)) { "" } else { "$Label".Trim() }
    if ([string]::IsNullOrWhiteSpace($safeKind) -or [string]::IsNullOrWhiteSpace($safeLabel)) {
        return $null
    }

    if ($safeKind -notin @(
        "open_nvidia_profile_inspector",
        "open_nvidia_control_panel",
        "copy_text",
        "open_windows_settings"
    )) {
        return $null
    }

    return [pscustomobject]@{
        Kind = $safeKind
        Type = $safeKind
        Label = $safeLabel
        ProfileName = if ([string]::IsNullOrWhiteSpace($ProfileName)) { "" } else { "$ProfileName".Trim() }
        Executable = if ([string]::IsNullOrWhiteSpace($Executable)) { "" } else { "$Executable".Trim() }
        Text = if ([string]::IsNullOrWhiteSpace($Text)) { "" } else { "$Text".Trim() }
        Uri = if ([string]::IsNullOrWhiteSpace($Uri)) { "" } else { "$Uri".Trim() }
    }
}

function Add-TrayToastActionButton {
    param(
        [System.Collections.Generic.List[object]]$Target,
        [AllowNull()][object]$Button
    )

    if (-not $Target -or -not $Button) { return }
    if ($Target.Count -ge 2) { return }

    $kind = Get-TrayToastActionValue -Action $Button -Names @("Kind", "kind", "Type", "type")
    $label = Get-TrayToastActionValue -Action $Button -Names @("Label", "label")
    $profileName = Get-TrayToastActionValue -Action $Button -Names @("ProfileName", "profile_name")
    $executable = Get-TrayToastActionValue -Action $Button -Names @("Executable", "executable")
    $text = Get-TrayToastActionValue -Action $Button -Names @("Text", "text")
    $uri = Get-TrayToastActionValue -Action $Button -Names @("Uri", "uri")
    $key = @("$kind", "$label", "$profileName", "$executable", "$text", "$uri") -join "|"

    foreach ($existing in @($Target)) {
        $existingKey = @(
            "$(Get-TrayToastActionValue -Action $existing -Names @("Kind", "kind", "Type", "type"))",
            "$(Get-TrayToastActionValue -Action $existing -Names @("Label", "label"))",
            "$(Get-TrayToastActionValue -Action $existing -Names @("ProfileName", "profile_name"))",
            "$(Get-TrayToastActionValue -Action $existing -Names @("Executable", "executable"))",
            "$(Get-TrayToastActionValue -Action $existing -Names @("Text", "text"))",
            "$(Get-TrayToastActionValue -Action $existing -Names @("Uri", "uri"))"
        ) -join "|"
        if ($existingKey -eq $key) { return }
    }

    [void]$Target.Add($Button)
}

function Set-TrayClipboardText {
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    try {
        [System.Windows.Forms.Clipboard]::SetText("$Text")
        return $true
    }
    catch {
        Write-TrayLog "Clipboard write failed: $($_.Exception.Message)" -Level "WARN"
        return $false
    }
}

function Find-NvidiaProfileInspectorPath {
    # Elevated tray: search ONLY trusted install/Program Files locations, never
    # arbitrary current working directory or user-writable $HOME/$LOCALAPPDATA paths.
    $candidates = [System.Collections.Generic.List[string]]::new()

    foreach ($path in @(
        (Join-Path $PSScriptRoot "tools\npi\nvidiaProfileInspector.exe")
    )) {
        if (-not [string]::IsNullOrWhiteSpace($path)) { [void]$candidates.Add($path) }
    }

    try {
        $scriptParent = Split-Path -Path $PSScriptRoot -Parent
        if ($scriptParent) {
            [void]$candidates.Add((Join-Path $scriptParent "tools\npi\nvidiaProfileInspector.exe"))
        }
    } catch {}

    if ($script:ProjectRoot) {
        foreach ($relative in @(
            "tools\npi\nvidiaProfileInspector.exe",
            "tools\nvidiaProfileInspector.exe"
        )) {
            [void]$candidates.Add((Join-Path $script:ProjectRoot $relative))
        }
    }

    if ($env:ProgramFiles) {
        [void]$candidates.Add((Join-Path $env:ProgramFiles "computa\tools\npi\nvidiaProfileInspector.exe"))
        [void]$candidates.Add((Join-Path $env:ProgramFiles "nvidiaProfileInspector\nvidiaProfileInspector.exe"))
    }
    if (${env:ProgramFiles(x86)}) {
        [void]$candidates.Add((Join-Path ${env:ProgramFiles(x86)} "nvidiaProfileInspector\nvidiaProfileInspector.exe"))
    }

    foreach ($candidate in @($candidates)) {
        try {
            if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                return (Resolve-Path -LiteralPath $candidate).Path
            }
        } catch {}
    }
    return $null
}

function Open-NvidiaControlPanelFromToast {
    $candidates = [System.Collections.Generic.List[string]]::new()
    if ($env:ProgramFiles) {
        [void]$candidates.Add((Join-Path $env:ProgramFiles "NVIDIA Corporation\Control Panel Client\nvcplui.exe"))
    }
    if (${env:ProgramFiles(x86)}) {
        [void]$candidates.Add((Join-Path ${env:ProgramFiles(x86)} "NVIDIA Corporation\Control Panel Client\nvcplui.exe"))
    }

    foreach ($candidate in @($candidates)) {
        try {
            if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                Start-Process -FilePath $candidate
                return $true
            }
        } catch {}
    }

    try {
        Start-Process -FilePath "nvcplui.exe"
        return $true
    } catch {}

    try {
        Start-Process -FilePath "ms-settings:display-advancedgraphics"
        return $true
    } catch {}

    return $false
}

function Open-NvidiaProfileInspectorFromToast {
    param(
        [AllowNull()][string]$ProfileName,
        [AllowNull()][string]$Executable
    )

    $clipboardLines = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($ProfileName)) {
        [void]$clipboardLines.Add("NVIDIA profile: $($ProfileName.Trim())")
    }
    if (-not [string]::IsNullOrWhiteSpace($Executable)) {
        [void]$clipboardLines.Add("Executable: $($Executable.Trim())")
    }
    $copied = $false
    if ($clipboardLines.Count -gt 0) {
        $copied = Set-TrayClipboardText -Text ($clipboardLines -join [Environment]::NewLine)
    }

    $npiPath = Find-NvidiaProfileInspectorPath
    if ($npiPath) {
        try {
            Start-Process -FilePath $npiPath -WorkingDirectory (Split-Path -LiteralPath $npiPath -Parent)
            $message = if ($copied) {
                "NPI opened. Profile and EXE were copied for the manual binding step."
            }
            else {
                "NPI opened. Add the game EXE to the NVIDIA profile, then apply again."
            }
            Show-Notification -Title "Manual NVIDIA step" -Message $message -Type "Info" -ActionName "NVIDIA" -ActionColor $script:Colors.AccentGreen
            return
        }
        catch {
            Write-TrayLog "Failed to open NPI from toast: $($_.Exception.Message)" -Level "WARN"
        }
    }

    if (Open-NvidiaControlPanelFromToast) {
        $message = if ($copied) {
            "NPI was not found. Opened NVIDIA settings instead; profile and EXE were copied."
        }
        else {
            "NPI was not found. Opened NVIDIA settings instead."
        }
        Show-Notification -Title "Manual NVIDIA step" -Message $message -Type "Warning" -ActionName "NVIDIA" -ActionColor $script:Colors.AccentAmber
        return
    }

    Show-Notification -Title "Manual NVIDIA step" -Message "NPI was not found and NVIDIA settings did not open. Install NPI, then apply again." -Type "Warning" -ActionName "NVIDIA" -ActionColor $script:Colors.AccentAmber
}

function Invoke-TrayToastAction {
    param([AllowNull()][object]$Action)

    if (-not $Action) { return }
    $kind = Get-TrayToastActionValue -Action $Action -Names @("Kind", "kind", "type", "Type")
    $kind = if ([string]::IsNullOrWhiteSpace($kind)) { "" } else { "$kind".Trim().ToLowerInvariant() }
    $profileName = Get-TrayToastActionValue -Action $Action -Names @("ProfileName", "profile_name")
    $executable = Get-TrayToastActionValue -Action $Action -Names @("Executable", "executable")

    switch ($kind) {
        "open_nvidia_profile_inspector" {
            Write-TrayLog "Toast action: open NVIDIA Profile Inspector"
            Open-NvidiaProfileInspectorFromToast -ProfileName "$profileName" -Executable "$executable"
        }
        "open_nvidia_control_panel" {
            Write-TrayLog "Toast action: open NVIDIA settings"
            if (-not (Open-NvidiaControlPanelFromToast)) {
                Show-Notification -Title "NVIDIA settings" -Message "NVIDIA settings did not open." -Type "Warning" -ActionName "NVIDIA" -ActionColor $script:Colors.AccentAmber
            }
        }
        "copy_text" {
            $text = Get-TrayToastActionValue -Action $Action -Names @("Text", "text")
            if ([string]::IsNullOrWhiteSpace($text)) { $text = "$executable" }
            if (Set-TrayClipboardText -Text "$text") {
                Show-Notification -Title "Copied" -Message "Copied to clipboard." -Type "Success" -ActionName "Copy" -ActionColor $script:Colors.AccentGreen
            }
        }
        "open_windows_settings" {
            $uri = Get-TrayToastActionValue -Action $Action -Names @("Uri", "uri")
            if (-not [string]::IsNullOrWhiteSpace($uri) -and "$uri" -like "ms-settings:*") {
                Write-TrayLog "Toast action: open Windows settings $uri"
                Start-Process -FilePath "$uri"
            }
        }
        default {
            Write-TrayLog "Ignored unsupported toast action kind: $kind" -Level "WARN"
        }
    }
}


# ============================================================================
# ACTIONS
# ============================================================================

$script:AuditProc = $null
$script:AuditPollTimer = $null
$script:AuditOutputFile = $null
$script:AuditErrorFile = $null
$script:AuditStartedAt = $null

function Set-TrayAuditStatusItem {
    param(
        [string]$Text,
        [System.Drawing.Color]$Color,
        [string]$ChipText = "AUDIT",
        [switch]$IssueBadge
    )

    if (-not $script:auditStatusItem) { return }

    $script:auditStatusItem.Text = $Text
    $script:auditStatusItem.ForeColor = $Color
    $script:auditStatusItem.AccessibleName = "__status_bar__"
    $script:auditStatusItem.AccessibleDescription = if ([string]::IsNullOrWhiteSpace($ChipText)) { "AUDIT" } else { $ChipText }
    Set-MenuItemImageSafe -Item $script:auditStatusItem -NewImage (
        New-AuditStatusBitmap -Color $script:auditStatusItem.ForeColor -IssueBadge:$IssueBadge
    )
    $script:auditStatusItem.Visible = $true
}

function Test-AuditInFlight {
    if (-not $script:AuditProc) { return $false }
    try {
        return (-not $script:AuditProc.HasExited)
    }
    catch {
        return $false
    }
}

function Stop-AuditRuntime {
    param([switch]$KillProcess)

    if ($script:AuditPollTimer) {
        try { $script:AuditPollTimer.Stop() } catch {}
        try { $script:AuditPollTimer.Dispose() } catch {}
        $script:AuditPollTimer = $null
    }
    if ($script:AuditProc) {
        try {
            if ($KillProcess -and -not $script:AuditProc.HasExited) {
                $script:AuditProc.Kill()
            }
        } catch {}
        try { $script:AuditProc.Dispose() } catch {}
        $script:AuditProc = $null
    }
    foreach ($path in @($script:AuditOutputFile, $script:AuditErrorFile)) {
        if ($path) { Remove-Item $path -Force -ErrorAction SilentlyContinue }
    }
    $script:AuditOutputFile = $null
    $script:AuditErrorFile = $null
    $script:AuditStartedAt = $null
}

function Complete-AuditIfReady {
    $proc = $script:AuditProc
    if (-not $proc) {
        Stop-AuditRuntime
        return
    }

    $elapsedSeconds = if ($script:AuditStartedAt) {
        ([DateTime]::UtcNow - $script:AuditStartedAt).TotalSeconds
    }
    else {
        0
    }
    if (-not $proc.HasExited -and $elapsedSeconds -lt 60) {
        return
    }

    try {
        if ($script:AuditPollTimer) {
            $script:AuditPollTimer.Stop()
        }

        if (-not $proc.HasExited) {
            try { $proc.Kill() } catch {}
            throw "audit timed out after 60s"
        }

        $exitCode = $proc.ExitCode
        $rawOutput = Get-Content $script:AuditOutputFile -Raw -ErrorAction SilentlyContinue
        $errOutput = Get-Content $script:AuditErrorFile -Raw -ErrorAction SilentlyContinue
        if ($errOutput) { Write-TrayLog "Audit CLI stderr: $errOutput" -Level "WARN" }
        if ($null -ne $exitCode -and $exitCode -ne 0) {
            throw "audit exited $exitCode"
        }

        if (-not $rawOutput) {
            Show-Notification -Title "computa Audit" -Message "Audit failed: runtime returned no status" -Type "Error" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
            Set-IconState -State "Error"
            Set-TrayAuditStatusItem -Text "Audit Failed" -Color $script:Colors.AccentAmber -ChipText "AUDIT|FAIL" -IssueBadge
            $script:LastAction = "Audit failed: runtime returned no status"
            return
        }

        $json = Invoke-JsonSafe -Text $rawOutput -Source 'Audit'
        if ($null -eq $json) {
            Show-Notification -Title "computa Audit" -Message "Audit failed: runtime status unreadable" -Type "Error" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
            Set-IconState -State "Error"
            Set-TrayAuditStatusItem -Text "Audit Failed" -Color $script:Colors.AccentAmber -ChipText "AUDIT|FAIL" -IssueBadge
            $script:LastAction = "Audit failed: runtime status unreadable"
            return
        }
        if (-not $json.success -or -not $json.data) {
            $auditError = if ($json.error) { "$($json.error)" } else { "runtime status unreadable" }
            Show-Notification -Title "computa Audit" -Message "Audit failed: $auditError" -Type "Error" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
            Set-IconState -State "Error"
            Set-TrayAuditStatusItem -Text "Audit Failed" -Color $script:Colors.AccentAmber -ChipText "AUDIT|FAIL" -IssueBadge
            $script:LastAction = "Audit failed: $auditError"
            return
        }

        $issues = if ($json.data -is [System.Array]) { @($json.data) } else { @($json.data.issues) }
        $issueCount = if ($issues) { $issues.Count } else { 0 }
        $script:AuditIssueCount = $issueCount

        if ($issueCount -eq 0) {
            Show-Notification -Title "computa Audit" -Message "No issues detected by the current audit scope." -Type "Success" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
            $auditActionMessage = "Audit clean: no issues in scope"
            Set-IconState -State $(if ($script:activeProfile) { "Active" } else { "Idle" })
        }
        else {
            $auditIssueLabel = if ($issueCount -eq 1) { "issue" } else { "issues" }
            $auditStatusLabel = if ($issueCount -eq 1) { "Issue Found" } else { "Issues Found" }
            $issueIndex = 0
            foreach ($issue in @($issues)) {
                $issueIndex += 1
                $issueText = if ($issue -is [string]) {
                    "$issue"
                }
                elseif ($issue.message) {
                    if ($issue.details) { "$($issue.message): $($issue.details)" } else { "$($issue.message)" }
                }
                else {
                    try { $issue | ConvertTo-Json -Depth 5 -Compress } catch { "$issue" }
                }
                Write-TrayLog "Audit issue ${issueIndex}/${issueCount}: $(Format-TrayUserFacingText -Text $issueText)" -Level "WARN"
            }
            Show-Notification -Title "computa Audit" -Message "$issueCount $auditIssueLabel found. See tray log for details." -Type "Warning" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
            $auditActionMessage = "Audit ${auditIssueLabel} found: $issueCount"
            Set-IconState -State "Warning"
        }

        if ($script:auditStatusItem) {
            if ($issueCount -gt 0) {
                Set-TrayAuditStatusItem `
                    -Text "${auditStatusLabel}: $issueCount" `
                    -Color ([System.Drawing.Color]::FromArgb(255, 245, 184, 64)) `
                    -ChipText "AUDIT|ISSUES" `
                    -IssueBadge
            }
            else {
                Set-TrayAuditStatusItem -Text "No Issues In Scope" -Color $script:Colors.AccentGreen -ChipText "AUDIT|CLEAN"
            }
        }

        $script:LastAction = $auditActionMessage
    }
    catch {
        Write-TrayLog "Audit failed: $($_.Exception.Message)" -Level "ERROR"
        Show-Notification -Title "computa" -Message "Audit failed: $($_.Exception.Message)" -Type "Error" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
        Set-IconState -State "Error"
        Set-TrayAuditStatusItem -Text "Audit Failed" -Color $script:Colors.AccentAmber -ChipText "AUDIT|FAIL" -IssueBadge
        $script:LastAction = "Audit failed: $($_.Exception.Message)"
    }
    finally {
        $script:LastActionTime = Get-Date
        Stop-AuditRuntime
        Update-MenuState
    }
}

function Run-Audit {
    if (Test-AuditInFlight) {
        Show-Notification -Title "computa Audit" -Message "Audit is already running." -Type "Info" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
        Set-TrayLastAction -Message "Audit already running"
        Update-MenuState
        return
    }

    Write-TrayLog "Running audit..."
    Set-IconState -State "Applying"
    Set-TrayOperationTooltipText -Text "computa - Running Audit..."
    $script:LastAction = "Audit running"
    $script:LastActionTime = Get-Date
    Set-TrayAuditStatusItem -Text "Audit Running" -Color $script:Colors.AccentBlue -ChipText "AUDIT|RUN"
    Update-MenuState

    try {
        $script:AuditOutputFile = [System.IO.Path]::GetTempFileName()
        $script:AuditErrorFile = "$($script:AuditOutputFile).err"
        $script:AuditStartedAt = [DateTime]::UtcNow
        $script:AuditProc = Start-Process -FilePath $script:PythonExe -ArgumentList (Get-AbsoBackendArgs -CommandArgs @("audit", "--json")) `
            -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
            -RedirectStandardOutput $script:AuditOutputFile -RedirectStandardError $script:AuditErrorFile
        # PS 5.1: cache the handle now or .ExitCode reads $null after exit.
        if ($script:AuditProc) { $null = $script:AuditProc.Handle }

        $pollTimer = New-Object System.Windows.Forms.Timer
        $pollTimer.Interval = 400
        $pollTimer.Add_Tick({ Complete-AuditIfReady })
        $script:AuditPollTimer = $pollTimer
        $pollTimer.Start()
    }
    catch {
        Write-TrayLog "Audit failed: $($_.Exception.Message)" -Level "ERROR"
        Show-Notification -Title "computa" -Message "Audit failed: $($_.Exception.Message)" -Type "Error" -ActionName "Audit" -ActionColor $script:Colors.AccentBlue
        Set-IconState -State "Error"
        Set-TrayAuditStatusItem -Text "Audit Failed" -Color $script:Colors.AccentAmber -ChipText "AUDIT|FAIL" -IssueBadge
        $script:LastAction = "Audit failed: $($_.Exception.Message)"
        $script:LastActionTime = Get-Date
        Stop-AuditRuntime -KillProcess
        Update-MenuState
    }
}

function Open-BackupsFolder {
    $backupsPath = Get-BackupPath
    if (Test-Path $backupsPath) {
        try {
            Start-Process "explorer.exe" -ArgumentList $backupsPath -ErrorAction Stop
            Set-TrayLastAction -Message "Opened backups folder"
            Update-MenuState
        }
        catch {
            Write-TrayLog "Failed to open backups folder: $($_.Exception.Message)" -Level "ERROR"
            Show-Notification -Title "computa" -Message "Failed to open backups folder: $($_.Exception.Message)" -Type "Error" -ActionName "Folder" -ActionColor $script:Colors.AccentPurple
            Set-TrayLastAction -Message "Open backups failed: $($_.Exception.Message)"
            Update-MenuState
        }
    }
    else {
        Show-Notification -Title "computa" -Message "Current backups folder not found. Applying a profile creates it." -Type "Info" -ActionName "Backups" -ActionColor $script:Colors.AccentPurple
        Set-TrayLastAction -Message "Current backups folder not found"
        Update-MenuState
    }
}

function Open-LogFile {
    try {
        if (-not (Test-Path $script:LogFile)) {
            Write-TrayLog "Tray log file created for manual view request"
        }
        Start-Process "notepad.exe" -ArgumentList "`"$($script:LogFile)`"" -ErrorAction Stop
        Set-TrayLastAction -Message "Opened tray log file"
        Update-MenuState
    }
    catch {
        Write-TrayLog "Failed to open tray log file: $($_.Exception.Message)" -Level "ERROR"
        Show-Notification -Title "computa" -Message "Failed to open tray log: $($_.Exception.Message)" -Type "Error" -ActionName "Log" -ActionColor $script:Colors.TextDim
        Set-TrayLastAction -Message "Open tray log failed: $($_.Exception.Message)"
        Update-MenuState
    }
}

function Get-TrayConfigDir {
    $appDataRoot = if ($env:APPDATA) {
        $env:APPDATA
    }
    else {
        [Environment]::GetFolderPath("ApplicationData")
    }
    return (Join-Path $appDataRoot "ABSO")
}

function Open-ConfigFolder {
    try {
        $configDir = Get-TrayConfigDir
        if (-not (Test-Path $configDir)) {
            New-Item -Path $configDir -ItemType Directory -Force | Out-Null
        }
        Start-Process "explorer.exe" -ArgumentList "`"$configDir`"" -ErrorAction Stop
        Set-TrayLastAction -Message "Opened tray settings folder"
        Update-MenuState
    }
    catch {
        Write-TrayLog "Failed to open tray settings folder: $($_.Exception.Message)" -Level "ERROR"
        Show-Notification -Title "computa" -Message "Failed to open tray settings folder: $($_.Exception.Message)" -Type "Error" -ActionName "Folder" -ActionColor $script:Colors.TextDim
        Set-TrayLastAction -Message "Open tray settings failed: $($_.Exception.Message)"
        Update-MenuState
    }
}

function Open-RuntimeFolder {
    try {
        $runtimeDir = Get-InstalledAppRoot
        if (-not (Test-Path $runtimeDir)) {
            New-Item -Path $runtimeDir -ItemType Directory -Force | Out-Null
        }
        Start-Process "explorer.exe" -ArgumentList "`"$runtimeDir`"" -ErrorAction Stop
        Set-TrayLastAction -Message "Opened installed runtime folder"
        Update-MenuState
    }
    catch {
        Write-TrayLog "Failed to open installed runtime folder: $($_.Exception.Message)" -Level "ERROR"
        Show-Notification -Title "computa" -Message "Failed to open runtime folder: $($_.Exception.Message)" -Type "Error" -ActionName "Folder" -ActionColor $script:Colors.TextDim
        Set-TrayLastAction -Message "Open runtime folder failed: $($_.Exception.Message)"
        Update-MenuState
    }
}

function Open-ProfilesFolder {
    try {
        $profilesDir = Join-Path $env:USERPROFILE ".abso\profiles"
        if (-not (Test-Path $profilesDir)) {
            New-Item -ItemType Directory -Path $profilesDir -Force | Out-Null
        }
        Start-Process "explorer.exe" -ArgumentList "`"$profilesDir`"" -ErrorAction Stop
        Set-TrayLastAction -Message "Opened user profiles folder"
        Update-MenuState
    }
    catch {
        Write-TrayLog "Failed to open user profiles folder: $($_.Exception.Message)" -Level "ERROR"
        Show-Notification -Title "computa" -Message "Failed to open profiles folder: $($_.Exception.Message)" -Type "Error" -ActionName "Folder" -ActionColor $script:Colors.TextDim
        Set-TrayLastAction -Message "Open profiles folder failed: $($_.Exception.Message)"
        Update-MenuState
    }
}

function Get-InstalledAppRoot {
    $localRoot = if ($env:LOCALAPPDATA) {
        $env:LOCALAPPDATA
    }
    else {
        Join-Path $env:USERPROFILE "AppData\Local"
    }
    return (Join-Path $localRoot "AdaptiveBattleStationOptimizer")
}

function Get-InstalledTrayDir {
    return (Join-Path (Get-InstalledAppRoot) "abso\tray")
}

function Test-StartupStringContainsLiteral {
    param(
        [string]$Text,
        [string]$Needle
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or [string]::IsNullOrWhiteSpace($Needle)) {
        return $false
    }

    return ($Text.IndexOf($Needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
}

function Get-StartupStatusFallback {
    param([string]$InstallScript)

    $legacyShortcutPath = [System.IO.Path]::Combine(
        [Environment]::GetFolderPath("Startup"),
        "ABSO-Tray.lnk"
    )
    $trayDir = if (-not [string]::IsNullOrWhiteSpace($InstallScript)) {
        try { Split-Path -Parent $InstallScript } catch { $script:ScriptDir }
    }
    else {
        $script:ScriptDir
    }
    $expectedLauncherPath = Join-Path $trayDir "ABSO-StartupLaunch.ps1"
    $expectedVbsPath = Join-Path $trayDir "ABSO-Tray.vbs"
    $shortcutInstalled = Test-Path $legacyShortcutPath
    $taskName = "ABSO-Tray-Startup"
    $taskInstalled = $false
    $taskEnabled = $false
    $actionExecute = $null
    $actionArguments = $null
    $actionPathCurrent = $false

    $task = $null
    try {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    }
    catch {
        Write-TrayLog "Startup fallback scheduled-task probe failed: $($_.Exception.Message)" -Level "WARN"
    }

    if ($task) {
        $taskInstalled = $true
        $taskEnabled = [bool]$task.Settings.Enabled
        $action = @($task.Actions) | Select-Object -First 1
        $actionExecute = if ($action) { "$($action.Execute)" } else { $null }
        $actionArguments = if ($action) { "$($action.Arguments)" } else { $null }
        $actionUsesLauncher = Test-StartupStringContainsLiteral -Text $actionArguments -Needle $expectedLauncherPath
        $actionUsesVbs = Test-StartupStringContainsLiteral -Text $actionArguments -Needle $expectedVbsPath
        $actionPathCurrent = [bool]($actionUsesLauncher -or $actionUsesVbs)
    }

    $taskUsable = ($taskInstalled -and $taskEnabled)
    $mode = if ($taskUsable) {
        "scheduled_task"
    }
    elseif ($shortcutInstalled) {
        "startup_shortcut"
    }
    else {
        "none"
    }

    return [PSCustomObject]@{
        installed                = ($taskUsable -or $shortcutInstalled)
        mode                     = $mode
        task_installed           = $taskInstalled
        task_enabled             = $taskEnabled
        task_action_execute      = $actionExecute
        task_action_arguments    = $actionArguments
        task_action_path_current = $actionPathCurrent
        shortcut_installed       = $shortcutInstalled
        task_name                = $taskName
        shortcut_path            = $legacyShortcutPath
        vbs_path                 = $expectedVbsPath
        launcher_path            = $expectedLauncherPath
    }
}

function Invoke-StartupInstallerJson {
    param(
        [string]$ScriptPath,
        [string[]]$CommandArgs,
        [int]$TimeoutSeconds = 30,
        [string]$Source = "StartupInstaller"
    )

    if ([string]::IsNullOrWhiteSpace($ScriptPath) -or -not (Test-Path $ScriptPath)) {
        throw "startup installer script not found"
    }

    $stdoutPath = [System.IO.Path]::GetTempFileName()
    $stderrPath = "$stdoutPath.err"
    $proc = $null
    try {
        $psArgs = @(
            "-NoProfile",
            "-ExecutionPolicy", "Bypass",
            "-File", "`"$ScriptPath`""
        ) + @($CommandArgs)

        $proc = Start-Process -FilePath "powershell.exe" -ArgumentList $psArgs `
            -NoNewWindow -PassThru `
            -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        # PS 5.1: cache the handle now or .ExitCode reads $null after the child
        # exits. This made every startup-status call fall back with
        # "empty/bad JSON or exit code " even though the installer succeeded.
        if ($proc) { $null = $proc.Handle }

        $timeoutMs = [Math]::Max(1, $TimeoutSeconds) * 1000
        $completed = $proc.WaitForExit($timeoutMs)
        if (-not $completed -or -not $proc.HasExited) {
            try { $proc.Kill() } catch {}
            throw "$Source timed out after ${TimeoutSeconds}s"
        }
        # Parameterless WaitForExit finalizes redirected output after the
        # timed wait so short reads cannot hand back a truncated payload.
        $proc.WaitForExit()

        $exitCode = $proc.ExitCode
        $raw = Get-Content $stdoutPath -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content $stderrPath -Raw -ErrorAction SilentlyContinue
        if ($stderr) { Write-TrayLog "$Source stderr: $stderr" -Level "WARN" }
        $payload = if ($raw) { Invoke-JsonSafe -Text $raw -Source $Source } else { $null }

        return [PSCustomObject]@{
            ExitCode = $exitCode
            Raw = $raw
            Payload = $payload
        }
    }
    finally {
        if ($proc) {
            try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
            try { $proc.Dispose() } catch {}
        }
        Remove-Item $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

function Get-StartupStatus {
    $installScript = Join-Path $script:ScriptDir "Install-Startup.ps1"

    if (-not (Test-Path $installScript)) {
        return (Get-StartupStatusFallback -InstallScript $installScript)
    }

    try {
        $result = Invoke-StartupInstallerJson -ScriptPath $installScript -CommandArgs @("-Status", "-Json") -TimeoutSeconds 15 -Source "StartupStatus"
        if (($result.ExitCode -eq 0 -or $null -eq $result.ExitCode) -and $result.Payload) {
            return $result.Payload
        }

        Write-TrayLog "Get-StartupStatus fallback: installer returned empty/bad JSON or exit code $($result.ExitCode)" -Level "WARN"
    }
    catch {
        Write-TrayLog "Get-StartupStatus failed: $($_.Exception.Message)" -Level "WARN"
    }

    return (Get-StartupStatusFallback -InstallScript $installScript)
}

function Get-InstalledStartupStatus {
    $installedScript = Join-Path (Get-InstalledTrayDir) "Install-Startup.ps1"
    if (-not (Test-Path $installedScript)) {
        return $null
    }

    try {
        $result = Invoke-StartupInstallerJson -ScriptPath $installedScript -CommandArgs @("-Status", "-Json") -TimeoutSeconds 15 -Source "InstalledStartupStatus"
        if (($result.ExitCode -eq 0 -or $null -eq $result.ExitCode) -and $result.Payload) {
            return $result.Payload
        }
        Write-TrayLog "Installed startup status check returned empty/bad JSON or exit code $($result.ExitCode)" -Level "WARN"
    }
    catch {
        Write-TrayLog "Installed startup status check failed: $($_.Exception.Message)" -Level "WARN"
    }

    return (Get-StartupStatusFallback -InstallScript $installedScript)
}

function Repair-StartupRegistration {
    param([switch]$Force)

    $installedScript = Join-Path (Get-InstalledTrayDir) "Install-Startup.ps1"
    if (-not (Test-Path $installedScript)) {
        Write-TrayLog "Startup repair skipped: installed startup script not found at $installedScript" -Level "WARN"
        return $false
    }

    $before = Get-InstalledStartupStatus
    if ((-not $Force) -and $before -and $before.task_action_path_current) {
        Write-TrayLog "Startup repair skipped: scheduled task already points at installed tray assets"
        return $true
    }

    try {
        $result = Invoke-StartupInstallerJson -ScriptPath $installedScript -CommandArgs @("-Install", "-Json") -TimeoutSeconds 120 -Source "StartupRepair"
        if ($null -ne $result.ExitCode -and $result.ExitCode -ne 0) {
            throw "Installer exit code $($result.ExitCode). Output: $($result.Raw)"
        }

        $after = Get-InstalledStartupStatus
        $repaired = [bool]($after -and $after.installed -and $after.task_action_path_current)
        if ($repaired) {
            Write-TrayLog "Startup repair completed: scheduled task now points at installed tray assets"
            try { Set-StartupMenuState -StartupStatus (Get-StartupStatus) } catch {}
            return $true
        }

        Write-TrayLog "Startup repair ran but task action is still not current" -Level "WARN"
        return $false
    }
    catch {
        Write-TrayLog "Startup repair failed: $($_.Exception.Message)" -Level "ERROR"
        return $false
    }
}

function Set-StartupMenuState {
    param([object]$StartupStatus)

    if (-not $script:startupItem) {
        return
    }

    $isInstalled = $false
    $mode = "none"
    $taskActionCurrent = $true

    if ($StartupStatus) {
        $isInstalled = [bool]$StartupStatus.installed
        if ($StartupStatus.mode) {
            $mode = "$($StartupStatus.mode)"
        }
        if (
            $StartupStatus.PSObject.Properties["task_action_path_current"] -and
            $StartupStatus.PSObject.Properties["task_installed"] -and
            [bool]$StartupStatus.task_installed
        ) {
            $taskActionCurrent = [bool]$StartupStatus.task_action_path_current
        }
    }

    $modeLabel = switch ($mode) {
        "scheduled_task" { "Task Scheduler" }
        "startup_shortcut" { "Startup Folder shortcut" }
        default { "not configured" }
    }

    $startupActionIsStale = ($isInstalled -and $mode -eq "scheduled_task" -and -not $taskActionCurrent)
    $startupIconAction = if ($startupActionIsStale) { "Warning" } else { "Startup" }
    $startupIconColor = if ($startupActionIsStale) { $script:Colors.AccentAmber } else { $script:Colors.Text }
    $startupChipText = if ($startupActionIsStale) { "STALE" } else { "STARTUP" }

    $script:startupItem.Text = if ($isInstalled) { "Disable Auto-Start" } else { "Enable Auto-Start" }
    $script:startupItem.ForeColor = if ($startupActionIsStale) { $script:Colors.AccentAmber } else { $script:Colors.Text }
    Set-MenuItemImageSafe -Item $script:startupItem -NewImage (New-ActionBitmap -Action $startupIconAction -Color $startupIconColor)
    $script:startupItem.Checked = $isInstalled
    $script:startupItem.ToolTipText = if ($isInstalled) {
        if ($mode -eq "scheduled_task" -and -not $taskActionCurrent) {
            "Auto-start task points at different tray files; toggle auto-start to rewrite it"
        }
        else {
            "Start computa Tray when Windows starts (configured via $modeLabel)"
        }
    }
    else {
        "Start computa Tray when Windows starts"
    }
    Set-TrayCommandItemVisualState -Item $script:startupItem -ChipText $startupChipText
}

function Toggle-Startup {
    $installScript = Join-Path $script:ScriptDir "Install-Startup.ps1"
    if (-not (Test-Path $installScript)) {
        Show-Notification -Title "computa" -Message "Startup installer not found" -Type "Error" -ActionName "Startup" -ActionColor $script:Colors.AccentAmber
        Write-TrayLog "Toggle-Startup failed: missing installer script at $installScript" -Level "ERROR"
        Set-TrayLastAction -Message "Startup update failed: installer not found"
        Update-MenuState
        return
    }

    $before = Get-StartupStatus
    $operation = if ($before.installed) { "-Uninstall" } else { "-Install" }

    Set-TrayOperationTooltipText -Text "computa - Updating startup..."
    Set-TrayLastAction -Message "Startup update running"
    Update-MenuState

    $installerWarning = ""
    try {
        $result = Invoke-StartupInstallerJson -ScriptPath $installScript -CommandArgs @($operation, "-Json") -TimeoutSeconds 120 -Source "Startup update"
        if ($null -ne $result.ExitCode -and $result.ExitCode -ne 0) {
            throw "Installer exit code $($result.ExitCode). Output: $($result.Raw)"
        }
        if ($result.Payload -and $result.Payload.PSObject.Properties["success"] -and -not [bool]$result.Payload.success) {
            $payloadError = if ($result.Payload.error) { "$($result.Payload.error)" } else { "installer reported failure" }
            throw $payloadError
        }
        if ($result.Payload -and $result.Payload.warning) {
            $installerWarning = "$($result.Payload.warning)"
        }
    }
    catch {
        Show-Notification -Title "computa" -Message "Startup update failed: $($_.Exception.Message)" -Type "Error" -ActionName "Startup" -ActionColor $script:Colors.AccentAmber
        Write-TrayLog "Toggle-Startup failed: $($_.Exception.Message)" -Level "ERROR"
        Set-TrayLastAction -Message "Startup update failed: $($_.Exception.Message)"
        Update-MenuState
        return
    }

    $after = Get-StartupStatus
    Set-StartupMenuState -StartupStatus $after

    if ((-not $before.installed) -and $after.installed) {
        $modeLabel = if ("$($after.mode)" -eq "scheduled_task") { "Task Scheduler" } else { "Startup Folder shortcut" }
        $startupMessage = if ([string]::IsNullOrWhiteSpace($installerWarning)) {
            "Added to Windows startup ($modeLabel)"
        }
        else {
            "Added to Windows startup ($modeLabel): $installerWarning"
        }
        $startupType = if ([string]::IsNullOrWhiteSpace($installerWarning)) { "Info" } else { "Warning" }
        Show-Notification -Title "computa" -Message $startupMessage -Type $startupType -ActionName "Startup" -ActionColor $script:Colors.AccentBlue
        Write-TrayLog "Startup enabled via mode: $($after.mode)"
        if ([string]::IsNullOrWhiteSpace($installerWarning)) {
            Set-TrayLastAction -Message "Startup enabled: $modeLabel"
        }
        else {
            Set-TrayLastAction -Message "Startup enabled with warning: $modeLabel"
        }
    }
    elseif ($before.installed -and (-not $after.installed)) {
        $startupMessage = if ([string]::IsNullOrWhiteSpace($installerWarning)) {
            "Removed from Windows startup"
        }
        else {
            "Removed from Windows startup: $installerWarning"
        }
        $startupType = if ([string]::IsNullOrWhiteSpace($installerWarning)) { "Info" } else { "Warning" }
        Show-Notification -Title "computa" -Message $startupMessage -Type $startupType -ActionName "Startup" -ActionColor $script:Colors.AccentBlue
        Write-TrayLog "Startup disabled"
        if ([string]::IsNullOrWhiteSpace($installerWarning)) {
            Set-TrayLastAction -Message "Startup disabled"
        }
        else {
            Set-TrayLastAction -Message "Startup disabled with warning"
        }
    }
    else {
        $state = if ($after.installed) { "enabled" } else { "disabled" }
        $unchangedMessage = if ([string]::IsNullOrWhiteSpace($installerWarning)) {
            "Startup unchanged; still $state"
        }
        else {
            "Startup unchanged; still ${state}: $installerWarning"
        }
        Show-Notification -Title "computa" -Message $unchangedMessage -Type "Warning" -ActionName "Startup" -ActionColor $script:Colors.AccentBlue
        Write-TrayLog "Toggle-Startup no state change detected (before=$($before.installed), after=$($after.installed))" -Level "WARN"
        Set-TrayLastAction -Message "Startup unchanged: $state"
    }
    Update-MenuState
}

function Get-BackupTimestamp {
    <#
    .SYNOPSIS
    Gets the logical backup creation time.

    Prefer manifest `created_at`, then the timestamp-style directory name.
    Filesystem CreationTime is only a fallback because copied/migrated backup
    directories get fresh filesystem timestamps.
    #>
    param([System.IO.DirectoryInfo]$Directory)

    if ($null -eq $Directory) {
        return Get-Date -Date "1970-01-01"
    }

    $manifest = Join-Path $Directory.FullName "manifest.json"
    if (Test-Path $manifest) {
        try {
            $mj = Get-Content $manifest -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($mj.created_at) {
                return [DateTime]::Parse("$($mj.created_at)", [System.Globalization.CultureInfo]::InvariantCulture)
            }
        }
        catch {
            Write-TrayLog "Failed to read backup timestamp for '$($Directory.Name)': $($_.Exception.Message)" -Level "WARN"
        }
    }

    try {
        return [DateTime]::ParseExact($Directory.Name, "yyyy-MM-dd_HHmmss", [System.Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        return $Directory.CreationTime
    }
}

function Get-BackupPath {
    $roots = @(Get-BackupRoots)
    if ($roots.Count -gt 0) {
        return $roots[0].Path
    }
    return (Join-Path (Get-InstalledAppRoot) "backups")
}

function Get-BackupRoots {
    $roots = [System.Collections.Generic.List[object]]::new()
    $candidates = @(
        [PSCustomObject]@{ Role = "installed"; Path = (Join-Path (Get-InstalledAppRoot) "backups") },
        [PSCustomObject]@{ Role = "workspace"; Path = (Join-Path $script:ProjectRoot "backups") }
    )

    foreach ($candidate in $candidates) {
        if (
            $candidate.Path -and
            -not [string]::IsNullOrWhiteSpace("$($candidate.Path)") -and
            (Test-Path $candidate.Path)
        ) {
            [void]$roots.Add($candidate)
        }
    }

    return @($roots)
}

function Get-BackupDirectoryEntries {
    $entriesById = @{}
    foreach ($root in @(Get-BackupRoots)) {
        $dirs = Get-ChildItem $root.Path -Directory -ErrorAction SilentlyContinue
        foreach ($dir in @($dirs)) {
            if ($entriesById.ContainsKey($dir.Name)) { continue }
            $entriesById[$dir.Name] = [PSCustomObject]@{
                Directory = $dir
                Time = Get-BackupTimestamp -Directory $dir
                RootRole = $root.Role
                RootPath = $root.Path
            }
        }
    }

    return @($entriesById.Values)
}

function Get-BackupSourceLabel {
    param([AllowNull()][string]$Source)

    switch ("$Source") {
        "installed" { return "installed backup folder" }
        "workspace" { return "workspace backup folder" }
        default { return "backup location" }
    }
}

function Get-BackupSourceChipText {
    param([AllowNull()][string]$Source)

    switch ("$Source") {
        "installed" { return "INSTALLED" }
        "workspace" { return "WORKSPACE" }
        default { return "BACKUP" }
    }
}

function Get-BackupMenuChipText {
    param([int]$VisibleBackupCount)

    $count = [Math]::Max(0, $VisibleBackupCount)
    if ($count -le 0) { return "NO BACKUPS" }
    if ($count -eq 1) { return "1 BACKUP" }
    return "$count BACKUPS"
}

function Get-LastBackupTime {
    $latest = Get-BackupDirectoryEntries |
        Sort-Object Time -Descending |
        Select-Object -First 1
    if ($latest) {
        $age = (Get-Date) - $latest.Time
        if ($age.TotalSeconds -lt 0) { return "just now" }
        if ($age.TotalMinutes -lt 60) { return "$([int]$age.TotalMinutes)m ago" }
        elseif ($age.TotalHours -lt 24) { return "$([int]$age.TotalHours)h ago" }
        else { return "$([int]$age.TotalDays)d ago" }
    }
    return "Never"
}

function Get-RecentBackups {
    <#
    .SYNOPSIS
    Gets the last N backup folders with metadata.
    #>
    param([int]$Count = 5)

    $result = @()
    $dirs = Get-BackupDirectoryEntries |
        Sort-Object Time -Descending |
        Select-Object -First $Count
    foreach ($entry in $dirs) {
        $dir = $entry.Directory
        $timestamp = $entry.Time
        $manifest = Join-Path $dir.FullName "manifest.json"
        $label = $dir.Name
        $profileId = $null
        if (Test-Path $manifest) {
            try {
                $mj = Get-Content $manifest -Raw | ConvertFrom-Json
                $displayTime = Format-TrayTimestamp -Value $timestamp
                if ($mj.profile_id) {
                    $profileId = "$($mj.profile_id)"
                    $profileName = Get-TrayProfileDisplayName -ProfileId $profileId
                    $label = "$profileName - $displayTime"
                }
                else { $label = $displayTime }
            } catch {
                $label = Format-TrayTimestamp -Value $timestamp
            }
        }
        $result += @{
            Path = $dir.FullName
            Name = $dir.Name
            Label = $label
            ProfileId = $profileId
            Time = $timestamp
            Source = $entry.RootRole
            SourceLabel = Get-BackupSourceLabel -Source $entry.RootRole
            RootPath = $entry.RootPath
        }
    }
    return $result
}


function Show-AboutPanel {
    <#
    .SYNOPSIS
    Shows the branded tray About surface.

    .DESCRIPTION
    The tray's most common UI surfaces use the Penumbra visual system. The
    About action should match that system and preserve accurate status copy
    instead of falling back to a generic MessageBox.
    #>

    if ($script:AboutForm -and -not $script:AboutForm.IsDisposed) {
        try { $script:AboutForm.BringToFront() } catch {}
        try { $script:AboutForm.Activate() } catch {}
        return
    }

    $hotkeyText = Get-HotkeyRegistrationSummaryText -Config $script:TrayConfig
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "About computa"
    $form.Size = New-Object System.Drawing.Size(430, 398)
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = $script:Colors.Background
    $form.ForeColor = $script:Colors.Text
    $form.Font = $script:FontNormal
    $form.TopMost = $true
    $form.ShowInTaskbar = $false

    $aboutPulseTimer = $null
    $aboutTruthPulseTimer = $null

    $header = New-Object System.Windows.Forms.Panel
    $header.Location = New-Object System.Drawing.Point(10, 10)
    $header.Size = New-Object System.Drawing.Size(394, 74)
    $header.BackColor = $script:Colors.BackgroundDark
    $header.Tag = @{
        Frame = 0
        Accent = $script:Colors.AccentGold
        Blue = $script:Colors.AccentBlue
    }
    $header.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $accent = $s.Tag["Accent"]
        $blue = $s.Tag["Blue"]
        $frame = [int]$s.Tag["Frame"]

        $bgBrush = New-Object System.Drawing.SolidBrush -ArgumentList $script:Colors.BackgroundDark
        $g.FillRectangle($bgBrush, 0, 0, $s.Width, $s.Height)
        $bgBrush.Dispose()

        $haloBrush = New-Object System.Drawing.SolidBrush -ArgumentList (
            [System.Drawing.Color]::FromArgb(42, $accent.R, $accent.G, $accent.B)
        )
        $g.FillEllipse($haloBrush, 13, 10, 46, 46)
        $haloBrush.Dispose()

        $orbitStart = ($frame * 8) % 360
        $orbitPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(160, $accent.R, $accent.G, $accent.B), 1.6
        )
        $orbitPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $orbitPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawArc($orbitPen, 12, 9, 48, 48, $orbitStart, 88)
        $orbitPen.Dispose()

        $railPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(70, $blue.R, $blue.G, $blue.B), 1
        )
        $g.DrawLine($railPen, 72, 58, ($s.Width - 18), 58)
        $railPen.Dispose()

        $sweepX = 72 + (($frame * 7) % [Math]::Max(1, $s.Width - 150))
        $sweepPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(180, $accent.R, $accent.G, $accent.B), 1.2
        )
        $sweepPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $sweepPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawLine($sweepPen, $sweepX, 58, [Math]::Min($s.Width - 18, $sweepX + 56), 58)
        $sweepPen.Dispose()

        $borderPen = New-Object System.Drawing.Pen -ArgumentList $script:Colors.Border, 1
        $g.DrawRectangle($borderPen, 0, 0, ($s.Width - 1), ($s.Height - 1))
        $borderPen.Dispose()
    })
    $form.Controls.Add($header)

    $brandBox = New-Object System.Windows.Forms.PictureBox
    $brandBox.Location = New-Object System.Drawing.Point(25, 27)
    $brandBox.Size = New-Object System.Drawing.Size(22, 22)
    $brandBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $brandBox.BackColor = $script:Colors.BackgroundDark
    $brandBox.Image = New-ActionBitmap -Action "Brand" -Color $script:Colors.AccentGold
    $header.Controls.Add($brandBox)

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "computa v$($script:AppVersion)"
    $title.Location = New-Object System.Drawing.Point(72, 16)
    $title.Size = New-Object System.Drawing.Size(210, 24)
    $title.ForeColor = $script:Colors.Text
    $title.BackColor = $script:Colors.BackgroundDark
    $title.Font = $script:FontHero
    $title.AutoEllipsis = $true
    $header.Controls.Add($title)

    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = "Per-game Windows optimization"
    $subtitle.Location = New-Object System.Drawing.Point(73, 39)
    $subtitle.Size = New-Object System.Drawing.Size(242, 18)
    $subtitle.ForeColor = $script:Colors.TextDim
    $subtitle.BackColor = $script:Colors.BackgroundDark
    $subtitle.Font = $script:FontMono
    $subtitle.AutoEllipsis = $true
    $header.Controls.Add($subtitle)

    $chip = New-Object System.Windows.Forms.Label
    $chip.Text = "TRAY"
    $chip.Location = New-Object System.Drawing.Point(330, 18)
    $chip.Size = New-Object System.Drawing.Size(44, 18)
    $chip.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $chip.ForeColor = $script:Colors.AccentGold
    $chip.BackColor = $script:Colors.BackgroundLight
    $chip.Font = $script:FontEyebrow
    $header.Controls.Add($chip)

    $aboutPulseTimer = New-Object System.Windows.Forms.Timer
    $aboutPulseTimer.Interval = 95
    $aboutPulseTimer.Tag = $header
    $aboutPulseTimer.Add_Tick({
        try {
            $target = $this.Tag
            if (-not $target -or $target.IsDisposed) {
                $this.Stop()
                $this.Dispose()
                return
            }
            if ($target.Tag -is [hashtable]) {
                $target.Tag["Frame"] = ([int]$target.Tag["Frame"] + 1) % 120
            }
            $target.Invalidate()
        } catch {
            try { $this.Stop(); $this.Dispose() } catch {}
        }
    })
    $aboutPulseTimer.Start()

    $infoBox = New-Object System.Windows.Forms.PictureBox
    $infoBox.Location = New-Object System.Drawing.Point(24, 104)
    $infoBox.Size = New-Object System.Drawing.Size(24, 24)
    $infoBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $infoBox.BackColor = $script:Colors.Background
    $infoBox.Image = New-ActionBitmap -Action "Info" -Color $script:Colors.AccentBlue
    $form.Controls.Add($infoBox)

    $roleLabel = New-Object System.Windows.Forms.Label
    $roleLabel.Text = "Tray control surface"
    $roleLabel.Location = New-Object System.Drawing.Point(58, 101)
    $roleLabel.Size = New-Object System.Drawing.Size(330, 22)
    $roleLabel.ForeColor = $script:Colors.Text
    $roleLabel.BackColor = $script:Colors.Background
    $roleLabel.Font = $script:FontBold
    $form.Controls.Add($roleLabel)

    $truthLabel = New-Object System.Windows.Forms.Label
    $truthLabel.Text = "Profiles apply only from explicit tray actions. Startup profile is a reminder, not an automatic apply."
    $truthLabel.Location = New-Object System.Drawing.Point(58, 125)
    $truthLabel.Size = New-Object System.Drawing.Size(330, 38)
    $truthLabel.ForeColor = $script:Colors.TextDim
    $truthLabel.BackColor = $script:Colors.Background
    $truthLabel.Font = $script:FontNormal
    $form.Controls.Add($truthLabel)

    $truthStrip = New-Object System.Windows.Forms.Panel
    $truthStrip.Location = New-Object System.Drawing.Point(24, 170)
    $truthStrip.Size = New-Object System.Drawing.Size(364, 46)
    $truthStrip.BackColor = $script:Colors.BackgroundLight
    $truthStrip.Tag = @{
        Accent = $script:Colors.AccentBlue
        Gold = $script:Colors.AccentGold
        Frame = 0
    }
    $truthStrip.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $state = if ($s.Tag -is [hashtable]) { $s.Tag } else { @{} }
        $accent = if ($state.ContainsKey("Accent") -and $state["Accent"] -is [System.Drawing.Color]) {
            $state["Accent"]
        } else {
            $script:Colors.AccentBlue
        }
        $gold = if ($state.ContainsKey("Gold") -and $state["Gold"] -is [System.Drawing.Color]) {
            $state["Gold"]
        } else {
            $script:Colors.AccentGold
        }
        $frame = if ($state.ContainsKey("Frame")) { [int]$state["Frame"] } else { 0 }
        $borderPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(70, $accent.R, $accent.G, $accent.B), 1
        )
        $g.DrawRectangle($borderPen, 0, 0, ($s.Width - 1), ($s.Height - 1))
        $borderPen.Dispose()
        $sweepX = 10 + (($frame * 5) % [Math]::Max(1, $s.Width - 42))
        $sweepPen = New-Object System.Drawing.Pen -ArgumentList (
            [System.Drawing.Color]::FromArgb(135, $gold.R, $gold.G, $gold.B), 1.1
        )
        $sweepPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $sweepPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawLine($sweepPen, $sweepX, 4, [Math]::Min(($s.Width - 10), ($sweepX + 32)), 4)
        $sweepPen.Dispose()
    })
    $form.Controls.Add($truthStrip)
    $aboutTruthPulseTimer = New-Object System.Windows.Forms.Timer
    $aboutTruthPulseTimer.Interval = 115
    $aboutTruthPulseTimer.Tag = $truthStrip
    $aboutTruthPulseTimer.Add_Tick({
        try {
            $target = $this.Tag
            if (-not $target -or $target.IsDisposed) {
                $this.Stop()
                $this.Dispose()
                return
            }
            if ($target.Tag -is [hashtable]) {
                $target.Tag["Frame"] = ([int]$target.Tag["Frame"] + 1) % 120
            }
            $target.Invalidate()
        } catch {
            try { $this.Stop(); $this.Dispose() } catch {}
        }
    })
    $aboutTruthPulseTimer.Start()

    $applyTruthIcon = New-Object System.Windows.Forms.PictureBox
    $applyTruthIcon.Location = New-Object System.Drawing.Point(10, 13)
    $applyTruthIcon.Size = New-Object System.Drawing.Size(18, 18)
    $applyTruthIcon.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $applyTruthIcon.BackColor = $truthStrip.BackColor
    $applyTruthIcon.Image = New-ActionBitmap -Action "Apply" -Color $script:Colors.AccentGreen
    $truthStrip.Controls.Add($applyTruthIcon)

    $applyTruthLabel = New-Object System.Windows.Forms.Label
    $applyTruthLabel.Text = "Explicit apply"
    $applyTruthLabel.Location = New-Object System.Drawing.Point(32, 12)
    $applyTruthLabel.Size = New-Object System.Drawing.Size(84, 20)
    $applyTruthLabel.ForeColor = $script:Colors.Text
    $applyTruthLabel.BackColor = $truthStrip.BackColor
    $applyTruthLabel.Font = $script:FontEyebrow
    $applyTruthLabel.AutoEllipsis = $true
    $truthStrip.Controls.Add($applyTruthLabel)

    $startupTruthIcon = New-Object System.Windows.Forms.PictureBox
    $startupTruthIcon.Location = New-Object System.Drawing.Point(130, 13)
    $startupTruthIcon.Size = New-Object System.Drawing.Size(18, 18)
    $startupTruthIcon.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $startupTruthIcon.BackColor = $truthStrip.BackColor
    $startupTruthIcon.Image = New-ActionBitmap -Action "Startup" -Color $script:Colors.AccentGold
    $truthStrip.Controls.Add($startupTruthIcon)

    $startupTruthLabel = New-Object System.Windows.Forms.Label
    $startupTruthLabel.Text = "Reminder only"
    $startupTruthLabel.Location = New-Object System.Drawing.Point(152, 12)
    $startupTruthLabel.Size = New-Object System.Drawing.Size(88, 20)
    $startupTruthLabel.ForeColor = $script:Colors.Text
    $startupTruthLabel.BackColor = $truthStrip.BackColor
    $startupTruthLabel.Font = $script:FontEyebrow
    $startupTruthLabel.AutoEllipsis = $true
    $truthStrip.Controls.Add($startupTruthLabel)

    $hotkeyTruthIcon = New-Object System.Windows.Forms.PictureBox
    $hotkeyTruthIcon.Location = New-Object System.Drawing.Point(254, 13)
    $hotkeyTruthIcon.Size = New-Object System.Drawing.Size(18, 18)
    $hotkeyTruthIcon.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $hotkeyTruthIcon.BackColor = $truthStrip.BackColor
    $hotkeyTruthIcon.Image = New-ActionBitmap -Action "Hotkey" -Color $script:Colors.AccentBlue
    $truthStrip.Controls.Add($hotkeyTruthIcon)

    $hotkeyTruthLabel = New-Object System.Windows.Forms.Label
    $hotkeyTruthLabel.Text = "Session state"
    $hotkeyTruthLabel.Location = New-Object System.Drawing.Point(276, 12)
    $hotkeyTruthLabel.Size = New-Object System.Drawing.Size(82, 20)
    $hotkeyTruthLabel.ForeColor = $script:Colors.Text
    $hotkeyTruthLabel.BackColor = $truthStrip.BackColor
    $hotkeyTruthLabel.Font = $script:FontEyebrow
    $hotkeyTruthLabel.AutoEllipsis = $true
    $truthStrip.Controls.Add($hotkeyTruthLabel)

    $hotkeyLabel = New-Object System.Windows.Forms.Label
    $hotkeyLabel.Text = $hotkeyText
    $hotkeyLabel.Location = New-Object System.Drawing.Point(24, 232)
    $hotkeyLabel.Size = New-Object System.Drawing.Size(364, 76)
    $hotkeyLabel.ForeColor = $script:Colors.TextDim
    $hotkeyLabel.BackColor = $script:Colors.BackgroundLight
    $hotkeyLabel.Font = $script:FontMono
    $form.Controls.Add($hotkeyLabel)

    $closeBtn = New-Object System.Windows.Forms.Button
    $closeBtn.Text = "Close"
    $closeBtn.Location = New-Object System.Drawing.Point(302, 312)
    $closeBtn.Size = New-Object System.Drawing.Size(86, 32)
    $closeBtn.BackColor = $script:Colors.BackgroundLight
    $closeBtn.ForeColor = $script:Colors.Text
    $closeBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $closeBtn.FlatAppearance.BorderSize = 0
    $closeBtn.Font = $script:FontNormal
    $closeBtn.Cursor = [System.Windows.Forms.Cursors]::Hand
    $closeBtn.Image = New-ActionBitmap -Action "Close" -Color $script:Colors.TextDim
    $closeBtn.ImageAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $closeBtn.TextImageRelation = [System.Windows.Forms.TextImageRelation]::ImageBeforeText
    $closeBtn.Padding = New-Object System.Windows.Forms.Padding(8, 0, 6, 0)
    $closeBtn.Add_Click({
        $owner = $this.FindForm()
        if ($owner) { $owner.Close() }
    })
    $form.Controls.Add($closeBtn)

    $script:AboutForm = $form
    $form.Add_FormClosed({
        if ($aboutPulseTimer) {
            try { $aboutPulseTimer.Stop() } catch {}
            try { $aboutPulseTimer.Dispose() } catch {}
        }
        if ($aboutTruthPulseTimer) {
            try { $aboutTruthPulseTimer.Stop() } catch {}
            try { $aboutTruthPulseTimer.Dispose() } catch {}
        }
        foreach ($control in @($brandBox, $infoBox, $closeBtn, $applyTruthIcon, $startupTruthIcon, $hotkeyTruthIcon)) {
            if ($control -and $control.Image) {
                $image = $control.Image
                $control.Image = $null
                try { $image.Dispose() } catch {}
            }
        }
        $form.Dispose()
        $script:AboutForm = $null
    }.GetNewClosure())

    $form.Show()
    try {
        Apply-DwmWindowEffects -Form $form -CornerStyle 2 -BorderColorRGB @(0, 245, 212)
    } catch {}
}

$script:BackgroundLoadPanelRows = 12
$script:BackgroundLoadPanelIntervalMs = 2000

function Set-BackgroundLoadPanelSnapshot {
    <#
    .SYNOPSIS
    Shows one backend `load` snapshot in the open Background Load panel.
    #>
    param(
        [Parameter(Mandatory = $true)]$Snapshot,
        [Parameter(Mandatory = $true)][DateTime]$UpdatedAt
    )

    $state = $script:BackgroundLoadPanelState
    if (-not $state -or $state.Form.IsDisposed) { return }
    $state.Snapshot = $Snapshot
    $state.Header.Text = "CPU {0:0}% ({1:0.0} of {2} CPUs)   |   RAM free {3:0.0} of {4:0.0} GB" -f `
        [double]$Snapshot.cpu_percent, [double]$Snapshot.cores_in_use, [int]$Snapshot.logical_cpus,
        ([double]$Snapshot.ram_available_bytes / 1GB), ([double]$Snapshot.ram_total_bytes / 1GB)
    $status = "Updated {0:HH:mm:ss}. {1} processes" -f $UpdatedAt, [int]$Snapshot.process_count
    if ([int]$Snapshot.unreadable_processes -gt 0) {
        $status += ", $([int]$Snapshot.unreadable_processes) not readable"
    }
    $state.Status.Text = "$status."
    $state.Rows.Invalidate()
}

function Update-BackgroundLoadPanel {
    <#
    .SYNOPSIS
    Panel timer tick: show the panel helper's newest snapshot. Reads one small
    file at most; never waits on the backend.
    #>
    $state = $script:BackgroundLoadPanelState
    if (-not $state -or $state.Form.IsDisposed) { return }
    $helper = $script:BackgroundLoadHelpers["panel"]
    if (-not $helper) { return }

    # A game that started or ended since the helper started changes which
    # rows are the game; restart once with the new PID.
    $gamePid = Get-BackgroundLoadGamePid
    if (-not $helper.Proc.HasExited -and [int]$helper.GamePid -ne $gamePid) {
        Stop-BackgroundLoadHelper -Role "panel"
        if (-not (Start-BackgroundLoadHelper -Role "panel" -IntervalMs $script:BackgroundLoadPanelIntervalMs `
                -Top $script:BackgroundLoadPanelRows -GamePid $gamePid)) {
            $state.Status.Text = "Sampling is unavailable (see the tray log)."
        }
        return
    }

    $snapshot = Read-BackgroundLoadSnapshot -Role "panel"
    if ($snapshot -and $helper.ReadAt -ne $state.ShownAt) {
        $state.ShownAt = $helper.ReadAt
        Set-BackgroundLoadPanelSnapshot -Snapshot $snapshot -UpdatedAt $helper.ReadAt.ToLocalTime()
        return
    }
    if ($helper.Proc.HasExited -and -not $state.ExitNoted) {
        $state.ExitNoted = $true
        $stderrPath = Join-Path $helper.Dir "stderr.txt"
        $stderr = ""
        if ([System.IO.File]::Exists($stderrPath)) { $stderr = [System.IO.File]::ReadAllText($stderrPath).Trim() }
        if ($stderr.Length -gt 300) { $stderr = $stderr.Substring($stderr.Length - 300) }
        Write-TrayLog "BackgroundLoad: panel helper exited with code $($helper.Proc.ExitCode). $stderr" -Level "WARN"
        $state.Status.Text = "Sampling stopped (exit code $($helper.Proc.ExitCode)). Close and reopen to retry."
    }
}

function Show-BackgroundLoadPanel {
    <#
    .SYNOPSIS
    Read-only window listing the programs using the CPU and what computa does
    about each of them. It changes nothing.

    .PARAMETER Opacity
    Window opacity; the preview tool renders it at 0 so nothing flashes.
    #>
    param([double]$Opacity = 1.0)

    if ($script:BackgroundLoadForm -and -not $script:BackgroundLoadForm.IsDisposed) {
        $script:BackgroundLoadForm.BringToFront()
        $script:BackgroundLoadForm.Activate()
        return
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Background load - computa"
    $form.ClientSize = New-Object System.Drawing.Size(500, 488)
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = $script:Colors.Background
    $form.ForeColor = $script:Colors.Text
    $form.Font = $script:FontNormal
    $form.TopMost = $true
    $form.ShowInTaskbar = $false
    $form.Opacity = $Opacity

    $header = New-Object System.Windows.Forms.Panel
    $header.Location = New-Object System.Drawing.Point(10, 10)
    $header.Size = New-Object System.Drawing.Size(480, 62)
    $header.BackColor = $script:Colors.BackgroundDark
    $header.Add_Paint({
        param($s, $e)
        $borderPen = New-Object System.Drawing.Pen -ArgumentList $script:Colors.Border, 1
        $e.Graphics.DrawRectangle($borderPen, 0, 0, ($s.Width - 1), ($s.Height - 1))
        $borderPen.Dispose()
    })
    $form.Controls.Add($header)

    $markBox = New-Object System.Windows.Forms.PictureBox
    $markBox.Location = New-Object System.Drawing.Point(16, 19)
    $markBox.Size = New-Object System.Drawing.Size(24, 24)
    $markBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $markBox.BackColor = $script:Colors.BackgroundDark
    $markBox.Image = New-ActionBitmap -Action "Load" -Color $script:Colors.AccentBlue
    $header.Controls.Add($markBox)

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Background load"
    $title.Location = New-Object System.Drawing.Point(54, 9)
    $title.Size = New-Object System.Drawing.Size(320, 24)
    $title.ForeColor = $script:Colors.Text
    $title.BackColor = $script:Colors.BackgroundDark
    $title.Font = $script:FontHero
    $header.Controls.Add($title)

    # This window only looks; the chip says so where the About panel says TRAY.
    $readOnlyChip = New-Object System.Windows.Forms.Label
    $readOnlyChip.Text = "READ-ONLY"
    $readOnlyChip.Location = New-Object System.Drawing.Point(386, 12)
    $readOnlyChip.Size = New-Object System.Drawing.Size(80, 18)
    $readOnlyChip.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $readOnlyChip.ForeColor = $script:Colors.TextDim
    $readOnlyChip.BackColor = $script:Colors.BackgroundLight
    $readOnlyChip.Font = $script:FontEyebrow
    $header.Controls.Add($readOnlyChip)

    $headline = New-Object System.Windows.Forms.Label
    $headline.Text = "Sampling..."
    $headline.Location = New-Object System.Drawing.Point(55, 35)
    $headline.Size = New-Object System.Drawing.Size(415, 18)
    $headline.ForeColor = $script:Colors.TextDim
    $headline.BackColor = $script:Colors.BackgroundDark
    $headline.Font = $script:FontMono
    $headline.AutoEllipsis = $true
    $header.Controls.Add($headline)

    $chipFont = [DarkThemeRenderer]::ResolveEyebrowFont(7.0)
    $rows = New-Object System.Windows.Forms.PictureBox
    $rows.Location = New-Object System.Drawing.Point(10, 82)
    $rows.Size = New-Object System.Drawing.Size(480, (26 + $script:BackgroundLoadPanelRows * 25))
    $rows.BackColor = $script:Colors.Background
    $rows.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
        $state = $script:BackgroundLoadPanelState
        if (-not $state) { return }
        $flags = [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor
            [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor
            [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor
            [System.Windows.Forms.TextFormatFlags]::SingleLine

        # Section label with a trailing hairline, like the menu's section headers.
        $label = "HEAVIEST PROGRAMS"
        $labelSize = [System.Windows.Forms.TextRenderer]::MeasureText($g, $label, $script:FontSectionHeader,
            (New-Object System.Drawing.Size(400, 20)), $flags)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $label, $script:FontSectionHeader,
            (New-Object System.Drawing.Rectangle(2, 0, ($labelSize.Width + 2), 20)), $script:Colors.TextDim, $flags)
        $hairPen = New-Object System.Drawing.Pen -ArgumentList $script:Colors.Border, 1
        $g.DrawLine($hairPen, ($labelSize.Width + 10), 10, ($s.Width - 2), 10)
        $hairPen.Dispose()

        $snapshot = $state.Snapshot
        if (-not $snapshot) { return }
        $rightFlags = $flags -bor [System.Windows.Forms.TextFormatFlags]::Right
        $tints = @{
            game = $script:Colors.AccentGreen
            moved = $script:Colors.AccentBlue
            protected = $script:Colors.TextDim
        }
        $y = 26
        foreach ($row in @($snapshot.groups | Select-Object -First $script:BackgroundLoadPanelRows)) {
            $name = [string]$row.image
            if ([int]$row.processes -gt 1) { $name += " x$([int]$row.processes)" }
            [System.Windows.Forms.TextRenderer]::DrawText($g, $name, $script:FontMenuRow,
                (New-Object System.Drawing.Rectangle(2, $y, 152, 25)), $script:Colors.Text, $flags)
            [System.Windows.Forms.TextRenderer]::DrawText($g, ("{0:0.00} cores" -f [double]$row.cores), $script:FontMono,
                (New-Object System.Drawing.Rectangle(150, $y, 96, 25)), $script:Colors.Text, $rightFlags)
            if ($row.started_by) {
                # Not every process of the group has that starter.
                $starter = "by $($row.started_by)"
                if ([int]$row.started_by_processes * 2 -gt [int]$row.processes -and
                    [int]$row.started_by_processes -lt [int]$row.processes) {
                    $starter = "mostly $starter"
                }
                elseif ([int]$row.started_by_processes * 2 -le [int]$row.processes) {
                    $starter = "partly $starter"
                }
                [System.Windows.Forms.TextRenderer]::DrawText($g, $starter, $script:FontNormal,
                    (New-Object System.Drawing.Rectangle(252, $y, 150, 25)), $script:Colors.TextDim, $flags)
            }
            if ($row.tag) {
                $chip = ([string]$row.tag).ToUpperInvariant()
                $chipWidth = [Math]::Max(36, [Math]::Min(76, [int][Math]::Ceiling($g.MeasureString($chip, $state.ChipFont).Width) + 12))
                [DarkThemeRenderer]::DrawTagChip($g, $state.ChipFont,
                    (New-Object System.Drawing.Rectangle(($s.Width - 2 - $chipWidth), ($y + 5), $chipWidth, 15)),
                    $chip, $tints[[string]$row.tag])
            }
            $y += 25
        }
    })
    $form.Controls.Add($rows)

    $legend = New-Object System.Windows.Forms.Label
    $legend.Text = "1.00 cores is one logical CPU kept busy. Protected: computa never closes it or lowers its priority. Moved: runs on the background cores while the game runs."
    $legend.Location = New-Object System.Drawing.Point(12, ($rows.Bottom + 6))
    $legend.Size = New-Object System.Drawing.Size(476, 40)
    $legend.ForeColor = $script:Colors.TextDim
    $legend.BackColor = $script:Colors.Background
    $legend.Font = $script:FontNormal
    $form.Controls.Add($legend)

    $status = New-Object System.Windows.Forms.Label
    $status.Text = "Starting..."
    $status.Location = New-Object System.Drawing.Point(12, ($legend.Bottom + 13))
    $status.Size = New-Object System.Drawing.Size(366, 20)
    $status.ForeColor = $script:Colors.TextDim
    $status.BackColor = $script:Colors.Background
    $status.Font = $script:FontNormal
    $status.AutoEllipsis = $true
    $form.Controls.Add($status)

    $closeBtn = New-Object System.Windows.Forms.Button
    $closeBtn.Text = "Close"
    $closeBtn.Location = New-Object System.Drawing.Point(390, ($legend.Bottom + 6))
    $closeBtn.Size = New-Object System.Drawing.Size(100, 32)
    $closeBtn.BackColor = $script:Colors.BackgroundLight
    $closeBtn.ForeColor = $script:Colors.Text
    $closeBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $closeBtn.FlatAppearance.BorderSize = 0
    $closeBtn.Font = $script:FontNormal
    $closeBtn.Cursor = [System.Windows.Forms.Cursors]::Hand
    $closeBtn.Image = New-ActionBitmap -Action "Close" -Color $script:Colors.TextDim
    $closeBtn.ImageAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $closeBtn.TextImageRelation = [System.Windows.Forms.TextImageRelation]::ImageBeforeText
    $closeBtn.Padding = New-Object System.Windows.Forms.Padding(8, 0, 6, 0)
    $closeBtn.Add_Click({ $this.FindForm().Close() })
    $form.Controls.Add($closeBtn)
    $form.ClientSize = New-Object System.Drawing.Size(500, ($closeBtn.Bottom + 12))

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({ Update-BackgroundLoadPanel })

    $script:BackgroundLoadForm = $form
    # Handlers read everything through this state (no closures), so they see
    # the tray's own script scope and functions.
    $script:BackgroundLoadPanelState = @{
        Form = $form; Header = $headline; Rows = $rows; Status = $status
        ChipFont = $chipFont; Timer = $timer; Images = @($markBox, $closeBtn); Snapshot = $null
        ShownAt = [DateTime]::MinValue; ExitNoted = $false
    }
    $form.Add_FormClosed({
        $state = $script:BackgroundLoadPanelState
        $script:BackgroundLoadPanelState = $null
        $script:BackgroundLoadForm = $null
        $state.Timer.Stop()
        $state.Timer.Dispose()
        Stop-BackgroundLoadHelper -Role "panel"
        foreach ($control in $state.Images) {
            $image = $control.Image
            $control.Image = $null
            $image.Dispose()
        }
        $state.ChipFont.Dispose()
        $state.Form.Dispose()
    })

    if (Start-BackgroundLoadHelper -Role "panel" -IntervalMs $script:BackgroundLoadPanelIntervalMs `
            -Top $script:BackgroundLoadPanelRows -GamePid (Get-BackgroundLoadGamePid)) {
        $status.Text = "Sampling..."
    }
    else {
        $status.Text = "Sampling is unavailable (see the tray log)."
    }
    $timer.Start()
    $form.Show()
    try {
        Apply-DwmWindowEffects -Form $form -CornerStyle 2 -BorderColorRGB @(0, 245, 212)
    } catch {}
}

function Start-ReportBackend {
    <#
    .SYNOPSIS
    Runs `computa feedback` in the background for the report window; the form's
    timer picks up the result.
    #>
    param([Parameter(Mandatory = $true)][ValidateSet("send", "preview")][string]$Mode)

    $state = $script:ReportPanelState
    $state.Mode = $Mode
    $state.OutFile = [System.IO.Path]::GetTempFileName()
    $state.ErrFile = [System.IO.Path]::GetTempFileName()
    $cmdArgs = @("feedback", "--preview")
    if ($Mode -eq "send") {
        $state.MessageFile = [System.IO.Path]::GetTempFileName()
        [System.IO.File]::WriteAllText($state.MessageFile, $state.Input.Text, (New-Object System.Text.UTF8Encoding($false)))
        $cmdArgs = @("feedback", "--message-file", "`"$($state.MessageFile)`"", "--json")
    }
    $state.Proc = Start-Process -FilePath $script:PythonExe `
        -ArgumentList (Get-AbsoBackendArgs -CommandArgs $cmdArgs) `
        -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
        -RedirectStandardOutput $state.OutFile -RedirectStandardError $state.ErrFile
    # PS 5.1: cache the handle now or the process object forgets its exit state.
    $null = $state.Proc.Handle
    $state.Send.Enabled = $false
    $state.Preview.Enabled = $false
    $state.Status.ForeColor = $script:Colors.TextDim
    $state.Status.Text = if ($Mode -eq "send") { "Sending..." } else { "Gathering the details..." }
    $state.Timer.Start()
}

function Complete-ReportBackend {
    $state = $script:ReportPanelState
    if (-not $state -or -not $state.Proc -or -not $state.Proc.HasExited) { return }
    $state.Timer.Stop()
    $state.Proc = $null
    $state.Preview.Enabled = $true
    $state.Send.Enabled = $true

    if ($state.Mode -eq "preview") {
        $state.Status.Text = ""
        Start-Process -FilePath "notepad.exe" -ArgumentList "`"$($state.OutFile)`""
        return
    }

    $result = $null
    try {
        $result = (Get-Content -LiteralPath $state.OutFile -Raw -Encoding UTF8 | ConvertFrom-Json).data
    }
    catch {
        Write-TrayLog "Report: unreadable backend reply: $($_.Exception.Message)" -Level "WARN"
    }
    Remove-Item -LiteralPath $state.MessageFile, $state.OutFile, $state.ErrFile -Force -ErrorAction SilentlyContinue
    if ($result -and $result.sent) {
        $state.Status.ForeColor = $script:Colors.AccentGreen
        $state.Status.Text = "Sent. Thank you."
        $state.Input.Clear()
        Write-TrayLog "Report: sent" -Level "INFO"
    }
    else {
        $state.Status.ForeColor = $script:Colors.AccentAmber
        if ($result) {
            # The full path is too long for the window, so show the file itself.
            $state.Status.Text = "Not sent. $($result.reason) Your report is saved as $(Split-Path -Leaf $result.saved_to)."
            Start-Process -FilePath "explorer.exe" -ArgumentList "/select,`"$($result.saved_to)`""
        }
        else {
            $state.Status.Text = "Not sent. Your text is still here; please try again."
        }
        Write-TrayLog "Report: not sent ($($state.Status.Text))" -Level "WARN"
    }
}

function Show-ReportProblemPanel {
    <#
    .SYNOPSIS
    One text box for a bug report in the user's own words; the backend adds the
    scrubbed hardware details and tray log and sends it.

    .PARAMETER Opacity
    Window opacity; the preview tool renders it at 0 so nothing flashes.
    #>
    param([double]$Opacity = 1.0)

    if ($script:ReportPanelForm -and -not $script:ReportPanelForm.IsDisposed) {
        $script:ReportPanelForm.BringToFront()
        $script:ReportPanelForm.Activate()
        return
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Report a problem - computa"
    $form.ClientSize = New-Object System.Drawing.Size(460, 318)
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = $script:Colors.Background
    $form.ForeColor = $script:Colors.Text
    $form.Font = $script:FontNormal
    $form.TopMost = $true
    $form.Opacity = $Opacity

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "What went wrong?"
    $title.Location = New-Object System.Drawing.Point(14, 12)
    $title.Size = New-Object System.Drawing.Size(432, 26)
    $title.Font = $script:FontHero
    $form.Controls.Add($title)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "A sentence is enough. Say it however you like."
    $hint.Location = New-Object System.Drawing.Point(16, 40)
    $hint.Size = New-Object System.Drawing.Size(430, 18)
    $hint.ForeColor = $script:Colors.TextDim
    $form.Controls.Add($hint)

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.MaxLength = 1500
    $box.Location = New-Object System.Drawing.Point(16, 64)
    $box.Size = New-Object System.Drawing.Size(428, 130)
    $box.BackColor = $script:Colors.BackgroundDark
    $box.ForeColor = $script:Colors.Text
    $box.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $form.Controls.Add($box)

    $note = New-Object System.Windows.Forms.Label
    $note.Text = "Also sends your PC's hardware and computa's recent log, with your Windows user name removed."
    $note.Location = New-Object System.Drawing.Point(16, 200)
    $note.Size = New-Object System.Drawing.Size(430, 34)
    $note.ForeColor = $script:Colors.TextDim
    $form.Controls.Add($note)

    $preview = New-Object System.Windows.Forms.LinkLabel
    $preview.Text = "See the details"
    $preview.Location = New-Object System.Drawing.Point(16, 283)
    $preview.AutoSize = $true
    $preview.LinkColor = $script:Colors.AccentBlue
    $preview.Add_LinkClicked({ Start-ReportBackend -Mode "preview" })
    $form.Controls.Add($preview)

    $status = New-Object System.Windows.Forms.Label
    $status.Location = New-Object System.Drawing.Point(16, 236)
    $status.Size = New-Object System.Drawing.Size(430, 36)
    $form.Controls.Add($status)

    $send = New-Object System.Windows.Forms.Button
    $send.Text = "Send"
    $send.Location = New-Object System.Drawing.Point(344, 275)
    $send.Size = New-Object System.Drawing.Size(100, 30)
    $send.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $send.BackColor = $script:Colors.AccentBlue
    $send.ForeColor = $script:Colors.BackgroundDark
    $send.Add_Click({
        if (-not $script:ReportPanelState.Input.Text.Trim()) {
            $script:ReportPanelState.Status.ForeColor = $script:Colors.AccentAmber
            $script:ReportPanelState.Status.Text = "Type what went wrong first."
            return
        }
        Start-ReportBackend -Mode "send"
    })
    $form.Controls.Add($send)

    $close = New-Object System.Windows.Forms.Button
    $close.Text = "Close"
    $close.Location = New-Object System.Drawing.Point(236, 275)
    $close.Size = New-Object System.Drawing.Size(100, 30)
    $close.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $close.ForeColor = $script:Colors.TextDim
    $close.Add_Click({ $script:ReportPanelForm.Close() })
    $form.Controls.Add($close)

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 400
    $timer.Add_Tick({ Complete-ReportBackend })
    $form.Add_FormClosed({ $script:ReportPanelState.Timer.Stop() })

    $script:ReportPanelForm = $form
    $script:ReportPanelState = @{
        Input = $box; Status = $status; Send = $send; Preview = $preview; Timer = $timer
        Proc = $null; Mode = ""; OutFile = ""; ErrFile = ""; MessageFile = ""
    }
    $form.Show()
    $box.Focus() | Out-Null
}
