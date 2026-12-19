"""Emissary (Project+ online engine) ``Config.toml`` handler.

Emissary is the engine Brawl Online runs Project+ on. It is not Dolphin:
``WiiCompiled.exe`` is its own native program (Vulkan or Direct3D 12) with its
own settings file, so the Dolphin handlers never reach it. The file is
``%APPDATA%\\Brawl Online\\netplay\\emissary-recomp\\UserData\\Config.toml``.

Only two keys of the ``[video]`` table are managed, and only to values that
the shipped file and the engine's own strings confirm:

- ``vsync = "auto"``: the engine's comment says it waits for the display
  except on a G-SYNC / FreeSync screen whose refresh the frames would match,
  which is what the G-SYNC lanes want. Other spellings are not documented, so
  they are refused rather than guessed.
- ``display_mode = "borderless"``: an ordinary window to OBS, and the only
  mode G-SYNC reaches through the windowed path.

Frame interpolation, resolution, MSAA and the rest are the player's choice
and are left alone. The engine rewrites the file on exit, so apply and
restore refuse while ``WiiCompiled.exe`` runs.
"""

from __future__ import annotations

import logging
import os
import re
from pathlib import Path
from typing import Any

from abso.core import proc_actions
from abso.core.config_safety import find_ini_section_bounds, read_config_text, write_config_text
from abso.core.models import Issue
from abso.settings.base import SettingsHandler

logger = logging.getLogger(__name__)

GAME_EXECUTABLE = "wiicompiled.exe"
SECTION = "video"
# key -> accepted values (strings; written quoted)
ALLOWED_VALUES: dict[str, frozenset[str]] = {
    "vsync": frozenset({"auto"}),
    "display_mode": frozenset({"borderless"}),
}


def default_config_path() -> Path:
    """Return Emissary's ``Config.toml`` for the current user."""
    appdata = os.environ.get("APPDATA") or str(Path.home() / "AppData" / "Roaming")
    return Path(appdata) / "Brawl Online" / "netplay" / "emissary-recomp" / "UserData" / "Config.toml"


def _line_pattern(key: str) -> re.Pattern[str]:
    return re.compile(
        rf'^(?P<lead>[ \t]*{re.escape(key)}[ \t]*=[ \t]*)(?P<value>"[^"\r\n]*"|[^#\s]+)(?P<tail>[ \t]*(?:#[^\r\n]*)?)(?P<eol>\r?\n)?$'
    )


