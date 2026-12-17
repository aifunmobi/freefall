"""Regression checks for configuration, private storage, diagnostics and audio."""

import asyncio
import json
import os
import stat

import httpx
import pytest

from freefall import datadir
from freefall.audio.sources import resample, write_wav
from freefall.catalog import _write_cache
from freefall.cli import _local_servers, _local_up, main
from freefall.config import Config, ConfigError, load_config
from freefall.tasks import TaskStore


@pytest.mark.parametrize("raw", ["treu", " ", "2"])
def test_bad_boolean_does_not_disable_confirmation(tmp_path, monkeypatch, raw):
    cfg = tmp_path / "empty.toml"
    cfg.touch()
    monkeypatch.setenv("FREEFALL_CONFIRMATIONS", raw)
    with pytest.raises(ConfigError, match="FREEFALL_CONFIRMATIONS"):
        load_config(cfg)
    for text, expected in ((" YES ", True), ("Off", False)):
        monkeypatch.setenv("FREEFALL_CONFIRMATIONS", text)
        assert load_config(cfg).confirmations is expected


@pytest.mark.parametrize("vendor,alias", [("anthropic", "claude"), ("gemini", "google"), ("chatgpt", "codex")])
def test_app_provider_respects_same_service_alias(tmp_path, monkeypatch, vendor, alias):
    cfg = tmp_path / "empty.toml"
    cfg.touch()
    monkeypatch.setenv("FREEFALL_PROVIDER", alias + ":mine")
    assert load_config(cfg, app_provider=vendor + ":theirs").provider == alias + ":mine"
    assert load_config(cfg, app_provider="openrouter:x/y").provider == "openrouter:x/y"


def test_private_stores_and_reserved_path_characters(tmp_path):
    folder = tmp_path / "data#1%"
    _write_cache(folder / "catalog" / "list.json", 1.0, [])
    path = folder / "tasks.sqlite"
    for _ in range(2):
        db = TaskStore(path)
        db.add("review")
        db.close()
        if os.name == "posix":
            assert stat.S_IMODE(folder.stat().st_mode) == 0o700
            assert stat.S_IMODE(path.stat().st_mode) == 0o600
            path.chmod(0o644)
    assert not datadir._tasks_problem(path)
    (folder / datadir.NOTES_FILE).write_bytes(b"\xff")
    assert "UTF-8" in "\n".join(datadir.report(folder))


@pytest.mark.skipif(os.name != "posix", reason="POSIX mode checks")
def test_task_store_does_not_change_an_unrelated_file(tmp_path):
    source = tmp_path / "other"
    source.write_text("existing")
    source.chmod(0o644)
    for link in (tmp_path / "sym", tmp_path / "hard"):
        if link.name == "sym":
            link.symlink_to(source)
        else:
            link.hardlink_to(source)
        with pytest.raises(OSError):
            TaskStore(link)
        assert source.read_text() == "existing"
        assert stat.S_IMODE(source.stat().st_mode) == 0o644


@pytest.mark.parametrize("rate", [2**31, 1.5, True])
def test_invalid_wav_rate_keeps_existing_recording(tmp_path, rate):
    path = tmp_path / "voice.wav"
    path.write_bytes(b"keep")
    with pytest.raises(ValueError):
        write_wav(path, b"\0\0", rate)
    assert path.read_bytes() == b"keep"


def test_resample_rejects_invalid_input_even_at_equal_rates():
    with pytest.raises(ValueError):
        resample(b"x", 24000, 24000)
    with pytest.raises(ValueError):
        resample(b"", 0, 0)


def test_doctor_counts_valid_models_and_distinguishes_timeouts():
    def handler(request):
        assert request.extensions["timeout"]["read"] >= 2
        if request.url.port == 11434:
            raise httpx.ReadTimeout("slow", request=request)
        ids = [{"id": "  "}, {"id": 2}, {}, None]
        if request.url.port == 1234:
            ids.append({"id": "model"})
        return httpx.Response(200, json={"data": ids})

    result = asyncio.run(_local_servers(Config(), transport=httpx.MockTransport(handler)))
    assert _local_up(result) == {"lmstudio"}
    assert "timed out" in dict(result)["ollama"]


def test_replay_includes_the_recorded_reason(tmp_path, capsys):
    log = tmp_path / "session.jsonl"
    log.write_text(json.dumps(dict(type="run_done", t=0, status="error", summary="", error="Missing model")))
    assert main(["replay", str(log)]) == 0
    assert "error: Missing model" in capsys.readouterr().out


@pytest.mark.parametrize("op", ["observe", "tasks", "task_status"])
def test_unresponsive_control_query_times_out_and_closes(monkeypatch, op):
    from unittest.mock import AsyncMock, Mock
    from freefall import mcp

    async def run():
        writer = Mock()
        writer.drain = AsyncMock()
        reader = asyncio.StreamReader()
        monkeypatch.setattr(mcp, "QUERY_TIMEOUT_S", 0.01)
        monkeypatch.setattr(mcp, "socket_path", lambda port: "unused")
        monkeypatch.setattr(asyncio, "open_unix_connection", AsyncMock(return_value=(reader, writer)), raising=False)
        monkeypatch.setattr(mcp.Bridge, "_open_windows", AsyncMock(return_value=(reader, writer, "token")))
        bridge = mcp.Bridge()
        with pytest.raises(TimeoutError, match=op):
            await asyncio.wait_for(bridge.call(op), timeout=1)
        writer.close.assert_called_once()
        assert bridge.local is None

    asyncio.run(run())
