#!/bin/bash
set -e

# This script handles starting a server binary with Wine and Xvfb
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

# A container that was killed rather than stopped leaves this behind, and Xvfb
# refuses to start on a display it thinks is already in use.
if [ -f /tmp/.X0-lock ]; then
    echo "Removing stale X lock from a previous run"
    rm -f /tmp/.X0-lock
fi

echo "Starting Xvfb"
Xvfb :0 -screen 0 1024x768x16 &
XVFB_PID=$!
export DISPLAY=:0

echo "Starting server with Wine as ${RUN_AS_USER}: ${SERVER_BINARY_PATH} (${#SERVER_ARGS[@]} server args; DEBUG=1 to print them)"
if [[ "$RUN_AS_USER" == "root" ]]; then
    exec wine "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
else
    exec gosu "$RUN_AS_USER" wine "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
fi
