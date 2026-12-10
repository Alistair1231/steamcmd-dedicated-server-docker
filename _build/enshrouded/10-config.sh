#!/bin/bash
# Writes CFG_* env vars into the server's JSON config. The var name is the
# JSON path: __ separates segments, numbers index arrays.
#   CFG_slotCount=16                 -> .slotCount = 16
#   CFG_userGroups__0__password=x    -> .userGroups[0].password = "x"
# Only existing keys are set, each keeps its current type, and empty values
# are skipped (so a missing .env cannot blank a password).
set -euo pipefail
cfg=/data/enshrouded_server.json

# The server writes its config on first start, so run it briefly to get one.
# Wine refuses a prefix dir it does not own, and hooks run before the
# entrypoint fixes ownership, so run as whoever owns /data right now.
if [[ ! -f $cfg ]]; then
    echo "Generating $cfg"
    cd /data
    owner=$(stat -c %u:%g /data)
    log=$(mktemp)
    timeout -k 10 "${GENERATE_TIMEOUT:-180}" \
        gosu "$owner" xvfb-run -a wine ./enshrouded_server.exe >"$log" 2>&1 &
    until jq -e . "$cfg" >/dev/null 2>&1 || ! kill -0 $! 2>/dev/null; do sleep 1; done
    gosu "$owner" wineserver -k || true
    wait || true
    if [[ ! -f $cfg ]]; then
        tail -n 5 "$log" >&2
        echo "WARNING: $cfg not generated; CFG_* applies next start" >&2
        exit 0
    fi
fi

for var in $(compgen -e | grep '^CFG_' || true); do
    [[ -n ${!var} ]] || continue
    path=${var#CFG_}
    if tmp=$(jq --arg p "$path" --arg v "${!var}" '
        ($p | split("__") | map(tonumber? // .)) as $path
        | getpath($path) as $old
        | if $old == null then error("no such key")
          else setpath($path; if ($old | type) == "string" then $v else ($v | fromjson) end) end
        ' "$cfg" 2>/dev/null); then
        printf '%s\n' "$tmp" > "$cfg"
        echo "Set $path"
    else
        echo "WARNING: skipped $path (no such key in $cfg, or wrong type)" >&2
    fi
done
