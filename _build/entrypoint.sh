#!/bin/bash
set -e
set -o pipefail

# Tracing is opt-in because it echoes every command, and the server argument
# list routinely carries admin passwords and RCON secrets straight into
# "docker logs". Set DEBUG=1 to turn it back on.
if [[ -n "${DEBUG:-}" ]]; then
    set -x
fi

# Default values
USE_WINE=0
WINE_EXPLICIT=""
APP_ID=""
SERVER_BINARY_PATH=""
SERVER_ARGS=()
INSTALL_DIR="/data"
BETA_BRANCH=""
USER_NAME="ubuntu"

# Help function
show_help() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS] --app-id APP_ID --binary PATH [-- SERVER_ARGS...]

Required arguments:
    --app-id APP_ID          Steam application ID to install/update
    --binary PATH            Path to the server binary executable

Optional arguments:
    --root                   Run as root
    --wine                   Run the server using Wine
    --no-wine                Run the server natively (default on the base
                              image; only needed to override the wine image's
                              default)
    --install-dir DIR        Installation directory (default: /data)
    --beta BRANCH            Install and run a specific beta branch
    -h, --help              Show this help message

Server arguments:
    --                      Everything after -- is passed to the server binary

Examples:
    $(basename "$0") --app-id 123456 --binary /data/server.exe
    $(basename "$0") --wine --app-id 123456 --binary /data/server.exe -- -port 27015
    $(basename "$0") --app-id 376030 --binary /data/server.exe --beta experimental -- -port 27015

Environment variables:
    PUID, PGID               Run the server as this uid/gid (default: 1000)
    VALIDATE=1               Force SteamCMD to validate, even if installed
    SKIP_UPDATE=1            Skip SteamCMD entirely and start the server
    DEBUG=1                  Enable shell tracing (prints secrets; off by default)
    STEAMCMD_TIMEOUT=SECS    Abort a wedged SteamCMD run (default: no limit)
    WINE_SHUTDOWN_TIMEOUT    Seconds to wait for Wine to exit (default: 30)

