#!/usr/bin/env bash
# Purpose:
#   Linux equivalent of start-dev-environment.cmd. Opens the G4 Hub in its own terminal window, then starts VS Code.
#
#   The Windows version also starts the UIA driver server and the UIA recorder. Both are tools of Windows UI
#   Automation and have no Linux equivalent, so only the Hub runs here.
#
# Usage:
#   ./start-dev-environment.sh
#   ./start-dev-environment.sh --help
#
# Output:
#   Messages of the VS Code launcher. Diagnostics go to standard error.
#
# Side effects:
#   Opens a terminal window for the Hub. Without a desktop or a known terminal program the Hub runs in the background.
#
# Exit codes:
#   0  Help was shown, or both programs were started.
#   1  A launcher or VS Code is missing from the sandbox.
#   2  An argument is unknown, or Bash is older than 4.4.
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

# The launchers of the two programs.
readonly HUB_LAUNCHER="$SCRIPT_DIR/start-hub.sh"
readonly VS_CODE_LAUNCHER="$SCRIPT_DIR/start-vscode.sh"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-dev-environment.sh

Opens the G4 Hub in its own terminal window, then starts VS Code from the sandbox.

Options:
  -h, --help  Show this help.
EOF
}

# Opens a program in a new terminal window that stays open after the program ends.
open_terminal() {
    local title=$1
    local program_path=$2

    # Pass the path as data and not as a part of the script, so a folder name with a quote cannot break it. The new
    # shell expands "$1", not this one.
    # shellcheck disable=SC2016
    local terminal_command=(
        bash
        -lc
        '"$1"; exec bash'
        open-terminal
        "$program_path"
    )

    # A terminal window needs a desktop. Without one, or without a known terminal program, the program still runs.
    if [[ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
        printf "No desktop found; running '%s' in background.\n" "$title" >&2
        "$program_path" &
    elif command -v gnome-terminal > /dev/null 2>&1 &&
        gnome-terminal --title="$title" -- "${terminal_command[@]}"; then
        # GNOME Terminal hands the window to its own service and returns, so its result is already known here.
        return 0
    elif command -v konsole > /dev/null 2>&1; then
        konsole -p "tabtitle=$title" -e "${terminal_command[@]}" &
    elif command -v xterm > /dev/null 2>&1; then
        xterm -T "$title" -e "${terminal_command[@]}" &
    elif command -v x-terminal-emulator > /dev/null 2>&1; then
        x-terminal-emulator -e "${terminal_command[@]}" &
    else
        printf "No supported terminal emulator could be used; running '%s' in background.\n" "$title" >&2
        "$program_path" &
    fi
}

main() {
    # Answer a help request, or name a mistake, before anything starts.
    if (($# > 0)); then
        case $1 in
            -h | --help)
                usage
                return 0
                ;;
            *)
                printf '[ERROR] Unknown argument: %s\n' "$1" >&2
                usage >&2
                return 2
                ;;
        esac
    fi

    # Check both first, so a missing one does not leave half of the environment running.
    if [[ ! -x "$HUB_LAUNCHER" || ! -x "$VS_CODE_LAUNCHER" ]]; then
        printf '[ERROR] The launchers of the Hub and VS Code were not found in "%s".\n' "$SCRIPT_DIR" >&2
        return 1
    fi

    # Start the Hub first, because the G4 extension connects to it.
    open_terminal "G4 Hub" "$HUB_LAUNCHER"
    "$VS_CODE_LAUNCHER"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
