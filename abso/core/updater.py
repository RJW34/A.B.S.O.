"""Auto-update checker, SHA-256 verifier, and silent upgrade handoff.

Designed for two safe modes:
1. ``computa update --auto --stage --json`` (invoked asynchronously by the tray
   shortly after it starts and then hourly while no game is running):
   - Does nothing if it checked within the last ``AUTO_CHECK_INTERVAL``
     (``update-state.json``). Not tied to Windows boots: with Fast Startup a
     "Shut down" is not a new boot, so a once-per-boot check can go weeks.
   - Queries GitHub Releases ``/releases/latest`` over HTTPS.
   - Requires BOTH ``computa-setup.exe`` and ``SHA256SUMS.txt`` on trusted
     GitHub release hosts, downloads both, and verifies the installer's SHA-256
     digest via ``hmac.compare_digest`` before returning ``ready_to_install``.
   - Never launches an unverified installer; never overwrites a developer source
     checkout automatically.
2. ``computa update [--check] [--yes] [--json]`` (interactive/CLI invocation):
   - Lets users check or trigger a verified upgrade explicitly on demand.
"""

from __future__ import annotations

import contextlib
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from abso.__version__ import __version__
from abso.core.app_paths import app_data_dir, app_install_dir

DEFAULT_UPDATE_REPO = "RJW34/computa"
UPDATE_REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
INSTALLER_ASSET_NAME = "computa-setup.exe"
CHECKSUMS_ASSET_NAME = "SHA256SUMS.txt"
UPDATE_STATE_FILENAME = "update-state.json"
AUTO_CHECK_INTERVAL = timedelta(hours=6)

TRUSTED_DOWNLOAD_HOSTS = frozenset(
    {
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
    }
)
MAX_INSTALLER_BYTES = 250 * 1024 * 1024  # 250 MiB hard cap
MAX_CHECKSUMS_BYTES = 512 * 1024  # 512 KiB hard cap
_SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")


def version_sort_key(version: str) -> tuple[int, ...]:
    """Turn '1.2.3' (or 'v1.2.3-beta1') into a comparable numeric tuple."""
    core = version.strip().lstrip("vV").split("+", 1)[0].split("-", 1)[0]
    parts: list[int] = []
    for chunk in core.split("."):
        match = re.match(r"^(\d+)", chunk.strip())
        parts.append(int(match.group(1)) if match else 0)
    return tuple(parts)


def is_newer_version(candidate: str, current: str) -> bool:
    """Return True if *candidate* is strictly newer than *current* (semver-aware)."""
    cand_key = version_sort_key(candidate)
    curr_key = version_sort_key(current)
    if cand_key != curr_key:
        return cand_key > curr_key
    cand_pre = "-" in candidate.split("+", 1)[0]
    curr_pre = "-" in current.split("+", 1)[0]
    return curr_pre and not cand_pre


def resolve_update_repo(repo_override: str | None = None) -> str:
    """Validate and return the GitHub ``owner/repo`` target."""
    repo = (
        repo_override
        if repo_override is not None
        else os.environ.get("ABSO_UPDATE_REPO", DEFAULT_UPDATE_REPO)
    ).strip()
    if not UPDATE_REPO_RE.match(repo) or ".." in repo:
        raise ValueError(f"Invalid ABSO_UPDATE_REPO value: {repo!r} (expected 'owner/repo')")
    return repo


def is_trusted_download_url(url: str) -> bool:
    """Require HTTPS and a known GitHub release asset hostname."""
    if not url:
        return False
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme.lower() != "https":
        return False
    host = (parsed.hostname or "").lower()
    return host in TRUSTED_DOWNLOAD_HOSTS


def update_state_path(*, local_appdata: str | Path | None = None) -> Path:
    """Return path to the per-user auto-update state file."""
    return app_data_dir(local_appdata=local_appdata) / UPDATE_STATE_FILENAME