class EmissaryConfigHandler(SettingsHandler):
    """Set Emissary's vsync and display mode while the game is closed."""

    is_critical_verify = True

    def __init__(self, config_path: Path | None = None) -> None:
        self.config_path = config_path or default_config_path()

    # -- helpers -------------------------------------------------------------

    @staticmethod
    def _running() -> str | None:
        """Return the exe name if Emissary runs, ``"unknown"`` if the list is unreadable."""
        snapshot = proc_actions.snapshot_running_processes()
        if snapshot is None:
            return "unknown"
        return GAME_EXECUTABLE if any(name.lower() == GAME_EXECUTABLE for _pid, _ppid, name in snapshot) else None

    def _read_values(self, content: str) -> dict[str, str | None]:
        lines = content.splitlines(keepends=True)
        bounds = find_ini_section_bounds(lines, SECTION)
        values: dict[str, str | None] = dict.fromkeys(ALLOWED_VALUES)
        if bounds is None:
            return values
        for line in lines[bounds[0]:bounds[1]]:
            for key in ALLOWED_VALUES:
                match = _line_pattern(key).match(line)
                if match:
                    values[key] = match.group("value").strip('"')
        return values

    @staticmethod
    def _validate(settings: dict[str, Any]) -> tuple[dict[str, str], str | None]:
        unknown = sorted(set(settings) - set(ALLOWED_VALUES))
        if unknown:
            return {}, f"unsupported Emissary setting(s): {', '.join(unknown)}"
        targets = {key: str(value).strip().strip('"') for key, value in settings.items()}
        for key, value in targets.items():
            if value not in ALLOWED_VALUES[key]:
                return {}, f"{key} must be one of {', '.join(sorted(ALLOWED_VALUES[key]))}, got {value!r}"
        return targets, None

    def _write_block_reason(self) -> str | None:
        running = self._running()
        if running == "unknown":
            return "Could not read the process list to confirm Emissary is closed; Config.toml was not changed."
        if running:
            return (
                "Emissary (WiiCompiled.exe) is running. It rewrites Config.toml when it closes, "
                "so close it first, then switch profiles. Config.toml was not changed."
            )
        if not self.config_path.is_file():
            return f"Emissary config not found: {self.config_path}"
        return None

    def _write_values(self, targets: dict[str, str]) -> list[str]:
        """Rewrite only the target lines of ``[video]``; return ``key old -> new`` changes."""
        content = read_config_text(self.config_path)
        eol = "\r\n" if "\r\n" in content else "\n"
        lines = content.splitlines(keepends=True)
        changes: list[str] = []
        for key, target in targets.items():
            bounds = find_ini_section_bounds(lines, SECTION)
            new_text = f'{key} = "{target}"'
            if bounds is None:
                if lines and not lines[-1].endswith(("\n", "\r")):
                    lines[-1] += eol
                lines += [f"[{SECTION}]{eol}", new_text + eol]
                changes.append(f"{key} <missing> -> {target}")
                continue
            start, end = bounds
            for index in range(start, end):
                match = _line_pattern(key).match(lines[index])
                if match is None:
                    continue
                if match.group("value").strip('"') != target:
                    lines[index] = f'{match.group("lead")}"{target}"{match.group("tail")}{match.group("eol") or ""}'
                    changes.append(f"{key} {match.group('value').strip(chr(34))} -> {target}")
                break
            else:
                last = max((i for i in range(start, end) if lines[i].strip()), default=start - 1)
                if not lines[last].endswith(("\n", "\r")):
                    lines[last] += eol
                lines.insert(last + 1, new_text + eol)
                changes.append(f"{key} <missing> -> {target}")
        if changes:
            write_config_text(self.config_path, "".join(lines))
        return changes

    # -- SettingsHandler -----------------------------------------------------

    def detect(self) -> dict[str, Any]:
        result: dict[str, Any] = {"config_found": self.config_path.is_file(), "config_path": str(self.config_path)}
        if result["config_found"]:
            try:
                result.update(self._read_values(read_config_text(self.config_path)))
            except OSError as exc:
                result["error"] = str(exc)
        return result

    def audit(self) -> list[Issue]:
        # The profile lane owns the targets; nothing to audit generically.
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
            logger.info("Emissary Config.toml changed: %s", changes)
        return {
            "success": True,
            "changes": changes,
            "changed_keys": [change.split(" ", 1)[0] for change in changes],
            "applied": changes or [f"{key} already {value}" for key, value in targets.items()],
            "requires_reboot": False,
        }

    def backup(self) -> dict[str, Any]:
        data: dict[str, Any] = {"config_found": self.config_path.is_file(), "path": str(self.config_path)}
        if data["config_found"]:
            content = read_config_text(self.config_path)
            data["content"] = content
            data["values"] = self._read_values(content)
        return data

    def restore(self, data: dict[str, Any]) -> bool:
        if not data.get("config_found"):
            return True
        targets = {k: v for k, v in (data.get("values") or {}).items() if k in ALLOWED_VALUES and v is not None}
        if not targets:
            return True
        try:
            current = self._read_values(read_config_text(self.config_path)) if self.config_path.is_file() else {}
        except OSError as exc:
            logger.error("Failed to read %s for restore: %s", self.config_path, exc)
            return False
        if all(current.get(k) == v for k, v in targets.items()):
            return True
        reason = self._write_block_reason()
        if reason:
            logger.error("Emissary restore skipped: %s", reason)
            return False
        # The backed-up value may be one apply() would refuse (an older or
        # hand-edited spelling), so write it directly rather than via _validate.
        try:
            self._write_values(targets)
        except OSError as exc:
            logger.error("Failed to restore %s: %s", self.config_path, exc)
            return False
        return True

    def verify_active(self, settings: dict[str, Any]) -> dict[str, Any]:
        targets, error = self._validate(settings)
        if error:
            return {"all_active": False, "error": error}
        if not self.config_path.is_file():
            return {"all_active": False, "error": f"{self.config_path} not found"}
        current = self._read_values(read_config_text(self.config_path))
        results = {
            f"Config.toml:{key}": {"target": target, "current": current.get(key), "active": current.get(key) == target}
            for key, target in targets.items()
        }
        return {"all_active": all(item["active"] for item in results.values()), "settings": results}
