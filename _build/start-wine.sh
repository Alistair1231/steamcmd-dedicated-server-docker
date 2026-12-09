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

# A container that was killed rather than stopped leaves this behind, and Xvfb
# refuses to start on a display it believes is already in use.
if [[ -f "/tmp/.X${DISPLAY_NUM}-lock" ]]; then
    echo "Removing stale X lock from a previous run"
    rm -f "/tmp/.X${DISPLAY_NUM}-lock"
fi

echo "Starting Xvfb on :${DISPLAY_NUM}"
Xvfb ":${DISPLAY_NUM}" -screen 0 1024x768x16 &
XVFB_PID=$!
export DISPLAY=":${DISPLAY_NUM}"

# Wait for the display to accept connections rather than racing it. Wine fails
# in confusing ways if it starts before X is listening.
for _ in $(seq 1 50); do
    [[ -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ]] && break
    if ! kill -0 "$XVFB_PID" 2>/dev/null; then
        echo "Error: Xvfb exited before the display was ready" >&2
        exit 1
    fi
    sleep 0.2
done
if [[ ! -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ]]; then
    echo "Error: Xvfb did not come up within 10s" >&2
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
