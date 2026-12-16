"""Hermetic tests for background auto-updating, SHA-256 verification, and tray wiring."""

from __future__ import annotations

import hashlib
import io
import json
import subprocess
import sys
import urllib.error
from datetime import UTC, datetime, timedelta
from pathlib import Path
from unittest.mock import patch

import pytest
from click.testing import CliRunner

from abso.core import updater
from abso.main import cli

REPO_ROOT = Path(__file__).resolve().parents[1]


class _FakeHttpResponse(io.BytesIO):
    def __init__(self, data: bytes, url: str) -> None:
        super().__init__(data)
        self.url = url

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False


def _make_release_json(
    tag: str,
    *,
    installer_url: str | None = "https://github.com/RJW34/computa/releases/download/v2.0.0/computa-setup.exe",
    checksums_url: str | None = "https://github.com/RJW34/computa/releases/download/v2.0.0/SHA256SUMS.txt",
) -> bytes:
    assets = []
    if installer_url:
        assets.append({"name": "computa-setup.exe", "browser_download_url": installer_url})
    if checksums_url:
        assets.append({"name": "SHA256SUMS.txt", "browser_download_url": checksums_url})
    return json.dumps(
        {
            "tag_name": tag,
            "html_url": f"https://github.com/RJW34/computa/releases/tag/{tag}",
            "assets": assets,
        }
    ).encode("utf-8")


T0 = datetime(2026, 12, 16, 12, 0, tzinfo=UTC)


def test_parse_sha256sums_supports_standard_and_binary_formats() -> None:
    digest = "a" * 64
    text = f"# comment\n{digest}  computa-setup.exe\n{'b' * 64} *computa-portable.exe\n"
    assert updater.parse_sha256sums(text, "computa-setup.exe") == digest
    assert updater.parse_sha256sums(text, "computa-portable.exe") == "b" * 64
    assert updater.parse_sha256sums(text, "missing.exe") is None


def test_trusted_download_url_requires_https_and_github_host() -> None:
    assert updater.is_trusted_download_url(
        "https://github.com/RJW34/computa/releases/download/v1.3.0/computa-setup.exe"
    )
    assert updater.is_trusted_download_url(
        "https://objects.githubusercontent.com/github-production-release-asset/foo"
    )
    assert not updater.is_trusted_download_url(
        "http://github.com/RJW34/computa/releases/download/v1.3.0/computa-setup.exe"
    )
    assert not updater.is_trusted_download_url("https://evil.example.com/computa-setup.exe")


def test_stage_update_verifies_sha256_and_gates_by_time(tmp_path: Path) -> None:
    installer_bytes = b"MZ-fake-signed-installer-payload"
    expected_hash = hashlib.sha256(installer_bytes).hexdigest()
    checksums_bytes = f"{expected_hash}  computa-setup.exe\n".encode()
    release_bytes = _make_release_json("v9.9.0")

    calls: list[str] = []

    def fake_urlopen(req, timeout=0):
        url = req.full_url
        calls.append(url)
        if url.endswith("/releases/latest"):
            return _FakeHttpResponse(release_bytes, url)
        if url.endswith("SHA256SUMS.txt"):
            return _FakeHttpResponse(checksums_bytes, url)
        if url.endswith("computa-setup.exe"):
            return _FakeHttpResponse(
                installer_bytes,
                "https://objects.githubusercontent.com/release/computa-setup.exe",
            )
        raise AssertionError(f"unexpected url: {url}")

    state_file = tmp_path / "update-state.json"
    updates_dir = tmp_path / "updates"

    with patch("urllib.request.urlopen", side_effect=fake_urlopen):
        first = updater.stage_update(
            auto=True,
            current_version="1.3.0",
            state_path=state_file,
            updates_dir=updates_dir,
            now=T0,
        )
        assert first["status"] == "ready_to_install"
        assert first["update_available"] is True
        assert first["sha256"] == expected_hash
        staged = Path(first["installer_path"])
        assert staged.is_file()
        assert staged.read_bytes() == installer_bytes
        assert len(calls) == 3

        # A second background check shortly after makes zero network requests.
        second = updater.stage_update(
            auto=True,
            current_version="1.3.0",
            state_path=state_file,
            updates_dir=updates_dir,
            now=T0 + timedelta(hours=1),
        )
        assert second["status"] == "checked_recently"
        assert len(calls) == 3

        # Once the interval has passed it checks again and reuses the already-verified installer on disk.
        third = updater.stage_update(
            auto=True,
            current_version="1.3.0",
            state_path=state_file,
            updates_dir=updates_dir,
            now=T0 + timedelta(hours=7),
        )
        assert third["status"] == "ready_to_install"
        # Only /releases/latest + SHA256SUMS.txt fetched; installer reused from disk.
        assert len(calls) == 5


def test_stage_update_rejects_sha256_mismatch_and_cleans_partial(tmp_path: Path) -> None:
    installer_bytes = b"tampered-bytes"
    wrong_hash = "0" * 64
    checksums_bytes = f"{wrong_hash}  computa-setup.exe\n".encode()
    release_bytes = _make_release_json("v9.9.0")

    def fake_urlopen(req, timeout=0):
        url = req.full_url
        if url.endswith("/releases/latest"):
            return _FakeHttpResponse(release_bytes, url)
        if url.endswith("SHA256SUMS.txt"):
            return _FakeHttpResponse(checksums_bytes, url)
        return _FakeHttpResponse(installer_bytes, url)

    updates_dir = tmp_path / "updates"
    with patch("urllib.request.urlopen", side_effect=fake_urlopen):
        result = updater.stage_update(
            auto=True,
            current_version="1.3.0",
            state_path=tmp_path / "update-state.json",
            updates_dir=updates_dir,
        )

    assert result["status"] == "download_failed"
    assert "SHA-256 mismatch" in result["error"]
    assert not list(updates_dir.rglob("*.exe"))
    assert not list(updates_dir.rglob("*.part"))


