"""Melee Unlocked ``port-settings.ini`` handler (frame-rate line only).

Melee Unlocked is a native Windows build of Melee (``melee_source.exe`` /
``melee_port.exe``, D3D12, NVIDIA Reflex built in). It is not Dolphin, so the
Dolphin handlers never touch it. Its settings file is plain ``key value``
lines with no sections, next to the executables.

The game rewrites the whole file on exit and whenever a setting changes, so a
write while it runs would be lost (or worse, half-applied). This handler
therefore refuses to write while either executable is running, and it manages
one key only:

- ``fps``: ``-1`` follows the monitor (with G-SYNC the game's Reflex limiter
  holds refresh * (1 - refresh/3600), 275 fps at 300 Hz), ``0`` is unlocked,
  a positive number is a fixed cap.

Every other line, ``vsync`` included, is left as the game wrote it.

The install folder defaults to ``%SystemDrive%\\Games\\MeleeUnlocked``; set
``ABSO_MELEE_UNLOCKED_DIR`` to the folder that holds ``port-settings.ini`` when
the game lives elsewhere.
"""

from __future__ import annotations

import logging
import os
import re
from pathlib import Path
from typing import Any

from abso.core import proc_actions
from abso.core.config_safety import read_config_text, write_config_text
from abso.core.models import Issue
from abso.settings.base import SettingsHandler

logger = logging.getLogger(__name__)

GAME_EXECUTABLES: tuple[str, ...] = ("melee_source.exe", "melee_port.exe")
INSTALL_DIR_ENV = "ABSO_MELEE_UNLOCKED_DIR"
SETTINGS_FILE_NAME = "port-settings.ini"
MANAGED_KEYS: frozenset[str] = frozenset({"fps"})


def default_settings_path() -> Path:
    """Return the ``port-settings.ini`` path for this machine's install."""
    override = os.environ.get(INSTALL_DIR_ENV, "").strip()
    if override:
        return Path(override) / SETTINGS_FILE_NAME
    system_drive = os.environ.get("SYSTEMDRIVE", "C:")
    return Path(f"{system_drive}\\") / "Games" / "MeleeUnlocked" / SETTINGS_FILE_NAME


def _line_pattern(key: str) -> re.Pattern[str]:
    return re.compile(rf"^(?P<key>{re.escape(key)})[ \t]+(?P<value>[^\r\n]*?)[ \t]*(?P<eol>\r?\n)?$")


