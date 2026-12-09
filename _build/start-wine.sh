#!/bin/bash
set -e

# Starts a Windows server binary under Wine on a headless X display.
# Usage: start-wine.sh SERVER_BINARY_PATH [SERVER_ARGS...]
#
# RUN_AS_USER is set by entrypoint.sh ("ubuntu" normally, "root" with --root).

if [[ $# -lt 1 ]]; then
    echo "Error: SERVER_BINARY_PATH is required" >&2
    exit 1
fi

SERVER_BINARY_PATH="$1"
shift
SERVER_ARGS=("$@")
RUN_AS_USER="${RUN_AS_USER:-root}"
DISPLAY_NUM="${DISPLAY_NUM:-0}"
WINE_SHUTDOWN_TIMEOUT="${WINE_SHUTDOWN_TIMEOUT:-30}"

run_as() {
    if [[ "$RUN_AS_USER" == "root" ]]; then
        "$@"
    else
        gosu "$RUN_AS_USER" "$@"
    fi
}

# "docker restart" reuses the container filesystem, so a container that was
# killed rather than stopped leaves both of these behind. The lock makes Xvfb
# refuse the display; the leftover socket is worse, because it makes the
# display look ready when nothing is serving it. Clear both.
rm -f "/tmp/.X${DISPLAY_NUM}-lock" "/tmp/.X11-unix/X${DISPLAY_NUM}"

echo "Starting Xvfb on :${DISPLAY_NUM}"
Xvfb ":${DISPLAY_NUM}" -screen 0 1024x768x16 &
XVFB_PID=$!
export DISPLAY=":${DISPLAY_NUM}"

# Probe with a real X connection rather than testing for the socket file. A
# socket can exist without anything accepting on it, and Wine started against
# a dead display exits immediately with no useful error.
XVFB_READY=0
for _ in $(seq 1 50); do
    if xdpyinfo -display ":${DISPLAY_NUM}" >/dev/null 2>&1; then
        XVFB_READY=1
        break
    fi
    if ! kill -0 "$XVFB_PID" 2>/dev/null; then
        echo "Error: Xvfb exited before the display was ready" >&2
        exit 1
    fi
    sleep 0.2
done
if [[ "$XVFB_READY" != "1" ]]; then
    echo "Error: display :${DISPLAY_NUM} did not accept connections within 10s" >&2
    exit 1
fi
echo "Xvfb ready"

# SIGINT goes to the Wine loader, which frequently does not pass it on to the
# game, so the server would be SIGKILLed without ever saving. Tear the prefix
# down explicitly instead. This is why the server is not exec'd here: this
# script has to stay pid 1 to receive the signal and run this trap.
# shellcheck disable=SC2329  # invoked via trap
graceful_shutdown() {
    echo "Shutting down: asking wineserver to terminate the prefix"
    run_as wineserver -k || echo "WARNING: wineserver -k failed" >&2

    local waited=0
    while kill -0 "$WINE_PID" 2>/dev/null && [[ "$waited" -lt "$WINE_SHUTDOWN_TIMEOUT" ]]; do
        sleep 1
        waited=$(( waited + 1 ))
    done

    # Never hang here: a stuck Wine process must not burn the whole compose
    # stop_grace_period and end in a SIGKILL that skips the save.
    if kill -0 "$WINE_PID" 2>/dev/null; then
        echo "Wine still running after ${WINE_SHUTDOWN_TIMEOUT}s; terminating" >&2
        kill -TERM "$WINE_PID" 2>/dev/null || true
        sleep 2
        kill -KILL "$WINE_PID" 2>/dev/null || true
    fi

    kill "$XVFB_PID" 2>/dev/null || true
    echo "Shutdown complete"
    exit 0
}
trap graceful_shutdown INT TERM

echo "Starting server with Wine as ${RUN_AS_USER}: ${SERVER_BINARY_PATH} (${#SERVER_ARGS[@]} server args; DEBUG=1 to print them)"
run_as wine "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}" &
WINE_PID=$!

# "wait" returns as soon as a trap fires, so re-wait until the child is gone.
while kill -0 "$WINE_PID" 2>/dev/null; do
    wait "$WINE_PID" && break
done
EXIT_CODE=$?
kill "$XVFB_PID" 2>/dev/null || true
exit "$EXIT_CODE"