def test_stage_update_requires_checksums_asset(tmp_path: Path) -> None:
    release_bytes = _make_release_json("v9.9.0", checksums_url=None)

    def fake_urlopen(req, timeout=0):
        return _FakeHttpResponse(release_bytes, req.full_url)

    with patch("urllib.request.urlopen", side_effect=fake_urlopen):
        result = updater.stage_update(
            auto=True,
            current_version="1.3.0",
            state_path=tmp_path / "update-state.json",
            updates_dir=tmp_path / "updates",
        )

    assert result["status"] == "manual_update_required"
    assert result["update_available"] is True


def test_stage_update_network_error_does_not_burn_the_interval(tmp_path: Path) -> None:
    state_file = tmp_path / "update-state.json"
    err = urllib.error.URLError("offline at login")
    with patch("urllib.request.urlopen", side_effect=err):
        failed = updater.stage_update(
            auto=True,
            current_version="1.3.0",
            state_path=state_file,
            updates_dir=tmp_path / "updates",
        )

    assert failed["status"] == "network_error"
    assert updater.read_update_state(state_path=state_file).get("last_auto_check_at") is None


def test_cli_update_auto_stage_json(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path))
    release_bytes = _make_release_json("v0.0.1")

    with patch(
        "urllib.request.urlopen",
        return_value=_FakeHttpResponse(release_bytes, "https://api.github.com/repos/RJW34/computa/releases/latest"),
    ):
        runner = CliRunner()
        res = runner.invoke(cli, ["update", "--auto", "--stage", "--json"])

    assert res.exit_code == 0, res.output
    envelope = json.loads(res.output)
    assert envelope["success"] is True
    data = envelope["data"]
    assert data["status"] == "up_to_date"
    assert data["update_available"] is False


def test_installer_iss_and_tray_support_silent_autoupdate_relaunch() -> None:
    iss = (REPO_ROOT / "scripts" / "installer.iss").read_text(encoding="utf-8")
    assert "ShouldRelaunchTray" in iss
    assert "/RELAUNCHTRAY" in iss
    assert r'Filename: "{app}\abso\tray\computa-tray.exe"' in iss

    settings = (REPO_ROOT / "abso" / "tray" / "ABSO-Settings.ps1").read_text(encoding="utf-8")
    assert "autoUpdate = $true" in settings

    tray = (REPO_ROOT / "abso" / "tray" / "ABSO-Tray.ps1").read_text(encoding="utf-8")
    assert "Start-BootAutoUpdateCheck" in tray
    assert "Stop-BootAutoUpdateCheck" in tray


def test_update_keeps_the_users_profile_menu_cache() -> None:
    iss = (REPO_ROOT / "scripts" / "installer.iss").read_text(encoding="utf-8")
    lines = [line for line in iss.splitlines() if line.startswith("Source:")]
    wildcard = next(line for line in lines if r"abso\tray\*" in line)
    cache = next(line for line in lines if r"abso\tray\profile-catalog-cache.json" in line)
    assert 'Excludes: "profile-catalog-cache.json"' in wildcard
    assert "onlyifdoesntexist" in cache


@pytest.mark.skipif(sys.platform != "win32", reason="PowerShell 5.1 test")
def test_tray_installed_runtime_guard_distinguishes_install_from_dev_checkout(tmp_path: Path) -> None:
    """Test-TrayInstalledRuntime must return True for Program Files installs and False for dev checkouts."""
    session_watch = REPO_ROOT / "abso" / "tray" / "ABSO-SessionWatch.ps1"
    ps_script = tmp_path / "test_installed_guard.ps1"
    ps_quoted = str(session_watch).replace("'", "''")
    ps_script.write_text(
        "\n".join(
            [
                "$ErrorActionPreference = 'Stop'",
                "$tokens = $null; $errors = $null",
                f"$ast = [System.Management.Automation.Language.Parser]::ParseFile('{ps_quoted}', [ref]$tokens, [ref]$errors)",
                "if ($errors.Count) { throw ($errors | Out-String) }",
                "$fn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-TrayInstalledRuntime' }, $true) | Select-Object -First 1",
                "Invoke-Expression $fn.Extent.Text",
                "$script:ScriptDir = Join-Path $env:ProgramFiles 'computa\\abso\\tray'",
                "$installed = Test-TrayInstalledRuntime",
                "$script:ScriptDir = 'D:\\Code\\windowsoptimizerabso\\abso\\tray'",
                "$devCheckout = Test-TrayInstalledRuntime",
                "@{ installed = $installed; devCheckout = $devCheckout } | ConvertTo-Json -Compress",
            ]
        ),
        encoding="utf-8",
    )
    completed = subprocess.run(
        ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ps_script)],
        capture_output=True,
        text=True,
        check=False,
        timeout=20,
    )
    assert completed.returncode == 0, completed.stderr + completed.stdout
    data = json.loads(completed.stdout.strip())
    assert data == {"installed": True, "devCheckout": False}
