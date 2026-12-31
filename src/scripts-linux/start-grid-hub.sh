#!/usr/bin/env bash
# Purpose:
#   Linux equivalent of start-grid-hub.cmd. Starts a Selenium Grid hub with the sandbox's Java runtime.
#
# Usage:
#   ./start-grid-hub.sh [host] [port]
#   ./start-grid-hub.sh --help
#
#   host  Address the hub listens on. Default: the address of this machine in its network, or localhost.
#   port  Port the hub listens on. Default: 4444.
#
# Output:
#   The log of the Selenium hub. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   None of its own. The hub runs in this terminal until it is stopped with Ctrl+C.
#
# Exit codes:
#   0  Help was shown.
#   1  Selenium or the Java runtime is missing from the sandbox.
#   2  An option is unknown, an argument is not valid, or Bash is older than 4.4.
#   Every code of the hub, including 1, is passed on.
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

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-grid-hub.sh [host] [port]

Starts a Selenium Grid hub. Stop it with Ctrl+C.

Arguments:
  host        Address to listen on. Default: this machine's network address, or localhost.
  port        Port to listen on. Default: 4444.

Options:
  -h, --help  Show this help.
EOF
}

# Prints the address this machine uses in its network, or nothing when it has none.
resolve_network_address() {
    # Asking for the route sends no traffic. A machine without a network, or without "ip", is no error here.
    ip -4 route get 1.1.1.1 2> /dev/null |
        awk '{ for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }' ||
        true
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
    if (($# > 2)) || [[ ! "${2:-4444}" =~ ^[0-9]+$ ]]; then
        printf '[ERROR] Expected at most a host and a port number.\n' >&2
        usage >&2
        return 2
    fi

    # Name the missing part here, so the message mentions the sandbox.
    if [[ ! -x "$JAVA_EXECUTABLE" || ! -f "$SELENIUM_SERVER" ]]; then
        printf '[ERROR] Selenium or its Java runtime is missing or not executable in "%s".\n' "$SCRIPT_DIR" >&2
        return 1
    fi

    # Prefer the caller's address, then the one other machines can reach, then this machine only.
    local hub_host="${1:-}"
    local hub_port="${2:-4444}"
    if [[ -z "$hub_host" ]]; then
        hub_host="$(resolve_network_address)"
    fi
    if [[ -z "$hub_host" ]]; then
        hub_host="localhost"
    fi

    # Use the sandbox's own runtimes for this process and everything it starts.
    # shellcheck source=add-runtime.sh
    source "$SCRIPT_DIR/add-runtime.sh"

    # Replace this shell with the hub, so signals and the exit code belong to it.
    cd "$SELENIUM_DIRECTORY"
    exec "$JAVA_EXECUTABLE" -jar "$SELENIUM_SERVER" hub --host "$hub_host" --port "$hub_port"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
