#!/bin/bash
set -e

chown root:root /data

# This script handles starting a server binary with Wine and Xvfb
# Usage: start-wine.sh SERVER_BINARY_PATH [SERVER_ARGS...]

if [[ $# -lt 1 ]]; then
    echo "Error: SERVER_BINARY_PATH is required" >&2
    exit 1
fi

SERVER_BINARY_PATH="$1"
shift
SERVER_ARGS=("$@")

echo "Starting Xvfb"

if [ -f /tmp/.X0-lock ]; then
    rm -f /tmp/.X0-lock
fi

Xvfb :0 -screen 0 1024x768x16 &
export DISPLAY=:0

echo "Starting server with Wine: $SERVER_BINARY_PATH ${SERVER_ARGS[*]}"
exec wine "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
