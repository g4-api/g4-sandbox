#!/usr/bin/env bash
# Purpose:
#   Linux equivalent of start-test-wright.cmd. Starts G4 Test Wright from the sandbox.
#
# Usage:
#   ./start-test-wright.sh
#   ./start-test-wright.sh --help
#
# Output:
#   The log of the program. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   None of its own. The program keeps running until its window is closed.
#
# Exit codes:
#   0  Help was shown, or the program ended normally.
#   1  The program is missing from the sandbox.
#   2  An argument is unknown, or Bash is older than 4.4.
#   Every code of the program, including 1, is passed on.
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

# The desktop application and its files.
readonly PROGRAM_DIRECTORY="$SCRIPT_DIR/bot-utilities/g4-test-wright"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-test-wright.sh

Starts G4 Test Wright from the sandbox.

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

    # Name the missing part here, so the message mentions the sandbox.
    local program_path="./g4-test-wright"
    if [[ ! -x "$PROGRAM_DIRECTORY/$program_path" ]]; then
        printf '[ERROR] G4 Test Wright was not found or is not executable in "%s".\n' "$PROGRAM_DIRECTORY" >&2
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
