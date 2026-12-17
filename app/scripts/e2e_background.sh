#!/bin/sh
# End-to-end: real brain (fake provider) + freefall-client in background mode + FixtureApp.
# Types "Jev" into FixtureApp's search field and presses Search through the
# brain's command path, then reads the result back over AX. Injects input
# only into FixtureApp; never moves the real pointer.
#
#   PYTHON=/path/to/venv/python app/scripts/e2e_background.sh
#
# Needs: Python with the brain's deps (websockets, pillow), a debug build
# (swift build --product freefall-client) and build/FixtureApp.app (scripts/bundle.sh).
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/app"
PY="${PYTHON:-python3}"
FREEFALL_CLIENT="$APP/.build/debug/freefall-client"
LOG="${E2E_LOG:-$ROOT/.scratch/e2e}"
mkdir -p "$LOG"
. "$APP/scripts/e2e_fixture.sh"

echo "== FixtureApp (opened in the background, never activated)"
start_fixture
FIELD="$("$FREEFALL_CLIENT" locate --app "$TARGET" --id search-field --in-app-frame)"
BUTTON="$("$FREEFALL_CLIENT" locate --app "$TARGET" --id search-button --in-app-frame)"
echo "   search-field at frame px $FIELD, search-button at $BUTTON"
FRONT_BEFORE="$(osascript -e 'tell application "System Events" to get name of first process whose frontmost is true')"

echo "== Starting private test brain on port $PORT"
: >"$LOG/script.txt"
start_fixture_brain

echo "== freefall-client connect --mode background --target-app FixtureApp --capture app (Private mode)"
check_fixture
"$FREEFALL_CLIENT" connect --brain "ws://127.0.0.1:$PORT" --mode background --target-app "$TARGET" --capture app --confirm yes --once 40 \
  >"$LOG/freefall-client.log" 2>&1 &
CLIENTPID=$!
sleep 4

echo "== frame guard: frames must show only FixtureApp"
SEND="$("$FREEFALL_CLIENT" locate --app "$TARGET" --id send-button --in-app-frame)"
fixture_control "$APP/scripts/frame_guard.py" "$FIELD" "$BUTTON" "$SEND"

echo "== brain act (through the safety gate and computer.commands)"
fixture_control "$APP/scripts/brain_ctl.py" act "click $FIELD" 'type "Jev"' "click $BUTTON" >"$LOG/act.json"
cat "$LOG/act.json"
sleep 1

FRONT_AFTER="$(osascript -e 'tell application "System Events" to get name of first process whose frontmost is true')"
VALUE="$("$FREEFALL_CLIENT" read --app "$TARGET" --id search-field)"
RESULT="$("$FREEFALL_CLIENT" read --app "$TARGET" --id result-label)"
echo "== client log"
grep -E "session.created|cmd |nack|error|safety" "$LOG/freefall-client.log" || true
echo "== AX read-back: field=[$VALUE] result=[$RESULT]"
echo "== frontmost before=[$FRONT_BEFORE] after=[$FRONT_AFTER]"
if [ "$RESULT" = "Results for Jev" ] && [ "$FRONT_AFTER" = "$FRONT_BEFORE" ] && [ "$FRONT_AFTER" != "FixtureApp" ]; then
  echo "PASS"
else
  echo "FAIL"
  exit 1
fi
