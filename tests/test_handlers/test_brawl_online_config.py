"""Tests for BrawlOnlineConfigHandler and the Brawl Online example profiles."""

from __future__ import annotations

from pathlib import Path

import pytest

from abso.core import proc_actions
from abso.profiles.yaml_loader import YAMLProfileLoader
from abso.settings.brawl_online_config import BrawlOnlineConfigHandler
from abso.settings.emissary_config import EmissaryConfigHandler

EXAMPLES = Path(__file__).resolve().parents[2] / "docs" / "examples" / "user-profiles"

TARGETS = {
    "vsync": "False",
    "sync_gpu": "False",
    "rush_frame_presentation": "True",
    "shader_compilation_mode": "2",
}


@pytest.fixture
def brawl(tmp_path: Path, monkeypatch) -> Path:
    """A Brawl Online install as the launcher leaves it before Dolphin first runs."""
    monkeypatch.setenv("APPDATA", str(tmp_path))
    monkeypatch.setattr(proc_actions, "snapshot_running_processes", lambda: [(1, 0, "explorer.exe")])
    config = tmp_path / "Brawl Online" / "netplay" / "User" / "Config"
    config.mkdir(parents=True)
    (config / "Dolphin.ini").write_text(
        "[General]\nISOPaths = 1\nISOPath0 = C:\\ISOs\n[Core]\nDefaultISO = C:\\ISOs\\brawl.iso\n",
        encoding="utf-8",
    )
    return config


def test_apply_creates_missing_gfx_ini_and_keeps_user_values(brawl: Path) -> None:
    result = BrawlOnlineConfigHandler().apply(TARGETS)

    assert result["success"] is True
    gfx = (brawl / "GFX.ini").read_text(encoding="utf-8")
    assert "[Hardware]\nVSync = False" in gfx
    assert "ShaderCompilationMode = 2" in gfx
    core = (brawl / "Dolphin.ini").read_text(encoding="utf-8")
    assert "DefaultISO = C:\\ISOs\\brawl.iso" in core
    assert "ISOPath0 = C:\\ISOs" in core
    assert "SyncGPU = False" in core
    assert "RushFramePresentation = True" in core


def test_apply_is_idempotent_and_verifies(brawl: Path) -> None:
    handler = BrawlOnlineConfigHandler()
    handler.apply(TARGETS)
    second = handler.apply(TARGETS)

    assert second["changes"] == []
    assert handler.verify_active(TARGETS)["all_active"] is True


def test_apply_and_preflight_refuse_while_dolphin_runs(brawl: Path, monkeypatch) -> None:
    monkeypatch.setattr(proc_actions, "snapshot_running_processes", lambda: [(7, 1, "Dolphin.exe")])
    handler = BrawlOnlineConfigHandler()

    assert handler.preflight(TARGETS)["success"] is False
    result = handler.apply(TARGETS)
    assert result["success"] is False
    assert "close Brawl Online" in result["error"]
    assert not (brawl / "GFX.ini").exists()


def test_apply_refuses_when_process_list_unreadable(brawl: Path, monkeypatch) -> None:
    monkeypatch.setattr(proc_actions, "snapshot_running_processes", lambda: None)

    result = BrawlOnlineConfigHandler().apply(TARGETS)

    assert result["success"] is False
    assert not (brawl / "GFX.ini").exists()


