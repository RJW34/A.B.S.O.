"""Dolphin emulator configuration handler for Slippi.

Manages latency-relevant Dolphin settings including:
- Smooth Early Presentation (SmoothEarlyPresentation) - mainline-only pacing
  aid that costs latency, see BUILD LINEAGE
- Backend Multithreading (BackendMultithreading) - driver threading overhead
- GPU Sync (SyncGPU) - adds latency when enabled

BUILD LINEAGE
-------------
Slippi Launcher's ``netplay`` Dolphin is historically **Ishiiruka**-based, while
Rush Frame Presentation and Smooth Early Presentation shipped in **mainline**
Dolphin 2512 (December 2025). An Ishiiruka build has neither setting and
silently ignores unknown keys; ``_upsert_value`` still writes whatever it is
given, so a key's presence in Dolphin.ini proves nothing about whether the
running build reads it. ``detect()`` reports a best-effort lineage guess from
Ishiiruka-exclusive GFX.ini keys so callers can gate guidance instead of
assuming the mainline feature set.

Key names are taken from Dolphin's own ``Core/Config/MainSettings.cpp``, not
from the option labels. Four keys this handler used to write were removed or
renamed in November 2026 after being checked against that source and against
an installed Ishiiruka binary:
- ``ReduceTimingDispersion``: exists in neither lineage.
- ``ImmediateXFBEnable`` in Dolphin.ini [Core]: mainline keeps it in GFX.ini
  [Hacks] and enables it for Melee through the bundled game INI; Ishiiruka has
  ``UseXFB`` / ``UseRealXFB`` instead.
- ``RushPresentation``: the real key is ``RushFramePresentation``. It is no
  longer managed at all, so a user's own choice of that latency option stands.
- ``SmoothPresentation``: the real key is ``SmoothEarlyPresentation``.

Sources:
- Dolphin source, Core/Config/MainSettings.cpp and GraphicsSettings.cpp
- Dolphin Progress Report December 2025
- Dolphin Performance Guide
- melee.tv competitive optimization
"""

from __future__ import annotations

import logging
import os
import re
from pathlib import Path
from typing import Any, Literal, NamedTuple

from abso.core.config_safety import (
    find_ini_section_bounds,
    parse_ini_assignments,
    read_config_text,
    restore_managed_key_lines,
    write_config_text,
)
from abso.core.models import Issue
from abso.settings.base import SettingsHandler
from abso.utils.atomic_io import atomic_write_text

logger = logging.getLogger(__name__)

# GFX.ini keys that only ever exist in Ishiiruka-derived builds. Mainline
# Dolphin has none of them, so any hit is a reliable lineage signal.
ISHIIRUKA_GFX_MARKERS: tuple[str, ...] = (
    "SimBumpEnabled",
    "ForcePhongShading",
    "PredictiveFifo",
    "TextureScalingType",
    "EnableOpenCL",
    "TessellationEarlyCulling",
)


class AuditRule(NamedTuple):
    """Expected value for a managed Dolphin key, plus why it matters."""

    expected: str
    severity: str
    reason: str


