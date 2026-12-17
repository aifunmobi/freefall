# Source from the two Mac E2E scripts after setting APP, ROOT, LOG and PY.
# Keep the fixture process, brain and control socket local to one test.
CLIENTPID=
BRAINPID=
FIXTUREPID=
TARGET=ai.freefall.fixture
PORT="${E2E_PORT:-$("$PY" -c 'import socket
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    print(s.getsockname()[1])')}"
case "$PORT" in ''|*[!0-9]*) echo "E2E_PORT must be numeric" >&2; exit 1;; esac
TESTHOME="$(mktemp -d /tmp/freefall-e2e.XXXXXXXX)"  # short enough for a Unix socket
fixture_cleanup() {
  for pid in "$CLIENTPID" "$BRAINPID" "$FIXTUREPID"; do
    if [ -n "$pid" ]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -rf "$TESTHOME"
}
trap fixture_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_fixture() {
  if pgrep -x FixtureApp >/dev/null 2>&1; then
    echo "Another FixtureApp is running. No existing app was closed." >&2
    exit 1
  fi
  FIXTURE_ACTIVATE=0 FIXTURE_SCENARIO= "$APP/build/FixtureApp.app/Contents/MacOS/FixtureApp" >"$LOG/fixture.log" 2>&1 &
  FIXTUREPID=$!
  sleep 2
  check_fixture
}
check_fixture() {
  if ! kill -0 "$FIXTUREPID" 2>/dev/null || [ "$(pgrep -x FixtureApp)" != "$FIXTUREPID" ]; then
    echo "The fixture is missing or ambiguous. Stopping the test." >&2
    exit 1
  fi
}
start_fixture_brain() {
  env -i HOME="$TESTHOME" PATH="$PATH" PYTHONPATH="$ROOT/src" FREEFALL_FAKE_SCRIPT_FILE="$LOG/script.txt" "$PY" \
    -c 'import sys; from freefall.cli import main; sys.exit(main())' \
    serve --port "$PORT" --provider fake:scripted --decider local >"$LOG/brain.log" 2>&1 &
  BRAINPID=$!
  tries=0
  while [ "$tries" -lt 100 ] && kill -0 "$BRAINPID" 2>/dev/null; do
    if [ -S "$TESTHOME/.freefall/control-$PORT.sock" ]; then return; fi
    sleep 0.1
    tries=$((tries + 1))
  done
  echo "Test brain did not open its own socket. See $LOG/brain.log." >&2
  exit 1
}
fixture_control() {
  check_fixture
  kill -0 "$BRAINPID" && kill -0 "$CLIENTPID" || return 1
  env -i HOME="$TESTHOME" PATH="$PATH" PYTHONPATH="$ROOT/src" FREEFALL_PORT="$PORT" "$PY" "$@"
}