def test_apply_reports_missing_install(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setenv("APPDATA", str(tmp_path))

    assert BrawlOnlineConfigHandler().apply(TARGETS) == {"success": False, "error": "Brawl Online not found"}


def test_restore_removes_only_keys_apply_added(brawl: Path) -> None:
    handler = BrawlOnlineConfigHandler()
    backup = handler.backup()
    handler.apply(TARGETS)

    assert handler.restore(backup) is True

    assert "VSync" not in (brawl / "GFX.ini").read_text(encoding="utf-8")
    core = (brawl / "Dolphin.ini").read_text(encoding="utf-8")
    assert "SyncGPU" not in core
    assert "DefaultISO = C:\\ISOs\\brawl.iso" in core


def test_restore_refuses_while_dolphin_runs(brawl: Path, monkeypatch) -> None:
    handler = BrawlOnlineConfigHandler()
    backup = handler.backup()
    handler.apply(TARGETS)
    monkeypatch.setattr(proc_actions, "snapshot_running_processes", lambda: [(7, 1, "dolphin.exe")])

    assert handler.restore(backup) is False
    assert "VSync = False" in (brawl / "GFX.ini").read_text(encoding="utf-8")


def test_game_inis_are_never_touched(brawl: Path) -> None:
    assert BrawlOnlineConfigHandler()._game_ini_paths() == []


@pytest.mark.parametrize("profile_id, vsync, vrr", [
    ("brawl-online-nosync", "off", "force_off"),
    ("brawl-online-gsync", "on", "allow"),
])
def test_example_profiles_load_with_handler_and_lane_settings(profile_id: str, vsync: str, vrr: str) -> None:
    profile = YAMLProfileLoader().load_directory(EXAMPLES)[profile_id].profile_class()

    assert any(isinstance(h, BrawlOnlineConfigHandler) for h in profile.get_handlers())
    assert profile.get_settings("NvidiaSettingsHandler")["vsync"] == vsync
    assert profile.get_settings("NvidiaSettingsHandler")["vrr_app_override"] == vrr
    keys = profile.get_settings("BrawlOnlineConfigHandler")
    assert set(keys) <= set(BrawlOnlineConfigHandler.GFX_KEY_MAP) | set(BrawlOnlineConfigHandler.DOLPHIN_KEY_MAP)
    assert keys["vsync"] == "False"
    assert profile.nvidia_binding_executables == ["Dolphin.exe", "WiiCompiled.exe"]
    # NVIDIA's predefined "Dolphin" profile owns Dolphin.exe; any other name fails the apply.
    assert profile.get_settings("NvidiaSettingsHandler")["profile_name"] == "Dolphin"


@pytest.mark.parametrize("profile_id", ["brawl-online-nosync", "brawl-online-gsync", "brawl-online-gsync-hdr-capture"])
def test_every_lane_covers_emissary(profile_id: str) -> None:
    """Emissary (WiiCompiled.exe) is its own program: same driver profile, its own Config.toml, no Low Latency."""
    profile = YAMLProfileLoader().load_directory(EXAMPLES)[profile_id].profile_class()

    assert any(isinstance(h, EmissaryConfigHandler) for h in profile.get_handlers())
    assert profile.get_settings("EmissaryConfigHandler") == {"vsync": "auto", "display_mode": "borderless"}
    assert "WiiCompiled.exe" in profile.nvidia_binding_executables
    assert "low_latency_mode" not in profile.get_settings("NvidiaSettingsHandler")
    assert profile.get_settings("RegistrySettingsHandler")["fullscreen_optimizations"]["WiiCompiled.exe"] is False


def test_example_streaming_profile_keeps_capture_tools_alive() -> None:
    profile = YAMLProfileLoader().load_directory(EXAMPLES)["brawl-online-gsync-hdr-capture"].profile_class()

    assert any(isinstance(h, BrawlOnlineConfigHandler) for h in profile.get_handlers())
    killset = profile.launch_process_killset()
    stopped = {image.lower() for image in killset.always_safe + killset.opt_in}
    assert stopped.isdisjoint({"obs64.exe", "medal.exe", "medalencoder.exe"})
    assert profile.get_settings("WindowsSettingsHandler")["hdr"] is True
    assert profile.get_settings("BrawlOnlineConfigHandler")["borderless_fullscreen"] == "True"
    assert profile.cpu_partition_policy == "background_only"
    assert "obs64.exe" in {image.lower() for image in profile.background_steer_images}
