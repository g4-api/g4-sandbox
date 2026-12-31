#!/usr/bin/env bash
# Purpose:
#   Linux equivalent of start-litellm.cmd. Starts the portable LiteLLM box: PostgreSQL and the LiteLLM proxy.
#
# Usage:
#   ./start-litellm.sh [box arguments...]
#   ./start-litellm.sh --help
#
#   Every argument except -h/--help goes to the launcher of the box unchanged.
#
# Output:
#   The output of the box. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   Makes the launcher of the box executable when a copy lost that permission. Run as root, it starts the box again
#   as the user of sudo or as the owner of the box, because PostgreSQL refuses root.
#
# Exit codes:
#   0  Help was shown, or the box was started.
#   1  The box is missing, or no user other than root was found.
#   2  Bash is older than 4.4.
#   Every code of the box, including 1, is passed on.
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

# The box and the launcher that its deployment generated.
readonly LITELLM_BOX_DIRECTORY="$SCRIPT_DIR/litellm"
readonly LITELLM_START="$LITELLM_BOX_DIRECTORY/start-litellm.sh"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-litellm.sh [box arguments...]

Starts the portable LiteLLM box of the sandbox: PostgreSQL and the LiteLLM proxy.
Every argument except -h/--help is passed to the launcher of the box.

Options:
  -h, --help  Show this help.
EOF
}

# Prints the user who runs the box instead of root, or fails when there is none.
resolve_box_user() {
    local box_user="${SUDO_USER:-}"

    # Without sudo, or with sudo from root itself, take the owner of the box.
    if [[ -z "$box_user" || "$box_user" == "root" ]]; then
        box_user="$(stat -c '%U' "$LITELLM_BOX_DIRECTORY" 2> /dev/null || true)"
    fi

    # An owner without an account on this machine has the name UNKNOWN, and cannot run the box either.
    if [[ -z "$box_user" || "$box_user" == "root" || "$box_user" == "UNKNOWN" ]]; then
        printf '[ERROR] Refusing to run the LiteLLM box as root (PostgreSQL forbids it).\n' >&2
        printf '[ERROR] Re-run from a normal account, or with sudo from one so SUDO_USER is set.\n' >&2
        return 1
    fi

    printf '%s\n' "$box_user"
}

main() {
    # Answer --help here, so a help request never starts the service.
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        usage
        return 0
    fi

    # Stop with a clear message when the sandbox was published without the box.
    if [[ ! -f "$LITELLM_START" ]]; then
        printf '[ERROR] The portable LiteLLM box was not found at "%s".\n' "$LITELLM_BOX_DIRECTORY" >&2
        printf '[ERROR] This sandbox was published without the LiteLLM subsystem.\n' >&2
        return 1
    fi

    # Restore the permission that some copy tools drop. A read-only box then fails below with a clear message.
    if [[ ! -x "$LITELLM_START" ]]; then
        chmod +x "$LITELLM_START" || true
    fi

    # The box runs the sandbox's PowerShell. Set PATH here, because sudo resets it.
    export PATH="$SCRIPT_DIR/bot-utilities/powershell:$PATH"

    # PostgreSQL refuses to run as root, so go on as a normal user.
    if ((EUID == 0)); then
        local box_user
        box_user="$(resolve_box_user)"
        printf "Re-running as '%s' (PostgreSQL refuses to run as root)...\n" "$box_user" >&2
        exec sudo -u "$box_user" env PATH="$PATH" "$LITELLM_START" "$@"
    fi

    # Replace this shell with the box, so signals and the exit code belong to it.
    exec "$LITELLM_START" "$@"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
