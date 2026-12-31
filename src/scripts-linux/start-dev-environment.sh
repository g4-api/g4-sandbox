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
#   Opens a terminal window for the Hub. When no window can be opened, the Hub runs in the background.
#   Waits up to 30 seconds for each terminal program, and uses a temporary folder until the Hub has started.
#
# Exit codes:
#   0  Help was shown, or both programs were started.
#   1  A launcher or VS Code is missing from the sandbox, or no temporary folder can be created.
#   2  An argument is unknown, or Bash is older than 4.4.
#   129, 130, 143  The launcher was stopped by closing its terminal, by Ctrl+C, or by a termination request.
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

# The temporary folder that holds the claim on the start of a program; empty when there is none.
CLAIM_PARENT=''

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-dev-environment.sh

Opens the G4 Hub in its own terminal window, then starts VS Code from the sandbox.

Options:
  -h, --help  Show this help.
EOF
}

# Starts a terminal program, and waits until its window has taken the job by creating the claim folder. Fails when the
# program is not installed, ends with an error before that, or needs too long.
start_terminal() {
    local claim_folder=$1
    shift
    local terminal_id
    local is_running=true
    local deadline=$((SECONDS + 30))

    if ! command -v "$1" > /dev/null 2>&1; then
        return 1
    fi

    "$@" &
    terminal_id=$!

    # Trust only the claim. A terminal can fail late, and one that hands its window to a service ends with success
    # before the window is open.
    while ((SECONDS < deadline)); do
        if [[ -d "$claim_folder" ]]; then
            return 0
        fi

        # Give up early on an error, unless the window took the job in the last moment.
        if [[ "$is_running" == true ]] && ! kill -0 "$terminal_id" 2> /dev/null; then
            is_running=false
            if ! wait "$terminal_id"; then
                [[ -d "$claim_folder" ]]
                return
            fi
        fi
        sleep 0.1
    done

    return 1
}

# Removes the temporary folder, so no window that opens later can start the program.
release_claim() {
    local released_folder="$CLAIM_PARENT.released"

    if [[ -z "$CLAIM_PARENT" ]]; then
        return 0
    fi

    # Rename the folder first. That is one step, so there is no moment in which a late window finds the claim free. When
    # something else has already removed the folder, there is nothing to release.
    mv "$CLAIM_PARENT" "$released_folder" 2> /dev/null || true
    CLAIM_PARENT=''
    rm -rf -- "$released_folder"
}

# Opens a program in a new terminal window that stays open after the program ends, or runs it in the background when no
# window can be opened. The program starts exactly once.
open_terminal() {
    local title=$1
    local program_path=$2
    local claim_folder

    # Release the claim also when the user stops the launcher, so a slow window cannot start the program afterwards.
    trap release_claim EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    # Only one process can create this folder, so it decides who runs the program: the first window, or this launcher.
    CLAIM_PARENT="$(mktemp -d)"
    claim_folder="$CLAIM_PARENT/claimed"

    # Pass the paths as data and not as a part of the script, so a folder name with a quote cannot break it. The new
    # shell expands them, not this one. A window that opens too late finds the job taken and closes again.
    # shellcheck disable=SC2016
    local terminal_command=(
        bash
        -lc
        'if mkdir "$2" 2> /dev/null; then "$1"; exec bash; fi'
        open-terminal
        "$program_path"
        "$claim_folder"
    )

    # A terminal window needs a desktop. With one, use the first terminal program that opens its window.
    if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
        start_terminal "$claim_folder" gnome-terminal --title="$title" -- "${terminal_command[@]}" ||
            start_terminal "$claim_folder" konsole -p "tabtitle=$title" -e "${terminal_command[@]}" ||
            start_terminal "$claim_folder" xterm -T "$title" -e "${terminal_command[@]}" ||
            start_terminal "$claim_folder" x-terminal-emulator -e "${terminal_command[@]}" ||
            true
    fi

    # Without a window the program still has to run, because the rest of the environment needs it. A claim that can
    # neither be made nor found belongs to nobody, for example after a cleanup of the temporary folder.
    if mkdir "$claim_folder" 2> /dev/null || [[ ! -d "$claim_folder" ]]; then
        printf "No terminal window could be opened; running '%s' in background.\n" "$title" >&2
        "$program_path" &
    fi

    # The program has started, so nothing is left to clean up when the launcher ends.
    release_claim
    trap - EXIT INT TERM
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
