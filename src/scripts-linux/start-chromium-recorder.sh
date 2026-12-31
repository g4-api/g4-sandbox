#!/usr/bin/env bash
# Purpose:
#   Linux and macOS equivalent of start-chromium-recorder.cmd.
#   Starts the G4 Chromium recorder with the sandbox's .NET runtime.
#
# Usage:
#   ./start-chromium-recorder.sh
#   ./start-chromium-recorder.sh --help
#
# Output:
#   The log of the G4 Chromium recorder. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   None of its own. The process runs in this terminal until it is stopped with Ctrl+C.
#
# Exit codes:
#   0  Help was shown, or the program ended normally.
#   1  The G4 Chromium recorder is missing from the sandbox, or its .NET runtime is missing or not executable.
#   2  An argument is unknown.
#   Any other code comes from the G4 Chromium recorder.
#
# Compatibility:
#   Bash 3.2 and later. macOS ships Bash 3.2 as /bin/bash, so this launcher uses only syntax that Bash 3.2 and 4.4
#   share and has no Bash 4.4 runtime guard; Linux and macOS (x64 sandboxes).
set -Eeuo pipefail

# The sandbox root, which holds this launcher; every path below is anchored to it, not to the caller's directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

# The program and the bundled runtime that hosts it.
readonly DOTNET_EXECUTABLE="$SCRIPT_DIR/runtime/dotnet/dotnet"
readonly PROGRAM_DIRECTORY="$SCRIPT_DIR/bot-utilities/chromium-recorder-x64"
readonly PROGRAM_FILE="G4.Recorders.Chromium.dll"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-chromium-recorder.sh

Starts the G4 Chromium recorder with the sandbox's .NET runtime. Stop it with Ctrl+C.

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

    # Name the missing part here, because the runtime's own message would not mention the sandbox.
    if [[ ! -x "$DOTNET_EXECUTABLE" || ! -f "$PROGRAM_DIRECTORY/$PROGRAM_FILE" ]]; then
        printf '[ERROR] The G4 Chromium recorder or its .NET runtime is missing or not executable in "%s".\n' \
            "$SCRIPT_DIR" >&2
        return 1
    fi

    # Use the sandbox's own runtimes for this process and everything it starts.
    # shellcheck source=add-runtime.sh
    source "$SCRIPT_DIR/add-runtime.sh"

    # Run from the program's folder, where it finds its settings, and give it the signals and the exit code.
    cd "$PROGRAM_DIRECTORY"
    exec "$DOTNET_EXECUTABLE" "$PROGRAM_FILE"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
