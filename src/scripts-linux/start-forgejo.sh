#!/usr/bin/env bash
# Purpose:
#   Starts the portable Forgejo box of the sandbox, which serves the source control.
#
# Usage:
#   ./start-forgejo.sh [box arguments...]
#   ./start-forgejo.sh --help
#
#   Every argument except -h/--help goes to the launcher of the box unchanged.
#
# Output:
#   The output of the box. Diagnostics of this launcher go to standard error.
#
# Side effects:
#   Makes the launcher of the box executable when a copy lost that permission.
#
# Exit codes:
#   0  Help was shown, or the box was started.
#   1  The box is missing or incomplete.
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

# The box and the launcher that its installer generated.
readonly FORGEJO_BOX_DIRECTORY="$SCRIPT_DIR/forgejo"
readonly FORGEJO_START="$FORGEJO_BOX_DIRECTORY/start-forgejo.sh"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-forgejo.sh [box arguments...]

Starts the portable Forgejo box of the sandbox.
Every argument except -h/--help is passed to the launcher of the box.

Options:
  -h, --help  Show this help.
EOF
}

# Fails with the reason when a part of the box is missing.
assert_forgejo_box() {
    local required_path

    # A sandbox can be published without the source control.
    if [[ ! -d "$FORGEJO_BOX_DIRECTORY" ]]; then
        printf '[ERROR] The portable Forgejo box was not found at "%s".\n' "$FORGEJO_BOX_DIRECTORY" >&2
        printf '[ERROR] This sandbox was published without the source-control subsystem.\n' >&2
        return 1
    fi

    # The installer always lays the box out like this. Refuse to start when a part is missing: the generated
    # launcher fails later with an unrelated error, such as a missing log directory, that hides the real cause.
    for required_path in \
        "start-forgejo.sh" \
        "bin/forgejo" \
        "data/forgejo.db" \
        "custom/conf/app.ini" \
        "runner/forgejo-runner"; do
        if [[ ! -e "$FORGEJO_BOX_DIRECTORY/$required_path" ]]; then
            printf '[ERROR] The Forgejo box at "%s" is incomplete: "%s" is missing.\n' \
                "$FORGEJO_BOX_DIRECTORY" "$required_path" >&2
            printf '[ERROR] The sandbox was published from a failed source-control deployment.\n' >&2
            return 1
        fi
    done
}

main() {
    # Answer --help here, so a help request never starts the service.
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        usage
        return 0
    fi

    assert_forgejo_box

    # Restore the permission that some copy tools drop. A read-only box then fails below with a clear message.
    if [[ ! -x "$FORGEJO_START" ]]; then
        chmod +x "$FORGEJO_START" || true
    fi

    # Replace this shell with the box, so signals and the exit code belong to it.
    exec "$FORGEJO_START" "$@"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