Hooks:
    /custom-init.d/*.sh      Run after the update, before the server starts

Note: --beta only selects the SteamCMD branch. If your server also needs a
      branch name on its own command line, pass it yourself after --.

Note: on the wine image, --wine is the default -- you only need to pass it
      explicitly for clarity, or pass --no-wine to run a native binary on
      that image instead. On the base image, wine is not installed and
      --wine always fails.
EOF
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --wine)
            USE_WINE=1
            WINE_EXPLICIT=1
            shift
            ;;
        --no-wine)
            USE_WINE=0
            WINE_EXPLICIT=1
            shift
            ;;
        --app-id)
            if [[ -z "$2" ]] || [[ "$2" == -* ]]; then
                echo "Error: --app-id requires a value" >&2
                exit 1
            fi
            APP_ID="$2"
            shift 2
            ;;
        --binary)
            if [[ -z "$2" ]] || [[ "$2" == -* ]]; then
                echo "Error: --binary requires a value" >&2
                exit 1
            fi
            SERVER_BINARY_PATH="$2"
            shift 2
            ;;
        --root)
            USER_NAME="root"
            shift 1
            ;;
        --install-dir)
            if [[ -z "$2" ]] || [[ "$2" == -* ]]; then
                echo "Error: --install-dir requires a value" >&2
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        --beta)
            if [[ -z "$2" ]] || [[ "$2" == -* ]]; then
                echo "Error: --beta requires a branch name" >&2
                exit 1
            fi
            BETA_BRANCH="$2"
            shift 2
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        --)
            shift
            SERVER_ARGS=("$@")
            break
            ;;
        -*)
            echo "Error: Unknown option: $1" >&2
            echo "Use --help for usage information" >&2
            exit 1
            ;;
        *)
            echo "Error: Unexpected argument: $1" >&2
            echo "Use --help for usage information" >&2
            exit 1
            ;;
    esac
done

# Validate required arguments
if [[ -z "$APP_ID" ]]; then
    echo "Error: --app-id is required" >&2
    echo "Use --help for usage information" >&2
    exit 1
fi

if [[ -z "$SERVER_BINARY_PATH" ]]; then
    echo "Error: --binary is required" >&2
    echo "Use --help for usage information" >&2
    exit 1
fi

# Validate APP_ID is numeric
if ! [[ "$APP_ID" =~ ^[0-9]+$ ]]; then
    echo "Error: APP_ID must be numeric" >&2
    exit 1
fi

# If the user didn't say --wine or --no-wine, default to whichever mode this
# image actually supports. Wine is only ever installed on the wine-stage
# image, so this makes --wine implicit there and leaves the base image
# untouched (the branch below never fires, since wine is never on PATH).
if [[ -z "$WINE_EXPLICIT" ]] && command -v wine >/dev/null 2>&1; then
    USE_WINE=1
fi

# --wine on an image with no Wine installed used to fail deep inside exec
# (/start-wine.sh doesn't exist on the base image) with a confusing raw
# error. Catch it here with a clear one instead.
if [[ "$USE_WINE" == "1" ]] && ! command -v wine >/dev/null 2>&1; then
    echo "Error: --wine requires the :wine image; this is the base image." >&2
    exit 1
fi

# Resolve the account the server will run as.
#
# The image deliberately starts as root: SteamCMD's cache is bind-mounted at
# /root/.local/share/Steam, and ownership of the install dir has to be fixable.
# Only the server process itself drops privileges, via gosu at exec time.
if [[ "$USER_NAME" == "root" ]]; then
    TARGET_UID=0
    TARGET_GID=0
else
    TARGET_UID="${PUID:-1000}"
    TARGET_GID="${PGID:-1000}"

    if ! [[ "$TARGET_UID" =~ ^[0-9]+$ ]] || ! [[ "$TARGET_GID" =~ ^[0-9]+$ ]]; then
        echo "Error: PUID and PGID must be numeric" >&2
        exit 1
    fi

    # -o allows reusing an id that already exists in the image.
    if [[ "$TARGET_GID" != "$(id -g "$USER_NAME")" ]]; then
        echo "Remapping ${USER_NAME} gid -> ${TARGET_GID}"
        groupmod -o -g "$TARGET_GID" "$USER_NAME"
    fi
    if [[ "$TARGET_UID" != "$(id -u "$USER_NAME")" ]]; then
        echo "Remapping ${USER_NAME} uid -> ${TARGET_UID}"
        usermod -o -u "$TARGET_UID" "$USER_NAME"
    fi
fi

# Fix ownership of anything SteamCMD left owned by root, without rewriting
# every inode in the tree the way "chown -R" does.
ensure_ownership() {
    local dir="$1"
    [[ "$TARGET_UID" == "0" ]] && return 0
    [[ -d "$dir" ]] || return 0

    echo "Checking ownership of ${dir} (want ${TARGET_UID}:${TARGET_GID})"
    find "$dir" \( ! -uid "$TARGET_UID" -o ! -gid "$TARGET_GID" \) \
        -exec chown -h "${TARGET_UID}:${TARGET_GID}" {} + 2>/dev/null || true
}

HAVE_BINARY=0
[[ -f "${SERVER_BINARY_PATH}" ]] && HAVE_BINARY=1

if [[ -n "${SKIP_UPDATE:-}" ]]; then
    if [[ "$HAVE_BINARY" == "0" ]]; then
        echo "Error: SKIP_UPDATE is set but no server binary exists at ${SERVER_BINARY_PATH}" >&2
        exit 1
    fi
    echo "SKIP_UPDATE set; not contacting Steam."
else
    # Validation is slow, so only do it when there is reason to: a missing
    # binary means a first run or a broken install.
    APP_UPDATE_ARGS=("${APP_ID}")
    if [[ -n "$BETA_BRANCH" ]]; then
        echo "Using beta branch: ${BETA_BRANCH}"
        APP_UPDATE_ARGS+=(-beta "${BETA_BRANCH}")
    fi
    if [[ "$HAVE_BINARY" == "0" ]]; then
        echo "Server binary not found at ${SERVER_BINARY_PATH}. Assuming first run or corrupted install. Validation required."
        APP_UPDATE_ARGS+=(validate)
    elif [[ -n "${VALIDATE:-}" ]]; then
        echo "VALIDATE set; validating an existing install."
        APP_UPDATE_ARGS+=(validate)
    else
        echo "Server binary found. Skipping validation for faster startup."
    fi

    # SteamCMD does not fail when Steam is unreachable, it loops on
    # "Retrying..." forever, which hangs the container silently. Check first so
    # a genuinely offline host is detected in seconds instead of never.
    steam_reachable() {
        curl -sS --max-time 8 -o /dev/null https://api.steampowered.com/ 2>/dev/null
    }

    # Belt and braces for the case where SteamCMD wedges mid-transfer. Unset by
    # default, because a first-time install of a large game is legitimately slow
    # and a fixed limit would break it.
    steamcmd_run() {
        if [[ -n "${STEAMCMD_TIMEOUT:-}" ]]; then
            timeout "${STEAMCMD_TIMEOUT}" steamcmd "$@"
        else
            steamcmd "$@"
        fi
    }

    UPDATE_OK=0
    for attempt in 1 2 3; do
        if ! steam_reachable; then
            echo "Steam is not reachable (attempt ${attempt}/3)." >&2
        else
            echo "Updating App ID ${APP_ID} (attempt ${attempt}/3)"
            if steamcmd_run +force_install_dir "${INSTALL_DIR}" \
                +login anonymous \
                +app_update "${APP_UPDATE_ARGS[@]}" \
                +exit; then
                UPDATE_OK=1
                break
            fi
            echo "SteamCMD attempt ${attempt} failed." >&2
        fi
        [[ "$attempt" -lt 3 ]] && sleep 15
    done

    if [[ "$UPDATE_OK" == "1" ]]; then
        echo "Update process complete."
    elif [[ "$HAVE_BINARY" == "1" ]]; then
        # Starting a slightly stale server beats a restart loop that takes the
        # server offline because Steam happened to be unreachable.
        echo "WARNING: SteamCMD failed after 3 attempts. Starting the existing install anyway." >&2
    else
        echo "Error: SteamCMD failed and there is no existing install to fall back on." >&2
        exit 1
    fi
fi

# Fail with a clear message rather than letting exec fail. Without this the
# container restart-loops with no explanation, which is what a wrong --binary
# path or a beta branch that does not exist actually looks like.
if [[ ! -f "${SERVER_BINARY_PATH}" ]]; then
    echo "Error: no server binary at ${SERVER_BINARY_PATH} after the update." >&2
    echo "       Check --binary, and that --app-id and --beta are correct." >&2
    exit 1
fi

if [[ ! -x "${SERVER_BINARY_PATH}" ]]; then
    echo "Making ${SERVER_BINARY_PATH} executable"
    chmod +x "${SERVER_BINARY_PATH}"
fi

# Hooks run after the install is in place but before the server starts, which
# is where mod installs and config rewrites belong. Run as root, so a hook can
# fix up anything; ownership is normalised afterwards.
if compgen -G "/custom-init.d/*.sh" > /dev/null; then
    for hook in /custom-init.d/*.sh; do
        echo "Running hook: ${hook}"
        # A broken mod script should not take the server offline.
        if ! bash "$hook"; then
            echo "WARNING: hook ${hook} exited non-zero; continuing." >&2
        fi
    done
else
    echo "No hooks in /custom-init.d"
fi

ensure_ownership "${INSTALL_DIR}"

# Launch the server - use exec to replace this process with the server
# This ensures proper stdin/stdout/signal handling
export RUN_AS_USER="$USER_NAME"
if [[ "$USE_WINE" == "1" ]]; then
    exec /start-wine.sh "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
else
    echo "Executing as ${USER_NAME}: ${SERVER_BINARY_PATH} (${#SERVER_ARGS[@]} server args; DEBUG=1 to print them)"
    exec gosu "$USER_NAME" "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
fi