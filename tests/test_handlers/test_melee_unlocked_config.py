"""Tests for MeleeUnlockedConfigHandler (port-settings.ini fps line only)."""

from __future__ import annotations

from pathlib import Path

import pytest

from abso.settings import melee_unlocked_config as module
from abso.settings.melee_unlocked_config import MeleeUnlockedConfigHandler

SAMPLE = "fps -1\r\nscale 0\r\nvsync 1\r\nreflex 2\r\nlook_saved_fps -1\r\nlowspec_prev_fps -1\r\nhdroutput 1\r\n"


@pytest.fixture
def settings_file(tmp_path: Path) -> Path:
    path = tmp_path / "MeleeUnlocked" / "port-settings.ini"
    path.parent.mkdir()
    path.write_bytes(SAMPLE.encode("utf-8"))
    return path


@pytest.fixture
def game_closed(monkeypatch):
    monkeypatch.setattr(module.proc_actions, "snapshot_running_processes", lambda: [(4, 0, "System")])


@pytest.fixture
def game_running(monkeypatch):
    monkeypatch.setattr(
        module.proc_actions, "snapshot_running_processes", lambda: [(4, 0, "System"), (99, 4, "melee_source.exe")]
    )


def test_apply_changes_only_the_fps_line_and_keeps_crlf(settings_file: Path, game_closed) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)

    result = handler.apply({"fps": 0})

    assert result["success"] is True
    assert result["changes"] == ["fps -1 -> 0"]
    assert result["changed_keys"] == ["fps"]
    assert settings_file.read_bytes().decode("utf-8") == SAMPLE.replace("fps -1\r\n", "fps 0\r\n", 1)


def test_apply_is_idempotent(settings_file: Path, game_closed) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)
    before = settings_file.stat().st_mtime_ns

    result = handler.apply({"fps": "-1"})

    assert result["success"] is True
    assert result["changes"] == []
    assert result["changed_keys"] == []
    assert settings_file.stat().st_mtime_ns == before


def test_apply_and_preflight_refuse_while_game_runs(settings_file: Path, game_running) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)

    preflight = handler.preflight({"fps": 0})
    result = handler.apply({"fps": 0})

    assert preflight["success"] is False
    assert "melee_source.exe" in preflight["error"]
    assert "close the game first" in preflight["error"]
    assert result["success"] is False
    assert settings_file.read_bytes().decode("utf-8") == SAMPLE


def test_apply_refuses_when_process_list_is_unreadable(settings_file: Path, monkeypatch) -> None:
    monkeypatch.setattr(module.proc_actions, "snapshot_running_processes", lambda: None)

    result = MeleeUnlockedConfigHandler(settings_file).apply({"fps": 0})

    assert result["success"] is False
    assert "was not changed" in result["error"]
    assert settings_file.read_bytes().decode("utf-8") == SAMPLE


@pytest.mark.parametrize("settings", [{"vsync": 0}, {"fps": -2}, {"fps": True}, {"fps": "fast"}])
def test_apply_rejects_other_keys_and_bad_values(settings_file: Path, game_closed, settings) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)

    assert handler.preflight(settings)["success"] is False
    assert handler.apply(settings)["success"] is False
    assert settings_file.read_bytes().decode("utf-8") == SAMPLE


def test_apply_appends_missing_fps_line(settings_file: Path, game_closed) -> None:
    settings_file.write_bytes(b"scale 0\r\nvsync 1")

    result = MeleeUnlockedConfigHandler(settings_file).apply({"fps": 0})

    assert result["changes"] == ["fps <missing> -> 0"]
    assert settings_file.read_bytes() == b"scale 0\r\nvsync 1\r\nfps 0\r\n"


def test_missing_file_fails_cleanly(tmp_path: Path, game_closed) -> None:
    handler = MeleeUnlockedConfigHandler(tmp_path / "nope" / "port-settings.ini")

    assert handler.preflight({"fps": 0})["success"] is False
    assert handler.apply({"fps": 0})["success"] is False
    assert handler.backup() == {"config_found": False, "path": str(handler.settings_path)}
    assert handler.restore(handler.backup()) is True


def test_backup_restore_puts_back_only_fps(settings_file: Path, game_closed) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)
    data = handler.backup()
    assert data["values"] == {"fps": "-1"}
    assert data["content"] == SAMPLE

    handler.apply({"fps": 0})
    # The game later rewrites other lines; restore must keep those.
    settings_file.write_bytes(settings_file.read_bytes().replace(b"scale 0", b"scale 2"))

    assert handler.restore(data) is True
    restored = settings_file.read_bytes().decode("utf-8")
    assert restored.startswith("fps -1\r\nscale 2\r\n")


def test_restore_refuses_while_game_runs_unless_already_restored(settings_file: Path, monkeypatch) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)
    data = handler.backup()
    monkeypatch.setattr(
        module.proc_actions, "snapshot_running_processes", lambda: [(99, 4, "melee_port.exe")]
    )

    assert handler.restore(data) is True  # fps already matches: nothing to write
    settings_file.write_bytes(SAMPLE.replace("fps -1", "fps 0", 1).encode("utf-8"))
    assert handler.restore(data) is False
    assert settings_file.read_bytes().startswith(b"fps 0\r\n")


def test_verify_and_detect_read_the_fps_line(settings_file: Path) -> None:
    handler = MeleeUnlockedConfigHandler(settings_file)

    assert handler.detect()["fps"] == "-1"
    assert handler.verify_active({"fps": -1})["all_active"] is True
    mismatch = handler.verify_active({"fps": 0})
    assert mismatch["all_active"] is False
    assert mismatch["settings"]["port-settings.ini:fps"] == {"target": "0", "current": "-1", "active": False}


def test_default_path_honours_install_dir_override(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setenv(module.INSTALL_DIR_ENV, str(tmp_path))
    assert MeleeUnlockedConfigHandler().settings_path == tmp_path / "port-settings.ini"

    monkeypatch.delenv(module.INSTALL_DIR_ENV)
    monkeypatch.setenv("SYSTEMDRIVE", "E:")
    assert module.default_settings_path() == Path("E:\\Games\\MeleeUnlocked\\port-settings.ini")
