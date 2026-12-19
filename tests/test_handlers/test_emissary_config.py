"""Tests for EmissaryConfigHandler (Emissary Config.toml: vsync and display mode)."""

from __future__ import annotations

from pathlib import Path

import pytest

from abso.settings import emissary_config as module
from abso.settings.emissary_config import EmissaryConfigHandler

SAMPLE = (
    "# Brawl Recompiled user configuration\r\n"
    "\r\n"
    "[video]\r\n"
    "widescreen = true\r\n"
    "# wait for the display when presenting\r\n"
    'vsync = "off"\r\n'
    'display_mode = "exclusive"  # window mode\r\n'
    "msaa = 4\r\n"
    "\r\n"
    "[audio]\r\n"
    "volume = 0.5\r\n"
    'vsync = "decoy"\r\n'
)


@pytest.fixture
def config_file(tmp_path: Path) -> Path:
    path = tmp_path / "UserData" / "Config.toml"
    path.parent.mkdir()
    path.write_bytes(SAMPLE.encode("utf-8"))
    return path


@pytest.fixture
def game_closed(monkeypatch):
    monkeypatch.setattr(module.proc_actions, "snapshot_running_processes", lambda: [(4, 0, "System")])


@pytest.fixture
def game_running(monkeypatch):
    monkeypatch.setattr(
        module.proc_actions, "snapshot_running_processes", lambda: [(4, 0, "System"), (9, 4, "WiiCompiled.exe")]
    )


def test_apply_changes_only_video_keys_and_keeps_crlf_and_comments(config_file: Path, game_closed) -> None:
    result = EmissaryConfigHandler(config_file).apply({"vsync": "auto", "display_mode": "borderless"})

    assert result["success"] is True
    assert result["changed_keys"] == ["vsync", "display_mode"]
    expected = SAMPLE.replace('vsync = "off"', 'vsync = "auto"', 1).replace(
        'display_mode = "exclusive"  # window mode', 'display_mode = "borderless"  # window mode'
    )
    assert config_file.read_bytes().decode("utf-8") == expected
    assert 'vsync = "decoy"' in expected  # the [audio] decoy is untouched


def test_apply_is_idempotent(config_file: Path, game_closed) -> None:
    handler = EmissaryConfigHandler(config_file)
    handler.apply({"vsync": "auto", "display_mode": "borderless"})
    before = config_file.stat().st_mtime_ns

    result = handler.apply({"vsync": "auto", "display_mode": "borderless"})

    assert result["success"] is True
    assert result["changes"] == []
    assert config_file.stat().st_mtime_ns == before


def test_missing_key_is_added_inside_the_video_table(tmp_path: Path, game_closed) -> None:
    path = tmp_path / "Config.toml"
    path.write_text('[video]\nwidescreen = true\n\n[audio]\nvolume = 1\n', encoding="utf-8")

    EmissaryConfigHandler(path).apply({"vsync": "auto"})

    assert path.read_text(encoding="utf-8") == '[video]\nwidescreen = true\nvsync = "auto"\n\n[audio]\nvolume = 1\n'


def test_missing_video_table_is_appended(tmp_path: Path, game_closed) -> None:
    path = tmp_path / "Config.toml"
    path.write_text("[audio]\nvolume = 1", encoding="utf-8")

    EmissaryConfigHandler(path).apply({"display_mode": "borderless"})

    assert path.read_text(encoding="utf-8") == '[audio]\nvolume = 1\n[video]\ndisplay_mode = "borderless"\n'


def test_refuses_while_emissary_runs_or_process_list_unreadable(config_file: Path, game_running, monkeypatch) -> None:
    handler = EmissaryConfigHandler(config_file)

    assert handler.preflight({"vsync": "auto"})["success"] is False
    assert "WiiCompiled.exe" in handler.apply({"vsync": "auto"})["error"]
    assert config_file.read_bytes().decode("utf-8") == SAMPLE

    monkeypatch.setattr(module.proc_actions, "snapshot_running_processes", lambda: None)
    result = handler.apply({"vsync": "auto"})
    assert result["success"] is False and "was not changed" in result["error"]


@pytest.mark.parametrize("settings", [{"vsync": "maybe"}, {"display_mode": "exclusive"}, {"msaa": "8"}])
def test_rejects_values_that_are_not_confirmed(config_file: Path, game_closed, settings) -> None:
    result = EmissaryConfigHandler(config_file).apply(settings)

    assert result["success"] is False
    assert config_file.read_bytes().decode("utf-8") == SAMPLE


def test_missing_config_is_reported_not_created(tmp_path: Path, game_closed) -> None:
    result = EmissaryConfigHandler(tmp_path / "Config.toml").apply({"vsync": "auto"})

    assert result["success"] is False
    assert "not found" in result["error"]


def test_backup_restore_round_trip_and_verify(config_file: Path, game_closed) -> None:
    handler = EmissaryConfigHandler(config_file)
    backup = handler.backup()
    assert backup["values"] == {"vsync": "off", "display_mode": "exclusive"}
    handler.apply({"vsync": "auto", "display_mode": "borderless"})

    verified = handler.verify_active({"vsync": "auto", "display_mode": "borderless"})
    assert verified["all_active"] is True

    assert handler.restore(backup) is True
    assert config_file.read_bytes().decode("utf-8") == SAMPLE
    assert handler.verify_active({"vsync": "auto"})["all_active"] is False


def test_detect_reads_values(config_file: Path) -> None:
    detected = EmissaryConfigHandler(config_file).detect()

    assert detected["config_found"] is True
    assert detected["vsync"] == "off"
    assert detected["display_mode"] == "exclusive"
