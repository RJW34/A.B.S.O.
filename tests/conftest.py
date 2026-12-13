"""Pytest configuration and fixtures."""

from __future__ import annotations

import os
from pathlib import Path
from unittest.mock import MagicMock

import pytest

from abso.profiles.yaml_loader import YAMLProfileLoader

# Built-in catalog only. A developer's own ~/.abso/profiles would otherwise join
# the catalog (the applier builds its registry at import) and change snapshot,
# catalog-cache and invariant results from one machine to the next.
YAMLProfileLoader.USER_PROFILES_DIR = Path(__file__).resolve().parent / "_no_user_profiles"


def pytest_configure(config):
    """Use a per-process temp root so parallel pytest invocations do not collide."""
    if getattr(config.option, "basetemp", None):
        return
    runtime_root = Path(__file__).resolve().parents[1] / ".pytest-runtime"
    # pytest creates basetemp without parents; the root is gitignored, so it is
    # absent on a fresh clone and every tmp_path test would error at setup.
    runtime_root.mkdir(exist_ok=True)
    config.option.basetemp = str(runtime_root / f"pytest-{os.getpid()}")


@pytest.fixture(autouse=True)
def isolate_abso_user_state(tmp_path, tmp_path_factory, monkeypatch):
    """Keep tests from touching this PC's real ABSO app-data/state/config roots.

    Keeps ``abso_main.STATE_FILE`` / ``ROOT_DIR`` on ``tmp_path`` (so CLI tests
    writing to ``tmp_path / ".abso_state.json"`` work seamlessly) while placing
    ``USERPROFILE`` / ``HOME`` in a separate temp dir so directory-scanning
    tests still see a clean ``tmp_path``.
    """
    fake_home = tmp_path_factory.mktemp("abso_home")
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "LocalAppData"))
    monkeypatch.setenv("APPDATA", str(tmp_path / "RoamingAppData"))
    monkeypatch.setenv("USERPROFILE", str(fake_home))
    monkeypatch.setenv("HOME", str(fake_home))
    monkeypatch.delenv("ABSO_CONFIG", raising=False)
    # Backup/restore tests construct every registered handler; keep the
    # Melee Unlocked handler off the real C:\Games\MeleeUnlocked file.
    monkeypatch.setenv("ABSO_MELEE_UNLOCKED_DIR", str(tmp_path / "MeleeUnlocked"))

    import abso.main as abso_main

    monkeypatch.setattr(abso_main, "ROOT_DIR", tmp_path)
    monkeypatch.setattr(abso_main, "BACKUPS_DIR", tmp_path / "backups")
    monkeypatch.setattr(abso_main, "REPORTS_DIR", tmp_path / "reports")
    monkeypatch.setattr(abso_main, "STATE_FILE", tmp_path / ".abso_state.json")

    yield


@pytest.fixture
def mock_winreg(monkeypatch):
    """Mock winreg for tests that don't need real registry access."""
    mock = MagicMock()
    mock.HKEY_LOCAL_MACHINE = 0x80000002
    mock.HKEY_CURRENT_USER = 0x80000001
    mock.KEY_READ = 0x20019
    mock.KEY_ALL_ACCESS = 0xF003F
    mock.REG_DWORD = 4
    monkeypatch.setattr("winreg.OpenKey", mock.OpenKey)
    monkeypatch.setattr("winreg.QueryValueEx", mock.QueryValueEx)
    monkeypatch.setattr("winreg.SetValueEx", mock.SetValueEx)
    monkeypatch.setattr("winreg.CloseKey", mock.CloseKey)
    return mock


@pytest.fixture
def temp_backup_dir(tmp_path):
    """Create a temporary backup directory."""
    backup_dir = tmp_path / "backups"
    backup_dir.mkdir()
    return backup_dir