class MeleeUnlockedConfigHandler(SettingsHandler):
    """Set Melee Unlocked's frame-rate mode while the game is closed."""

    is_critical_verify = True

    def __init__(self, settings_path: Path | None = None) -> None:
        self.settings_path = settings_path or default_settings_path()

    # -- helpers -------------------------------------------------------------

    @staticmethod
    def running_game_executable() -> str | None:
        """Return the running game executable, or ``"unknown"`` if unreadable."""
        snapshot = proc_actions.snapshot_running_processes()
        if snapshot is None:
            return "unknown"
        running = {name.lower() for _pid, _ppid, name in snapshot}
        return next((exe for exe in GAME_EXECUTABLES if exe in running), None)

    def _read_value(self, content: str, key: str) -> str | None:
        pattern = _line_pattern(key)
        for line in content.splitlines(keepends=True):
            match = pattern.match(line)
            if match:
                return match.group("value")
        return None

    @staticmethod
    def _validate(settings: dict[str, Any]) -> tuple[dict[str, str], str | None]:
        unknown = sorted(set(settings) - MANAGED_KEYS)
        if unknown:
            return {}, f"unsupported Melee Unlocked setting(s): {', '.join(unknown)}"
        targets: dict[str, str] = {}
        for key, value in settings.items():
            if isinstance(value, bool) or not isinstance(value, int | str):
                return {}, f"{key} must be an integer, got {value!r}"
            try:
                number = int(str(value).strip())
            except ValueError:
                return {}, f"{key} must be an integer, got {value!r}"
            if number < -1:
                return {}, f"{key} must be -1 (follow monitor), 0 (unlocked) or a positive cap"
            targets[key] = str(number)
        return targets, None

    def _write_block_reason(self) -> str | None:
        running = self.running_game_executable()
        if running == "unknown":
            return (
                "Could not read the process list to confirm Melee Unlocked is closed; "
                f"{SETTINGS_FILE_NAME} was not changed."
            )
        if running:
            return (
                f"Melee Unlocked is running ({running}). It rewrites {SETTINGS_FILE_NAME} "
                "when it closes, so close the game first, then switch profiles. "
                f"{SETTINGS_FILE_NAME} was not changed."
            )
        if not self.settings_path.is_file():
            return f"Melee Unlocked settings file not found: {self.settings_path}"
        return None

    def _write_values(self, targets: dict[str, str]) -> list[str]:
        """Rewrite only the target lines; return ``key old -> new`` changes."""
        content = read_config_text(self.settings_path)
        lines = content.splitlines(keepends=True)
        changes: list[str] = []
        for key, target in targets.items():
            pattern = _line_pattern(key)
            for index, line in enumerate(lines):
                match = pattern.match(line)
                if match is None:
                    continue
                if match.group("value") != target:
                    lines[index] = f"{key} {target}{match.group('eol') or ''}"
                    changes.append(f"{key} {match.group('value')} -> {target}")
                break
            else:
                eol = "\r\n" if "\r\n" in content else "\n"
                if lines and not lines[-1].endswith(("\n", "\r")):
                    lines[-1] += eol
                lines.append(f"{key} {target}{eol}")
                changes.append(f"{key} <missing> -> {target}")
        if changes:
            write_config_text(self.settings_path, "".join(lines))
        return changes

    # -- SettingsHandler -----------------------------------------------------

    def detect(self) -> dict[str, Any]:
        result: dict[str, Any] = {
            "config_found": self.settings_path.is_file(),
            "config_path": str(self.settings_path),
        }
        if result["config_found"]:
            try:
                content = read_config_text(self.settings_path)
            except OSError as exc:
                result["error"] = str(exc)
            else:
                for key in sorted(MANAGED_KEYS):
                    result[key] = self._read_value(content, key)
        return result

    def audit(self) -> list[Issue]:
        # The right frame-rate mode is the profile's choice; nothing to audit.
        return []

    def preflight(self, settings: dict[str, Any]) -> dict[str, Any]:
        _targets, error = self._validate(settings)
        error = error or self._write_block_reason()
        return {"success": error is None, "error": error, "warnings": [], "notices": []}

    def apply(self, settings: dict[str, Any]) -> dict[str, Any]:
        targets, error = self._validate(settings)
        error = error or self._write_block_reason()
        if error:
            return {"success": False, "error": error, "changed_keys": [], "applied": []}
        try:
            changes = self._write_values(targets)
        except OSError as exc:
            return {"success": False, "error": str(exc), "changed_keys": [], "applied": []}
        if changes:
            logger.info("Melee Unlocked settings changed: %s", changes)
        return {
            "success": True,
            "changes": changes,
            "changed_keys": [change.split(" ", 1)[0] for change in changes],
            "applied": changes or [f"{key} already {value}" for key, value in targets.items()],
            "requires_reboot": False,
        }

    def backup(self) -> dict[str, Any]:
        data: dict[str, Any] = {"config_found": self.settings_path.is_file(), "path": str(self.settings_path)}
        if data["config_found"]:
            content = read_config_text(self.settings_path)
            # The whole file is kept for manual recovery; restore() only puts
            # back the managed keys.
            data["content"] = content
            data["values"] = {key: self._read_value(content, key) for key in sorted(MANAGED_KEYS)}
        return data

    def restore(self, data: dict[str, Any]) -> bool:
        if not data.get("config_found"):
            return True
        targets = {key: value for key, value in (data.get("values") or {}).items()
                   if key in MANAGED_KEYS and value is not None}
        if not targets:
            return True
        try:
            current = read_config_text(self.settings_path) if self.settings_path.is_file() else None
        except OSError as exc:
            logger.error("Failed to read %s for restore: %s", self.settings_path, exc)
            return False
        if current is not None and all(self._read_value(current, k) == v for k, v in targets.items()):
            return True
        reason = self._write_block_reason()
        if reason:
            logger.error("Melee Unlocked restore skipped: %s", reason)
            return False
        try:
            self._write_values(targets)
        except OSError as exc:
            logger.error("Failed to restore %s: %s", self.settings_path, exc)
            return False
        return True

    def verify_active(self, settings: dict[str, Any]) -> dict[str, Any]:
        targets, error = self._validate(settings)
        if error:
            return {"all_active": False, "error": error}
        if not self.settings_path.is_file():
            return {"all_active": False, "error": f"{self.settings_path} not found"}
        content = read_config_text(self.settings_path)
        results = {}
        for key, target in targets.items():
            current = self._read_value(content, key)
            results[f"{SETTINGS_FILE_NAME}:{key}"] = {
                "target": target,
                "current": current,
                "active": current == target,
            }
        return {"all_active": all(item["active"] for item in results.values()), "settings": results}
