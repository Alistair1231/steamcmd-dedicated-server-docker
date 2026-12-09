#!/bin/bash
set -e
set -x

# Default values
USE_WINE=0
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
    --install-dir DIR        Installation directory (default: /data)
    --beta BRANCH            Install and run a specific beta branch
    -h, --help              Show this help message

Server arguments:
    --                      Everything after -- is passed to the server binary

Examples:
    $(basename "$0") --app-id 123456 --binary /data/server.exe
    $(basename "$0") --wine --app-id 123456 --binary /data/server.exe -- -port 27015
    $(basename "$0") --app-id 376030 --binary /data/server.exe --beta experimental -- -port 27015

Note: When using --beta, the branch name is automatically passed to the server as -branchname
EOF
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --wine)
            USE_WINE=1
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

# Update/validate logic
NEEDS_VALIDATE=""
if [ ! -f "${SERVER_BINARY_PATH}" ]; then
    echo "Server binary not found at ${SERVER_BINARY_PATH}. Assuming first run or corrupted install. Validation required."
    NEEDS_VALIDATE="validate"
else
    echo "Server binary found. Skipping validation for faster startup."
fi

# Build steamcmd command with optional beta branch
BETA_FLAG=""
if [[ -n "$BETA_BRANCH" ]]; then
    BETA_FLAG="-beta ${BETA_BRANCH}"
    echo "Using beta branch: ${BETA_BRANCH}"
fi

echo "Updating App ID: ${APP_ID} ${NEEDS_VALIDATE} ${BETA_FLAG}"
sudo steamcmd +force_install_dir "${INSTALL_DIR}" \
    +login anonymous \
    +app_update "${APP_ID}" ${BETA_FLAG} ${NEEDS_VALIDATE} \
    +exit
echo "Update process complete."

ensure_ownership "${INSTALL_DIR}"

# Launch the server - use exec to replace this process with the server
# This ensures proper stdin/stdout/signal handling
export RUN_AS_USER="$USER_NAME"
if [[ "$USE_WINE" == "1" ]]; then
    exec /start-wine.sh "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
else
    echo "Executing as ${USER_NAME}: $SERVER_BINARY_PATH ${SERVER_ARGS[*]}"
    exec gosu "$USER_NAME" "$SERVER_BINARY_PATH" "${SERVER_ARGS[@]}"
fi