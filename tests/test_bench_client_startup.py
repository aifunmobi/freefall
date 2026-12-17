"""The benchmark owns the process and its log until the first frame arrives."""

import asyncio
from unittest.mock import AsyncMock, Mock

import pytest

from freefall.bench_live import Bench
from freefall.config import Config


@pytest.fixture
def bench(tmp_path):
    bench = Bench(Config(), freefall=tmp_path / "client", fixture=tmp_path, out_dir=tmp_path)
    bench.hub = Mock(sessions=set())
    return bench


def test_failed_launch_closes_the_log(bench, tmp_path, monkeypatch):
    launch = AsyncMock(side_effect=FileNotFoundError("missing client"))
    monkeypatch.setattr(asyncio, "create_subprocess_exec", launch)

    with pytest.raises(FileNotFoundError, match="missing client"):
        asyncio.run(bench.client_up(tmp_path / "client.log"))

    assert launch.call_args.kwargs["stdout"].closed


@pytest.fixture
def connected(bench, monkeypatch):
    proc = Mock(wait=AsyncMock())
    session = Mock()

    async def launch(*args, stdout, **kwargs):
        proc.log = stdout
        bench.hub.sessions.add(session)
        return proc

    monkeypatch.setattr(asyncio, "create_subprocess_exec", launch)
    monkeypatch.setattr(asyncio, "sleep", AsyncMock())
    return proc, session


@pytest.mark.parametrize("error", [asyncio.CancelledError, RuntimeError])
def test_interrupted_first_frame_reaps_the_client(bench, connected, tmp_path, error):
    proc, session = connected
    session.ring.wait_first = AsyncMock(side_effect=error("interrupted"))
    with pytest.raises(error, match="interrupted"):
        asyncio.run(bench.client_up(tmp_path / "client.log"))

    proc.kill.assert_called_once_with()
    proc.wait.assert_awaited_once()
    assert proc.log.closed


def test_first_frame_hands_the_running_client_and_log_to_the_caller(bench, connected, tmp_path):
    proc, session = connected
    session.ring.wait_first = AsyncMock(return_value=True)
    child, active, log = asyncio.run(bench.client_up(tmp_path / "client.log"))
    with log:
        assert child is proc and active is session and log is proc.log and not log.closed
        proc.kill.assert_not_called()
        proc.wait.assert_not_awaited()


@pytest.mark.parametrize("error", [OSError, asyncio.CancelledError])
def test_a_failed_benchmark_run_restores_both_factories_and_reaps_the_client(bench, monkeypatch, error):
    from freefall.server import session

    original = session.get_provider, session.get_decider, bench.cfg.provider
    client = Mock(returncode=None, wait=AsyncMock())
    s = Mock(stop=AsyncMock())
    log = Mock()
    monkeypatch.setattr(bench, "fixture_up", AsyncMock())
    monkeypatch.setattr(bench, "client_up", AsyncMock(return_value=(client, s, log)))
    monkeypatch.setattr(bench, "_measure", AsyncMock(side_effect=error("cancelled")))
    with pytest.raises(error):
        asyncio.run(
            bench.run_one(
                "planner", 1, bytes(40), 16000, (0, 1), live_provider="fake", planner="fake:fixture", timeout_s=2
            )
        )
    assert (session.get_provider, session.get_decider, bench.cfg.provider) == original
    s.stop.assert_awaited_once_with(False)
    client.terminate.assert_called_once()
    client.wait.assert_awaited_once()
    log.close.assert_called_once()


def test_startup_failure_restores_benchmark_dependencies(bench, monkeypatch):
    from freefall.server import session

    original = session.get_provider, session.get_decider, bench.cfg.provider
    monkeypatch.setattr(bench, "fixture_up", AsyncMock())
    monkeypatch.setattr(bench, "client_up", AsyncMock(side_effect=RuntimeError("not running")))
    with pytest.raises(RuntimeError, match="not running"):
        asyncio.run(
            bench.run_one(
                "planner", 1, bytes(40), 16000, (0, 1), live_provider="fake", planner="fake:fixture", timeout_s=2
            )
        )
    assert (session.get_provider, session.get_decider, bench.cfg.provider) == original