def read_update_state(*, state_path: Path | None = None) -> dict[str, Any]:
    """Load persisted update-check state, returning an empty dict if missing/corrupt."""
    path = state_path or update_state_path()
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def write_update_state(state: dict[str, Any], *, state_path: Path | None = None) -> None:
    """Atomically write persisted update-check state."""
    path = state_path or update_state_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(state, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def parse_sha256sums(content: str, target_filename: str = INSTALLER_ASSET_NAME) -> str | None:
    """Extract the expected lowercase SHA-256 hex digest for *target_filename*.

    Supports both standard ``sha256sum`` output (``<hex>  <name>`` / ``<hex> *<name>``)
    and ``<hex> <path/name>`` formats.
    """
    wanted = target_filename.lower()
    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        digest, name_part = parts[0].strip(), parts[1].strip().lstrip("*").strip()
        if not _SHA256_RE.match(digest):
            continue
        basename = name_part.replace("\\", "/").rsplit("/", 1)[-1].lower()
        if basename == wanted:
            return digest.lower()
    return None


def compute_file_sha256(path: Path) -> str:
    """Return lowercase SHA-256 hex digest of *path*."""
    hasher = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(1024 * 256)
            if not chunk:
                break
            hasher.update(chunk)
    return hasher.hexdigest().lower()


def _find_asset_url(assets: Any, filename: str) -> str | None:
    if not isinstance(assets, list):
        return None
    wanted = filename.lower()
    for item in assets:
        if not isinstance(item, dict):
            continue
        name = str(item.get("name") or "").strip().lower()
        if name == wanted:
            url = str(item.get("browser_download_url") or "").strip()
            return url or None
    return None


def fetch_latest_release(
    *,
    repo: str | None = None,
    current_version: str | None = None,
    timeout: float = 10.0,
) -> dict[str, Any]:
    """Query GitHub's latest release API and return normalized metadata."""
    resolved_repo = resolve_update_repo(repo)
    installed = (current_version if current_version is not None else __version__).strip()
    url = f"https://api.github.com/repos/{resolved_repo}/releases/latest"
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": f"computa/{installed}",
        },
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        payload = json.loads(response.read().decode("utf-8"))

    latest_tag = str(payload.get("tag_name") or "").strip()
    latest = latest_tag.lstrip("vV")
    update_available = bool(latest) and is_newer_version(latest, installed)
    assets = payload.get("assets") or []

    installer_url = _find_asset_url(assets, INSTALLER_ASSET_NAME)
    checksums_url = _find_asset_url(assets, CHECKSUMS_ASSET_NAME)

    return {
        "repo": resolved_repo,
        "installed_version": installed,
        "latest_version": latest or None,
        "latest_tag": latest_tag or None,
        "update_available": update_available,
        "release_url": payload.get("html_url"),
        "installer_url": installer_url,
        "checksums_url": checksums_url,
    }


