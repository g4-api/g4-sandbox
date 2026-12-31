#!/usr/bin/env bash
# Purpose:
#   Linux and macOS equivalent of start-swing-inspector.cmd. Starts the G4 Swing Inspector from the sandbox.
#
# Usage:
#   ./start-swing-inspector.sh
#   ./start-swing-inspector.sh --help
#
# Output:
#   The log of the program. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   None of its own. The program keeps running until its window is closed.
#
# Exit codes:
#   0  Help was shown, or the program ended normally.
#   1  The program is missing from the sandbox or is not executable.
#   2  An argument is unknown.
#   Any other code comes from the program.
#
# Compatibility:
#   Bash 3.2 and later. macOS ships Bash 3.2 as /bin/bash, so this launcher uses only syntax that Bash 3.2 and 4.4
#   share and has no Bash 4.4 runtime guard; Linux and macOS (x64 sandboxes).
set -Eeuo pipefail

# The sandbox root, which holds this launcher; every path below is anchored to it, not to the caller's directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

# The desktop application and its files.
readonly PROGRAM_DIRECTORY="$SCRIPT_DIR/bot-utilities/swing-inspector-x64"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-swing-inspector.sh

Starts the G4 Swing Inspector from the sandbox.

Options:
  -h, --help  Show this help.
EOF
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

    # macOS keeps the program inside an application folder, and Linux beside its files.
    local program_path="./g4-swing-inspector"
    if [[ -d "$PROGRAM_DIRECTORY/G4 Swing Inspector.app" ]]; then
        program_path="./G4 Swing Inspector.app/Contents/MacOS/G4 Swing Inspector"
    fi

    # Name the missing part here, so the message mentions the sandbox.
    if [[ ! -x "$PROGRAM_DIRECTORY/$program_path" ]]; then
        printf '[ERROR] The G4 Swing Inspector was not found or is not executable in "%s".\n' "$PROGRAM_DIRECTORY" >&2
        return 1
    fi

    # Use the sandbox's own runtimes for this process and everything it starts.
    # shellcheck source=add-runtime.sh
    source "$SCRIPT_DIR/add-runtime.sh"

    # Run from the program's folder, and give the program the signals and the exit code.
    cd "$PROGRAM_DIRECTORY"
    exec "$program_path"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