class DolphinConfigHandler(SettingsHandler):
    """Handler for Dolphin/Slippi configuration files.

    Slippi Launcher tends to overwrite certain Dolphin settings on launch.
    This handler applies ABSO profile targets to the config
    files before the game is launched.
    """

    # Launcher folder under %APPDATA% and its name in messages; subclasses for
    # other launchers that bundle a Dolphin (Brawl Online) override both.
    APP_LABEL = "Slippi Launcher"

    def __init__(self) -> None:
        appdata = os.environ.get("APPDATA") or str(Path.home() / "AppData" / "Roaming")
        self.slippi_base = Path(appdata) / self.APP_LABEL / "netplay"
        self.config_dir = self.slippi_base / "User" / "Config"
        self.gfx_ini = self.config_dir / "GFX.ini"
        self.dolphin_ini = self.config_dir / "Dolphin.ini"

    GFX_KEY_MAP: dict[str, tuple[str, str]] = {
        "efb_scale": ("EFBScale", "Settings"),
        "texture_scaling_type": ("TextureScalingType", "Enhancements"),
        "texture_scaling_factor": ("TextureScalingFactor", "Enhancements"),
        "use_scaling_filter": ("UseScalingFilter", "Enhancements"),
        "use_deposterize": ("UseDePosterize", "Enhancements"),
        "backend_multithreading": ("BackendMultithreading", "Settings"),
        "vsync": ("VSync", "Hardware"),
        "efb_access_enable": ("EFBAccessEnable", "Hacks"),
        "enable_gpu_texture_decoding": ("EnableGPUTextureDecoding", "Hacks"),
        "borderless_fullscreen": ("BorderlessFullscreen", "Settings"),
    }

    DOLPHIN_KEY_MAP: dict[str, tuple[str, str]] = {
        "cpu_thread": ("CPUThread", "Core"),
        "smooth_early_presentation": ("SmoothEarlyPresentation", "Core"),
        "sync_gpu": ("SyncGPU", "Core"),
        "timing_variance": ("TimingVariance", "Core"),
        "time_stretching": ("TimeStretching", "Core"),
    }

    GAME_KEY_MAP = {"game_cpu_thread": "CPUThread", "game_sync_gpu": "SyncGPU"}

    # Expected values for keys whose correct setting is identical across every
    # Slippi profile in the catalog. Keys that legitimately differ per profile
    # must be declared in UNAUDITED_KEYS instead - never left out silently.
    AUDIT_RULES: dict[str, AuditRule] = {
        "efb_scale": AuditRule(
            "1", "medium", "Higher internal resolution adds render latency"
        ),
        "texture_scaling_type": AuditRule(
            "0",
            "low",
            "TextureScalingType is the switch that actually enables xBRZ-style "
            "texture upscaling; 0 disables it. TextureScalingFactor is inert "
            "while this is 0",
        ),
        "texture_scaling_factor": AuditRule(
            "2",
            "low",
            "Texture upscaling adds GPU overhead. NOTE: Ishiiruka's factor range "
            "is 2-5, so a target of 1 is out of range - Dolphin silently clamps "
            "it back to 2 on every run, which made this audit report a permanent "
            "false mismatch and made the handler look like it was not sticking. "
            "2 is the valid floor; TextureScalingType = 0 does the real work",
        ),
        "use_scaling_filter": AuditRule("False", "low", "Scaling adds GPU overhead"),
        "use_deposterize": AuditRule(
            "False", "low", "Post-processing adds GPU overhead"
        ),
        "backend_multithreading": AuditRule(
            "False", "low", "Backend multithreading adds driver overhead"
        ),
        "efb_access_enable": AuditRule(
            "False", "low", "EFB access is slow and unnecessary for Melee"
        ),
        "enable_gpu_texture_decoding": AuditRule(
            "True", "low", "Offloads texture decoding to the GPU"
        ),
        "borderless_fullscreen": AuditRule(
            "False",
            "medium",
            "Borderless routes Dolphin through the desktop compositor; "
            "exclusive fullscreen is the lower-latency scanout path",
        ),
        "smooth_early_presentation": AuditRule(
            "False",
            "medium",
            "Smooth Early Presentation (mainline Dolphin only) delays presentation "
            "slightly to regularise pacing. It is a pacing aid, not a latency "
            "feature, and every Slippi profile targets it off",
        ),
        "sync_gpu": AuditRule(
            "False", "medium", "GPU sync adds latency - disable for competitive play"
        ),
        "timing_variance": AuditRule(
            "8", "low", "Tighter timing-drift allowance than Dolphin's default of 40 ms"
        ),
        "time_stretching": AuditRule(
            "False", "low", "Audio time stretching adds processing overhead"
        ),
    }

    # Managed keys deliberately excluded from audit, with the reason. Enforced
    # by tests/test_handlers/test_dolphin.py so a new key map entry cannot be
    # added without an explicit audit decision.
    UNAUDITED_KEYS: dict[str, str] = {
        "cpu_thread": "G-SYNC profiles manage dual-core emulation.",
        "vsync": (
            "Profile-dependent: the competitive no-sync lane targets False while "
            "slippi-melee-console-parity targets True."
        ),
    }

    def detect(self) -> dict[str, Any]:
        """Detect current Dolphin configuration state.

        Every key in ``GFX_KEY_MAP`` / ``DOLPHIN_KEY_MAP`` is read, so adding a
        managed key automatically surfaces it here rather than requiring a
        parallel hand-written list to be kept in sync.
        """
        current: dict[str, str | None] = {}
        result: dict[str, Any] = {
            "slippi_installed": self.slippi_base.exists(),
            "gfx_ini_exists": self.gfx_ini.exists(),
            "dolphin_ini_exists": self.dolphin_ini.exists(),
            "build_lineage": "unknown",
            "current_settings": current,
        }

        gfx_content: str | None = None
        if self.gfx_ini.exists():
            try:
                gfx_content = self.gfx_ini.read_text(encoding="utf-8")
            except OSError as e:
                logger.warning(f"Failed to read GFX.ini: {e}")

        if gfx_content is not None:
            for ini_key, _section in self.GFX_KEY_MAP.values():
                current[ini_key] = self._extract_value(gfx_content, ini_key)
            result["build_lineage"] = self._detect_build_lineage(gfx_content)

        if self.dolphin_ini.exists():
            try:
                dolphin_content = self.dolphin_ini.read_text(encoding="utf-8")
            except OSError as e:
                logger.warning(f"Failed to read Dolphin.ini: {e}")
            else:
                for ini_key, _section in self.DOLPHIN_KEY_MAP.values():
                    current[ini_key] = self._extract_value(dolphin_content, ini_key)

        return result

    def _detect_build_lineage(
        self, gfx_content: str
    ) -> Literal["ishiiruka", "mainline", "unknown"]:
        """Guess whether the netplay build is Ishiiruka- or mainline-derived.

        Ishiiruka-exclusive GFX.ini keys are a positive signal. Their absence is
        weaker evidence, so a config without them reports ``mainline`` only when
        it is otherwise populated; an empty/near-empty file stays ``unknown``.
        """
        if any(
            re.search(rf"^{marker}\s*=", gfx_content, re.MULTILINE)
            for marker in ISHIIRUKA_GFX_MARKERS
        ):
            return "ishiiruka"
        if re.search(r"^EFBScale\s*=", gfx_content, re.MULTILINE):
            return "mainline"
        return "unknown"

    def _extract_value(self, content: str, key: str, section: str | None = None) -> str | None:
        """Extract a value from INI content, optionally scoped to ``[section]``."""
        if section is not None:
            lines = content.splitlines(keepends=True)
            bounds = find_ini_section_bounds(lines, section)
            if bounds is None:
                return None
            scoped = "".join(lines[bounds[0]:bounds[1]])
            match = re.search(rf"^{re.escape(key)}\s*=\s*(.+)$", scoped, re.MULTILINE)
            return match.group(1).strip() if match else None
        match = re.search(rf"^{re.escape(key)}\s*=\s*(.+)$", content, re.MULTILINE)
        return match.group(1).strip() if match else None

    def _replace_value(self, content: str, key: str, old_value: str, new_value: str) -> str:
        """Replace a value in INI content safely without backreference injection."""
        pattern = rf"^({re.escape(key)}\s*=\s*){re.escape(old_value)}$"
        return re.sub(pattern, lambda m: f"{m.group(1)}{new_value}", content, flags=re.MULTILINE)

    def _upsert_value(self, content: str, section: str, key: str, value: str) -> tuple[str, str | None, bool]:
        """Update key value inside ``[section]`` if present, otherwise insert it into section."""
        lines = content.splitlines(keepends=True)
        bounds = find_ini_section_bounds(lines, section)
        if bounds is not None:
            start, end = bounds
            section_body = "".join(lines[start:end])
            current = self._extract_value(section_body, key)
            if current is not None:
                if current == value:
                    return content, current, False
                updated_body = self._replace_value(section_body, key, current, value)
                updated = "".join(lines[:start]) + updated_body + "".join(lines[end:])
                return updated, current, True
            if section_body and not section_body.endswith("\n"):
                section_body += "\n"
            section_body += f"{key} = {value}\n"
            updated = "".join(lines[:start]) + section_body + "".join(lines[end:])
            return updated, None, True

        suffix = "" if not content or content.endswith("\n") else "\n"
        updated = f"{content}{suffix}\n[{section}]\n{key} = {value}\n"
        return updated, None, True

    def apply(self, settings: dict[str, Any]) -> dict[str, Any]:
        """Apply Dolphin configuration targets.

        Args:
            settings: Dict with target values for each setting.

        Returns:
            Result dict with success status.
        """
        if not self.slippi_base.exists():
            return {
                "success": False,
                "error": f"{self.APP_LABEL} not found",
            }

        changes_made = []
        errors = []

        # Apply only keys explicitly provided by the profile.
        gfx_settings: list[tuple[str, str, str]] = []
        for input_key, (ini_key, section) in self.GFX_KEY_MAP.items():
            if input_key in settings and settings[input_key] is not None:
                gfx_settings.append((section, ini_key, str(settings[input_key])))

        if self.gfx_ini.exists():
            try:
                content = self.gfx_ini.read_text(encoding="utf-8")
                modified = False

                for section, key, target_value in gfx_settings:
                    content, previous, changed = self._upsert_value(content, section, key, target_value)
                    if changed:
                        prior = previous if previous is not None else "<missing>"
                        changes_made.append(f"GFX.ini: {key} {prior} -> {target_value}")
                        modified = True

                if modified:
                    atomic_write_text(self.gfx_ini, content)

            except OSError as e:
                errors.append(f"GFX.ini: {e}")

        dolphin_settings: list[tuple[str, str, str]] = []
        for input_key, (ini_key, section) in self.DOLPHIN_KEY_MAP.items():
            if input_key in settings and settings[input_key] is not None:
                dolphin_settings.append((section, ini_key, str(settings[input_key])))

        if self.dolphin_ini.exists():
            try:
                content = self.dolphin_ini.read_text(encoding="utf-8")
                modified = False

                for section, key, target_value in dolphin_settings:
                    content, previous, changed = self._upsert_value(content, section, key, target_value)
                    if changed:
                        prior = previous if previous is not None else "<missing>"
                        changes_made.append(f"Dolphin.ini: {key} {prior} -> {target_value}")
                        modified = True

                if modified:
                    atomic_write_text(self.dolphin_ini, content)

            except OSError as e:
                errors.append(f"Dolphin.ini: {e}")

        # Local Melee game INIs override Dolphin.ini at boot. Change only
        # existing overrides; do not create game files or touch Gecko codes.
        for path in self._game_ini_paths():
            if not path.is_file():
                continue
            try:
                content = read_config_text(path)
                lines = content.splitlines(keepends=True)
                bounds = find_ini_section_bounds(lines, "Core")
                if bounds is None:
                    continue
                start, end = bounds
                for index in range(start, end):
                    for setting, key in self.GAME_KEY_MAP.items():
                        if setting not in settings:
                            continue
                        match = re.match(rf"^(\s*{key}\s*=\s*)([^\r\n]*)(\r?\n)?$", lines[index], re.I)
                        if match and match.group(2).strip().lower() != str(settings[setting]).lower():
                            lines[index] = f"{match.group(1)}{settings[setting]}{match.group(3) or ''}"
                            changes_made.append(f"{path.name}: {key} -> {settings[setting]}")
                updated = "".join(lines)
                if updated != content:
                    write_config_text(path, updated)
            except OSError as e:
                errors.append(f"{path.name}: {e}")

        if errors:
            return {
                "success": False,
                "error": "; ".join(errors),
                "changes": changes_made,
            }

        if changes_made:
            logger.info(f"Dolphin config fixes applied: {changes_made}")
        else:
            logger.info("Dolphin configs already match ABSO targets")

        return {
            "success": True,
            "changes": changes_made,
        }

    def audit(self) -> list[Issue]:
        """Audit Dolphin config for latency issues.

        Driven off ``AUDIT_RULES`` so every managed key is either checked or
        explicitly waived in ``UNAUDITED_KEYS``. Returns standard ``Issue``
        instances matching the ``SettingsHandler.audit()`` contract.
        """
        issues: list[Issue] = []
        detection = self.detect()

        if not detection["slippi_installed"]:
            return issues  # No Slippi, no issues to report

        current = detection.get("current_settings", {})
        key_map = {**self.GFX_KEY_MAP, **self.DOLPHIN_KEY_MAP}

        for input_key, rule in self.AUDIT_RULES.items():
            ini_key = key_map[input_key][0]
            value = current.get(ini_key)
            # None means the key is absent: apply() will insert it, and an
            # absent key is not evidence of a wrong setting.
            if value is None or value == rule.expected:
                continue
            severity: Literal["critical", "warning", "info"] = (
                rule.severity if rule.severity in ("critical", "warning", "info") else "warning"  # type: ignore[assignment]
            )
            issues.append(
                Issue(
                    title=f"Dolphin {ini_key} is {value}",
                    severity=severity,
                    current_value=str(value),
                    optimal_value=str(rule.expected),
                    explanation=rule.reason,
                    category="dolphin",
                )
            )

        return issues

    def backup(self) -> dict[str, Any]:
        """Backup current Dolphin configuration files."""
        data: dict[str, Any] = {
            "slippi_installed": self.slippi_base.exists(),
            "gfx_ini": None,
            "dolphin_ini": None,
            "game_inis": {},
        }

        try:
            if self.gfx_ini.exists():
                data["gfx_ini"] = read_config_text(self.gfx_ini)
        except OSError as e:
            logger.warning(f"Failed to backup GFX.ini: {e}")

        try:
            if self.dolphin_ini.exists():
                data["dolphin_ini"] = read_config_text(self.dolphin_ini)
        except OSError as e:
            logger.warning(f"Failed to backup Dolphin.ini: {e}")

        for path in self._game_ini_paths():
            if path.is_file():
                data["game_inis"][path.name] = read_config_text(path)
        return data

    def restore(self, data: dict[str, Any]) -> bool:
        """Restore only the Dolphin keys managed by ABSO.

        Slippi keeps the renderer, ISO paths, controller choices, audio, and
        many other user-owned values in these same files.  Those live values
        must survive baseline restore and unrelated profile switches.
        """
        if not data.get("slippi_installed"):
            return True  # Nothing to restore if Slippi wasn't installed

        try:
            self._restore_managed_file(
                path=self.gfx_ini,
                backup_content=data.get("gfx_ini"),
                key_map=self.GFX_KEY_MAP,
            )
            self._restore_managed_file(
                path=self.dolphin_ini,
                backup_content=data.get("dolphin_ini"),
                key_map=self.DOLPHIN_KEY_MAP,
            )

            for path in self._game_ini_paths():
                if path.name in data.get("game_inis", {}):
                    self._restore_managed_file(
                        path=path,
                        backup_content=data["game_inis"][path.name],
                        key_map={key: (key, "Core") for key in self.GAME_KEY_MAP.values()},
                    )

            return True
        except OSError as e:
            logger.error(f"Failed to restore Dolphin config: {e}")
            return False

    def _game_ini_paths(self) -> list[Path]:
        folder = self.slippi_base / "User" / "GameSettings"
        return [folder / "GALE01.ini", folder / "GALE01r2.ini"]

    def verify_active(self, settings: dict[str, Any]) -> dict[str, Any]:
        """Verify saved config, including game-specific overrides loaded at boot."""
        if not self.slippi_base.exists():
            return {"all_active": False, "error": f"{self.APP_LABEL} not found"}
        results = {}
        for path, key_map in ((self.gfx_ini, self.GFX_KEY_MAP), (self.dolphin_ini, self.DOLPHIN_KEY_MAP)):
            if not path.is_file():
                return {"all_active": False, "error": f"{path.name} not found"}
            content = read_config_text(path)
            for setting, (key, section) in key_map.items():
                if setting not in settings or settings[setting] is None:
                    continue
                lines = content.splitlines()
                values = parse_ini_assignments(lines, section) if find_ini_section_bounds(lines, section) else {}
                current = next((value for name, value in values.items() if name.casefold() == key.casefold()), None)
                target = str(settings[setting])
                results[f"{path.name}:{key}"] = {"target": target, "current": current, "active": current is not None and current.lower() == target.lower()}
        for path in self._game_ini_paths():
            if not path.is_file():
                continue
            lines = read_config_text(path).splitlines()
            if not find_ini_section_bounds(lines, "Core"):
                continue
            values = {key.casefold(): value for key, value in parse_ini_assignments(lines, "Core").items()}
            for setting, key in self.GAME_KEY_MAP.items():
                if setting in settings and key.casefold() in values:
                    current = values[key.casefold()]
                    target = str(settings[setting])
                    results[f"{path.name}:{key}"] = {"target": target, "current": current, "active": current.lower() == target.lower()}
        return {"all_active": all(item["active"] for item in results.values()), "settings": results}

    def _restore_managed_file(
        self,
        *,
        path: Path,
        backup_content: str | None,
        key_map: dict[str, tuple[str, str]],
    ) -> None:
        """Merge backed-up managed keys into one existing Dolphin INI."""
        if backup_content is None or not path.is_file():
            return

        current_content = read_config_text(path)
        restored_content = current_content
        keys_by_section: dict[str, set[str]] = {}
        for ini_key, section in key_map.values():
            keys_by_section.setdefault(section, set()).add(ini_key)

        for section, managed_keys in keys_by_section.items():
            restored_content = restore_managed_key_lines(
                current_content=restored_content,
                backup_content=backup_content,
                managed_keys=managed_keys,
                section_name=section,
            )

        if restored_content != current_content:
            write_config_text(path, restored_content)
