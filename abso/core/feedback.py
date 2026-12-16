"""User bug reports: the user's words plus a scrubbed snapshot of their PC.

Reports are posted to a Discord webhook. The address is never committed (the
repository is public): the build copies ``~/.abso/feedback-webhook.txt`` into
the bundle (see ``abso.spec``). Without one, or when sending fails, the report
is saved to disk so nothing the user typed is lost.
"""

from __future__ import annotations

import json
import logging
import os
import re
import tempfile
import urllib.request
import uuid
from datetime import datetime
from pathlib import Path

from abso.__version__ import __version__
from abso.core.app_paths import app_data_dir, app_state_file

logger = logging.getLogger(__name__)

WEBHOOK_FILE_NAME = "feedback-webhook.txt"
_WEBHOOK_PREFIXES = ("https://discord.com/api/webhooks/", "https://discordapp.com/api/webhooks/")
_LOG_LINES = 400
_LOG_CHARS = 200_000
_CONTENT_CHARS = 2000


def webhook_url() -> str | None:
    """The configured webhook: the copy built into the app, else the user's own file."""
    candidates = (
        Path(__file__).resolve().parent.parent / "data" / WEBHOOK_FILE_NAME,
        Path.home() / ".abso" / WEBHOOK_FILE_NAME,
    )
    for path in candidates:
        if not path.is_file():
            continue
        url = path.read_text(encoding="utf-8-sig").strip()
        if url.startswith(_WEBHOOK_PREFIXES):
            return url
        logger.warning("Ignoring %s: it does not hold a Discord webhook address", path)
    return None


def scrub(text: str) -> str:
    """Remove the Windows user name, computer name and e-mail addresses."""
    # Any profile folder, however its separators are written or escaped.
    text = re.sub(r"(?i)([a-z]:[\\/]+Users[\\/]+)[^\\/\r\n\"']+", r"\1<user>", text)
    for name, label in (
        (os.environ.get("USERNAME", ""), "<user>"),
        (os.environ.get("COMPUTERNAME", ""), "<computer>"),
    ):
        # Very short names would blank out ordinary words.
        if len(name) >= 3:
            text = re.sub(rf"(?i)(?<![A-Za-z0-9]){re.escape(name)}(?![A-Za-z0-9])", label, text)
    return re.sub(r"[\w.+-]+@[\w-]+\.[\w.-]+", "<email>", text)


def _hardware_lines() -> list[str]:
    from abso.core.detector import HardwareDetector
    from abso.utils.os_release import detect_os_release

    hardware = HardwareDetector().detect_all()
    release = detect_os_release()
    gpu = hardware.get("gpu") or {}
    cpu = hardware.get("cpu") or {}
    lines = [
        f"Windows: build {release.build}.{release.ubr}",
        f"GPU: {gpu.get('name', 'unknown')} (driver {gpu.get('driver_version', 'unknown')})",
        f"CPU: {cpu.get('name', 'unknown')}",
        f"RAM: {(hardware.get('ram') or {}).get('total_gb', 'unknown')} GB",
    ]
    for monitor in hardware.get("monitors") or []:
        lines.append(
            f"Display: {monitor.get('resolution')} @ {monitor.get('refresh_rate')} Hz, "
            f"VRR {monitor.get('vrr_type') or monitor.get('vrr_supported')}"
            f"{', primary' if monitor.get('is_primary') else ''}"
        )
    return lines


def build_report() -> str:
    """Everything sent besides the user's message, already scrubbed."""
    lines = [f"computa {__version__}", f"Created: {datetime.now().isoformat(timespec='seconds')}"]
    try:
        lines += _hardware_lines()
    except Exception as e:  # a PC we cannot inspect is exactly what we want to hear about
        lines.append(f"Hardware detection failed: {e}")

    try:
        state = json.loads(app_state_file().read_text(encoding="utf-8-sig"))
        lines.append(f"Active profile: {state.get('current_profile') or 'none'}")
    except (OSError, ValueError):
        lines.append("Active profile: unknown")

    log_path = Path(tempfile.gettempdir()) / "abso_tray.log"
    try:
        log = log_path.read_text(encoding="utf-8-sig", errors="replace").splitlines()
    except OSError:
        log = ["(no tray log)"]
    errors = [line for line in log if "[ERROR]" in line][-5:]
    lines += ["", "Recent errors:", *(errors or ["(none)"])]
    lines += ["", f"Tray log (last {_LOG_LINES} lines):", "\n".join(log[-_LOG_LINES:])[-_LOG_CHARS:]]
    return scrub("\n".join(lines))


def _post(url: str, content: str, report: str) -> None:
    boundary = uuid.uuid4().hex
    # parse: [] so a report can never ping anyone in the channel.
    payload = json.dumps({"content": content, "allowed_mentions": {"parse": []}})
    body = (
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="payload_json"\r\n'
        "Content-Type: application/json\r\n\r\n"
        f"{payload}\r\n"
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="files[0]"; filename="report.txt"\r\n'
        "Content-Type: text/plain; charset=utf-8\r\n\r\n"
        f"{report}\r\n"
        f"--{boundary}--\r\n"
    ).encode("utf-8", errors="replace")
    request = urllib.request.Request(
        url,
        data=body,
        headers={
            "Content-Type": f"multipart/form-data; boundary={boundary}",
            "User-Agent": "computa-feedback",
        },
    )
    with urllib.request.urlopen(request, timeout=30):
        pass


def send_feedback(message: str) -> dict[str, object]:
    """Send one report. On any failure the report is saved and its path returned.

    Returns:
        ``{"sent": True}``, or ``{"sent": False, "reason": ..., "saved_to": ...}``.
    """
    report = build_report()
    gpu = next((line for line in report.splitlines() if line.startswith("GPU: ")), "GPU: unknown")
    content = f"**computa {__version__}** | {gpu}\n{message}"[:_CONTENT_CHARS]

    url = webhook_url()
    if url is None:
        reason = "This copy of computa has no report address."
    else:
        try:
            _post(url, content, report)
            return {"sent": True}
        except (OSError, ValueError) as e:
            # The address is a secret and urllib errors can carry it: keep the type only.
            logger.warning("Sending the report failed: %s", type(e).__name__)
            reason = "Couldn't reach the report service."

    folder = app_data_dir(create=True) / "reports"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"report-{datetime.now():%Y%m%d-%H%M%S}.txt"
    path.write_text(f"{message}\n\n{report}\n", encoding="utf-8")
    return {"sent": False, "reason": reason, "saved_to": str(path)}