def _download_bytes_trusted(url: str, *, max_bytes: int, timeout: float = 30.0) -> bytes:
    if not is_trusted_download_url(url):
        raise ValueError(f"Refusing untrusted download URL: {url}")
    request = urllib.request.Request(url, headers={"User-Agent": f"computa/{__version__}"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        final_url = getattr(response, "url", None) or url
        if not is_trusted_download_url(final_url):
            raise ValueError(f"Refusing untrusted redirect URL: {final_url}")
        chunks: list[bytes] = []
        total = 0
        while True:
            chunk = response.read(64 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise ValueError(f"Download exceeded {max_bytes} byte limit")
            chunks.append(chunk)
        return b"".join(chunks)


def _download_file_verified(
    url: str,
    dest_path: Path,
    *,
    expected_sha256: str,
    max_bytes: int = MAX_INSTALLER_BYTES,
    timeout: float = 90.0,
) -> str:
    if not is_trusted_download_url(url):
        raise ValueError(f"Refusing untrusted installer URL: {url}")
    if not _SHA256_RE.match(expected_sha256):
        raise ValueError("Invalid expected SHA-256 digest")

    dest_path.parent.mkdir(parents=True, exist_ok=True)

    # Reuse already-verified copy on disk if its SHA-256 matches exactly.
    if dest_path.is_file():
        existing_hash = compute_file_sha256(dest_path)
        if hmac.compare_digest(existing_hash, expected_sha256.lower()):
            return existing_hash

    part_path = dest_path.with_name(f"{dest_path.name}.{os.getpid()}.part")
    request = urllib.request.Request(url, headers={"User-Agent": f"computa/{__version__}"})
    hasher = hashlib.sha256()
    total = 0
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            final_url = getattr(response, "url", None) or url
            if not is_trusted_download_url(final_url):
                raise ValueError(f"Refusing untrusted installer redirect URL: {final_url}")
            with part_path.open("wb") as fh:
                while True:
                    chunk = response.read(256 * 1024)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > max_bytes:
                        raise ValueError(
                            f"Installer exceeded maximum allowed size ({max_bytes} bytes)"
                        )
                    fh.write(chunk)
                    hasher.update(chunk)

        actual_sha256 = hasher.hexdigest().lower()
        if not hmac.compare_digest(actual_sha256, expected_sha256.lower()):
            raise ValueError(
                f"SHA-256 mismatch for {dest_path.name}: expected {expected_sha256.lower()}, "
                f"got {actual_sha256}"
            )
        os.replace(part_path, dest_path)
        return actual_sha256
    except Exception:
        with contextlib.suppress(OSError):
            part_path.unlink()
        raise


def is_installed_runtime(executable_path: Path | None = None) -> bool:
    """Return True when running from an installed computa root (not a git dev checkout)."""
    target = (executable_path or Path(sys.executable)).resolve()
    try:
        install_root = app_install_dir(prefer_existing_legacy=False).resolve()
        if target.is_relative_to(install_root):
            return True
    except Exception:
        pass
    try:
        legacy_root = app_data_dir().resolve()
        if target.is_relative_to(legacy_root):
            return True
    except Exception:
        pass
    return False


def stage_update(
    *,
    auto: bool = False,
    check_only: bool = False,
    repo: str | None = None,
    current_version: str | None = None,
    state_path: Path | None = None,
    updates_dir: Path | None = None,
    now: datetime | None = None,
) -> dict[str, Any]:
    """Check for a newer release and optionally download + SHA-256-verify the installer."""
    installed = (current_version if current_version is not None else __version__).strip()
    checked_at = now or datetime.now(UTC)
    state = read_update_state(state_path=state_path)

    last_auto = str(state.get("last_auto_check_at") or "")
    if auto and last_auto and timedelta() <= checked_at - datetime.fromisoformat(last_auto) < (
        AUTO_CHECK_INTERVAL
    ):
        return {
            "status": "checked_recently",
            "update_available": False,
            "installed_version": installed,
            "latest_version": state.get("last_seen_version"),
            "release_url": state.get("last_release_url"),
        }

    try:
        release = fetch_latest_release(repo=repo, current_version=installed)
    except urllib.error.HTTPError as exc:
        return {
            "status": "network_error",
            "update_available": False,
            "installed_version": installed,
            "error": (
                f"Update check failed: HTTP {exc.code}"
                + (" (no releases published yet?)" if exc.code == 404 else "")
            ),
        }
    except Exception as exc:
        return {
            "status": "network_error",
            "update_available": False,
            "installed_version": installed,
            "error": f"Update check failed: {exc}",
        }

    state["last_checked_at"] = checked_at.isoformat()
    state["last_seen_version"] = release["latest_version"]
    state["last_release_url"] = release["release_url"]

    if not release["update_available"]:
        if auto:
            state["last_auto_check_at"] = checked_at.isoformat()
        write_update_state(state, state_path=state_path)
        return {
            **release,
            "status": "up_to_date",
        }

    if check_only:
        if auto:
            state["last_auto_check_at"] = checked_at.isoformat()
        write_update_state(state, state_path=state_path)
        return {
            **release,
            "status": "update_available",
        }

    installer_url = release.get("installer_url")
    checksums_url = release.get("checksums_url")
    if not installer_url or not checksums_url:
        if auto:
            state["last_auto_check_at"] = checked_at.isoformat()
        write_update_state(state, state_path=state_path)
        return {
            **release,
            "status": "manual_update_required",
            "error": (
                f"Release v{release['latest_version']} does not publish both "
                f"{INSTALLER_ASSET_NAME} and {CHECKSUMS_ASSET_NAME} for verified auto-update."
            ),
        }

    try:
        checksums_raw = _download_bytes_trusted(
            checksums_url, max_bytes=MAX_CHECKSUMS_BYTES
        ).decode("utf-8", errors="replace")
        expected_sha256 = parse_sha256sums(checksums_raw, INSTALLER_ASSET_NAME)
        if not expected_sha256:
            raise ValueError(f"{CHECKSUMS_ASSET_NAME} has no entry for {INSTALLER_ASSET_NAME}")

        version_slug = re.sub(r"[^0-9A-Za-z._-]", "_", str(release["latest_version"]))
        base_updates = updates_dir or (app_data_dir(create=True) / "updates")
        installer_path = base_updates / version_slug / INSTALLER_ASSET_NAME
        verified_sha256 = _download_file_verified(
            installer_url,
            installer_path,
            expected_sha256=expected_sha256,
        )
    except Exception as exc:
        return {
            **release,
            "status": "download_failed",
            "error": str(exc),
        }

    if auto:
        state["last_auto_check_at"] = checked_at.isoformat()
    state["staged_version"] = release["latest_version"]
    state["staged_installer"] = str(installer_path)
    state["staged_sha256"] = verified_sha256
    write_update_state(state, state_path=state_path)

    return {
        **release,
        "status": "ready_to_install",
        "installer_path": str(installer_path),
        "sha256": verified_sha256,
    }


def launch_silent_installer(
    installer_path: Path,
    *,
    relaunch_tray: bool = True,
) -> subprocess.Popen[Any]:
    """Launch a verified Inno Setup installer silently without blocking."""
    resolved = Path(installer_path).resolve()
    if not resolved.is_file():
        raise FileNotFoundError(f"Verified installer not found: {resolved}")
    cmd = [
        str(resolved),
        "/VERYSILENT",
        "/SUPPRESSMSGBOXES",
        "/NORESTART",
        "/SP-",
        "/CLOSEAPPLICATIONS",
    ]
    if relaunch_tray:
        cmd.append("/RELAUNCHTRAY")
    creationflags = 0
    if sys.platform == "win32":
        creationflags = (
            getattr(subprocess, "DETACHED_PROCESS", 0)
            | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        )
    return subprocess.Popen(cmd, creationflags=creationflags, close_fds=True)
