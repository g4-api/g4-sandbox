#!/usr/bin/env bash
# Purpose:
#   Deletes Microsoft's vsdbg debugger from this sandbox, so the sandbox can be passed on. Linux equivalent of
#   remove-debugger.cmd.
#
# Usage:
#   ./remove-debugger.sh
#   ./remove-debugger.sh --help
#
# Why:
#   The builder downloads vsdbg from Microsoft for use on the machine that builds the sandbox. Microsoft's license for
#   it allows use with VS Code but does not allow sharing it or offering it to others, so remove it before a sandbox
#   leaves your machines.
#
# Inputs:
#   None. The sandbox is the folder that holds this script; every path is anchored to it, never to the caller's
#   current directory.
#
# Output:
#   Standard output states what was removed. Errors go to standard error.
#
# Side effects:
#   Deletes <sandbox>/bot-utilities/vs-code/data/home/.vscode-csharp-dev-tools/debuggers and nothing else. The folder
#   above it also holds your own C# Dev Tools diagrams, which stay. The next time VS Code starts with internet access
#   the extension downloads the debugger again into the same folder; without internet access C# debugging is
#   unavailable and everything else works.
#
# Exit codes:
#   0  The debugger is gone, or was not there.
#   1  The folder could not be deleted (close VS Code and run again).
#   2  Bad usage, or an unsupported Bash version.
#
# Compatibility:
#   Bash 4.4 and later; Linux. The macOS sandbox has no VS Code portable and does not ship this script.

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
    printf 'This script requires Bash 4.4 or newer.\n' >&2
    exit 2
fi

set -Eeuo pipefail

# The sandbox root, which holds this script.
SCRIPT_DIRECTORY=$(
    cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1
    pwd
)
readonly SCRIPT_DIRECTORY

readonly DATA_DIRECTORY="$SCRIPT_DIRECTORY/bot-utilities/vs-code/data"
readonly DEBUGGER_DIRECTORY="$DATA_DIRECTORY/home/.vscode-csharp-dev-tools/debuggers"

# Prints the script usage.
usage() {
    cat <<'USAGE'
Usage: ./remove-debugger.sh

Deletes the Microsoft vsdbg debugger from this sandbox (bot-utilities/vs-code/data/home/.vscode-csharp-dev-tools/debuggers),
so the sandbox can be passed on. Your own diagrams in the folder above it stay.
VS Code downloads the debugger again on its next start when it has internet access.
USAGE
}

# Fails unless the target is a real folder inside the sandbox's VS Code data folder.
assert_path_within_data_directory() {
    local target_path=$1
    local resolved_path

    # Resolve links first, so a symbolic link cannot point the deletion outside the sandbox.
    if ! resolved_path=$(cd -P -- "$target_path" >/dev/null 2>&1 && pwd); then
        printf 'Cannot resolve "%s".\n' "$target_path" >&2
        return 1
    fi

    local resolved_data
    resolved_data=$(cd -P -- "$DATA_DIRECTORY" >/dev/null 2>&1 && pwd)

    case "$resolved_path/" in
        "$resolved_data/"?*) return 0 ;;
    esac

    printf 'Refusing to delete "%s": it is outside "%s".\n' "$resolved_path" "$resolved_data" >&2
    return 1
}

main() {
    local argument

    # Stage: validate the command line; the script takes no arguments except help.
    for argument in "$@"; do
        case $argument in
            -h | --help)
                usage
                return 0
                ;;
            *)
                printf 'Unknown argument: %s\n' "$argument" >&2
                usage >&2
                return 2
                ;;
        esac
    done

    # Stage: nothing to do when the sandbox holds no debugger.
    if [[ ! -d $DEBUGGER_DIRECTORY ]]; then
        printf 'This sandbox holds no debugger; nothing to remove.\n'
        return 0
    fi

    # Stage: containment guard, so a replaced folder or link can never redirect the recursive removal.
    if ! assert_path_within_data_directory "$DEBUGGER_DIRECTORY"; then
        return 1
    fi

    # Stage: delete only the debugger folder, then confirm it is gone.
    printf 'Removing "%s"\n' "$DEBUGGER_DIRECTORY"
    rm -rf -- "$DEBUGGER_DIRECTORY"

    if [[ -e $DEBUGGER_DIRECTORY ]]; then
        printf 'Could not delete "%s". Close VS Code and run this script again.\n' "$DEBUGGER_DIRECTORY" >&2
        return 1
    fi

    printf 'The debugger was removed. VS Code downloads it again on its next start when it has internet access.\n'
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
