"""Bug reports: scrubbing, what gets posted, and the save-to-disk fallback."""

from __future__ import annotations

import json
from email import message_from_bytes
from pathlib import Path

import pytest
from click.testing import CliRunner

from abso.core import feedback
from abso.main import cli

WEBHOOK = "https://discord.com/api/webhooks/1/secret-token"


@pytest.fixture(autouse=True)
def sandbox(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "local"))
    monkeypatch.setenv("USERNAME", "jsmith")
    monkeypatch.setenv("COMPUTERNAME", "GAMINGRIG")
    monkeypatch.setattr(feedback, "build_report", lambda: "GPU: AMD Radeon\nlog line")
    return tmp_path


def test_scrub_removes_who_the_user_is() -> None:
    text = (
        r"C:\Users\Jane Doe\AppData\x.log C:\\Users\\jsmith\\y D:/Users/bob/z "
        "owner jsmith on gamingrig, mail a.b@example.com, jsmithers stays"
    )

    scrubbed = feedback.scrub(text)

    for secret in ("Jane Doe", "bob", "gamingrig", "a.b@example.com"):
        assert secret not in scrubbed
    assert "owner <user> on <computer>" in scrubbed
    assert "jsmithers stays" in scrubbed


def test_send_posts_message_and_report(monkeypatch: pytest.MonkeyPatch) -> None:
    seen = {}

    class _Reply:
        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

    def fake_urlopen(request, timeout):
        seen["request"] = request
        return _Reply()

    monkeypatch.setattr(feedback, "webhook_url", lambda: WEBHOOK)
    monkeypatch.setattr(feedback.urllib.request, "urlopen", fake_urlopen)

    assert feedback.send_feedback("screen went black @everyone") == {"sent": True}

    request = seen["request"]
    header = f"Content-Type: {request.get_header('Content-type')}\r\n\r\n".encode()
    payload_part, file_part = message_from_bytes(header + request.data).get_payload()
    payload = json.loads(payload_part.get_payload())
    assert "screen went black" in payload["content"]
    assert "GPU: AMD Radeon" in payload["content"]
    assert payload["allowed_mentions"] == {"parse": []}
    assert file_part.get_filename() == "report.txt"
    assert "log line" in file_part.get_payload()


@pytest.mark.parametrize("url", [None, WEBHOOK])
def test_unsent_report_is_saved_without_leaking_the_address(
    url: str | None, monkeypatch: pytest.MonkeyPatch
) -> None:
    def fail(request, timeout):
        raise OSError(f"cannot reach {WEBHOOK}")

    monkeypatch.setattr(feedback, "webhook_url", lambda: url)
    monkeypatch.setattr(feedback.urllib.request, "urlopen", fail)

    result = feedback.send_feedback("it broke")

    assert result["sent"] is False
    assert "secret-token" not in json.dumps(result)
    assert Path(str(result["saved_to"])).read_text(encoding="utf-8").startswith("it broke\n")


def test_only_discord_addresses_are_used(sandbox: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(feedback.Path, "home", lambda: sandbox)
    (sandbox / ".abso").mkdir()
    (sandbox / ".abso" / feedback.WEBHOOK_FILE_NAME).write_text(
        "https://example.com/collect\n", encoding="utf-8"
    )

    assert feedback.webhook_url() is None


def test_cli_refuses_an_empty_message() -> None:
    result = CliRunner().invoke(cli, ["feedback", "   ", "--json"])

    assert result.exit_code == 1
    assert "Describe the problem first." in result.output
