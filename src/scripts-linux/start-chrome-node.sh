#!/usr/bin/env bash
# Purpose:
#   Linux equivalent of start-chrome-node.cmd. Starts a Selenium hub, ChromeDriver and a Chrome node together.
#
# Usage:
#   ./start-chrome-node.sh [hub-uri] [port]
#   ./start-chrome-node.sh --help
#
#   hub-uri  Hub the node registers with. Default: http://localhost:4444/wd/hub.
#   port     Port of the node. Default: 5552.
#
# Output:
#   The logs of all three programs. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   Starts three programs; ChromeDriver uses port 9513. All three stop together: on Ctrl+C, when this launcher is
#   terminated, and when the node ends by itself.
#
# Exit codes:
#   0  Help was shown.
#   1  Selenium, ChromeDriver, the Java runtime or the node settings are missing from the sandbox.
#   2  An option is unknown, an argument is not valid, or Bash is older than 4.4.
#   130 or 143  The launcher was stopped with Ctrl+C or terminated.
#   Every code of the node, including 1, is passed on.
#
# Compatibility:
#   Bash 4.4 and later; Linux (x64 sandboxes). The macOS sandbox does not ship this launcher.

# Stop before any syntax that an older Bash would misread.
if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
    printf 'This script requires Bash 4.4 or newer.\n' >&2
    exit 2
fi
set -Eeuo pipefail

# The sandbox root, which holds this launcher; every path below is anchored to it, not to the caller's directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

# The bundled Java runtime and the Selenium server.
readonly JAVA_EXECUTABLE="$SCRIPT_DIR/runtime/jdk/bin/java"
readonly SELENIUM_DIRECTORY="$SCRIPT_DIR/selenium-grid"
readonly SELENIUM_SERVER="$SELENIUM_DIRECTORY/selenium-server.jar"

# The bundled ChromeDriver and the settings of the node that uses it.
readonly CHROME_DIRECTORY="$SCRIPT_DIR/drivers/chrome"
readonly CHROME_DRIVER="$CHROME_DIRECTORY/chromedriver"
readonly NODE_CONFIGURATION="$SELENIUM_DIRECTORY/configurations/chrome-node.toml"

# The processes of the started programs, filled by main and read when the launcher ends.
PROGRAM_IDS=()

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-chrome-node.sh [hub-uri] [port]

Starts a Selenium hub, ChromeDriver and a Chrome node together. Stop them with Ctrl+C.

Arguments:
  hub-uri     Hub the node registers with. Default: http://localhost:4444/wd/hub.
  port        Port of the node. Default: 5552.

Options:
  -h, --help  Show this help.
EOF
}

# Stops every program this launcher started, and waits until their ports are free.
stop_programs() {
    local program_id

    # A program that has already ended is no error here.
    for program_id in ${PROGRAM_IDS[@]+"${PROGRAM_IDS[@]}"}; do
        kill "$program_id" 2> /dev/null || true
    done
    wait || true
}

main() {
    # Answer a help request, or name a mistake, before anything starts.
    case ${1:-} in
        -h | --help)
            usage
            return 0
            ;;
        -*)
            printf '[ERROR] Unknown option: %s\n' "$1" >&2
            usage >&2
            return 2
            ;;
        *)
            # An address or nothing: both are handled below.
            ;;
    esac

    # Refuse a mistyped port or a surplus argument here, before any program has started.
    if (($# > 2)) || [[ ! "${2:-5552}" =~ ^[0-9]+$ ]]; then
        printf '[ERROR] Expected at most a hub address and a port number.\n' >&2
        usage >&2
        return 2
    fi

    # Check all parts first, so a missing one does not leave the others running.
    if [[ ! -x "$JAVA_EXECUTABLE" || ! -f "$SELENIUM_SERVER" ||
        ! -x "$CHROME_DRIVER" || ! -f "$NODE_CONFIGURATION" ]]; then
        printf '[ERROR] Selenium, ChromeDriver, Java or the node settings are missing or not executable in "%s".\n' \
            "$SCRIPT_DIR" >&2
        return 1
    fi

    local hub_uri="${1:-http://localhost:4444/wd/hub}"
    local node_port="${2:-5552}"

    # Use the sandbox's own runtimes for this process and everything it starts.
    # shellcheck source=add-runtime.sh
    source "$SCRIPT_DIR/add-runtime.sh"

    # Stop all programs however this launcher ends, because a hub that stays on blocks the port of the next start.
    trap stop_programs EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    # Run each program in a shell of its own, so its folder does not change this one, and remember its process.
    (
        cd "$SELENIUM_DIRECTORY"
        exec "$JAVA_EXECUTABLE" -jar "$SELENIUM_SERVER" hub --session-request-timeout 42300
    ) &
    PROGRAM_IDS+=("$!")

    # ChromeDriver listens on the port that the settings of the node name.
    (
        cd "$CHROME_DIRECTORY"
        exec "$CHROME_DRIVER" --port=9513
    ) &
    PROGRAM_IDS+=("$!")

    # The node also runs in the background, because Bash answers a signal only while it waits.
    local node_arguments=(
        --hub
        "$hub_uri"
        --config
        "$NODE_CONFIGURATION"
        --port
        "$node_port"
    )
    (
        cd "$SELENIUM_DIRECTORY"
        exec "$JAVA_EXECUTABLE" -jar "$SELENIUM_SERVER" node "${node_arguments[@]}"
    ) &
    local node_id=$!
    PROGRAM_IDS+=("$node_id")

    # The node decides the result: when it ends, its exit code is the one of this launcher.
    local node_status=0
    wait "$node_id" || node_status=$?
    return "$node_status"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
