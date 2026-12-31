#!/usr/bin/env bash
# Purpose:
#   Linux equivalent of start-vscode.cmd. Installs or updates every extension of the sandbox, then starts VS Code.
#
# Usage:
#   ./start-vscode.sh
#   ./start-vscode.sh --help
#
# Output:
#   The extensions that are installed or updated. Diagnostics go to standard error.
#
# Side effects:
#   Writes to the portable data of VS Code in the sandbox. Keeps the home folder of C# Dev Tools in the sandbox and
#   puts a link to it in $HOME (see link-home-folders.sh). VS Code goes on after this launcher ends.
#
# Exit codes:
#   0  Help was shown, or VS Code was started. An extension that fails is reported and does not stop the start.
#   1  VS Code is missing from the sandbox.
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

# The bundled VS Code, its command line, and the extension packages of the sandbox.
readonly VS_CODE_CLI="$SCRIPT_DIR/bot-utilities/vs-code/bin/code"
readonly VS_CODE_EXECUTABLE="$SCRIPT_DIR/bot-utilities/vs-code/code"
readonly VSIX_DIRECTORY="$SCRIPT_DIR/bot-utilities/vsixs"

# Prints the launcher usage.
usage() {
    cat << 'EOF'
Usage: ./start-vscode.sh

Installs or updates the bundled VS Code extensions, then starts VS Code from the sandbox.

Options:
  -h, --help  Show this help.
EOF
}

# Prints the value of one attribute of an XML tag, or nothing when the attribute is missing.
read_tag_attribute() {
    local tag=$1
    local attribute_name=$2
    local attribute_pattern="[[:space:]]${attribute_name}=\"([^\"]*)\""

    if [[ "$tag" =~ $attribute_pattern ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    fi
}

# Prints "<publisher>.<name>@<version>" of a VSIX, or nothing when the package cannot be read.
read_vsix_manifest() {
    local vsix_file="$1"
    local identity_tag
    local publisher
    local name
    local version

    # Prefer unzip, which most machines have. Read the Identity tag of the VSIX, which exists once, and not its
    # package.json, where a search for "name" also finds the names of commands and authors.
    if command -v unzip > /dev/null 2>&1; then
        identity_tag="$(unzip -p "$vsix_file" extension.vsixmanifest 2> /dev/null |
            tr '\r\n' '  ' |
            sed -n 's/.*\(<Identity[[:space:]][^>]*>\).*/\1/p' ||
            true)"

        publisher="$(read_tag_attribute "$identity_tag" "Publisher")"
        name="$(read_tag_attribute "$identity_tag" "Id")"
        version="$(read_tag_attribute "$identity_tag" "Version")"

        if [[ -n "$publisher" && -n "$name" && -n "$version" ]]; then
            printf '%s.%s@%s\n' "$publisher" "$name" "$version"
            return
        fi
    fi

    # Python reads the package on a machine without unzip.
    if command -v python3 > /dev/null 2>&1; then
        python3 - "$vsix_file" << 'PYTHON'
import json
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as archive:
    with archive.open("extension/package.json") as package:
        manifest = json.load(package)
        print(manifest["publisher"] + "." + manifest["name"] + "@" + manifest["version"])
PYTHON
    fi
}

# Returns success only when the first numeric dotted version is newer.
version_is_newer() {
    local candidate="$1"
    local installed="$2"
    local candidate_parts
    local installed_parts
    local part_count
    local index
    local candidate_part
    local installed_part

    # Report a version that is not made of numbers as its own case, because it cannot be compared.
    if [[ ! "$candidate" =~ ^[0-9]+(\.[0-9]+)*$ ]] || [[ ! "$installed" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        return 2
    fi

    IFS='.' read -r -a candidate_parts <<< "$candidate"
    IFS='.' read -r -a installed_parts <<< "$installed"

    # Compare as many parts as the longer version has, so 1.2 is older than 1.2.1.
    part_count="${#candidate_parts[@]}"
    if ((${#installed_parts[@]} > part_count)); then
        part_count="${#installed_parts[@]}"
    fi

    # The first part that differs decides. Read the parts as decimal, so a leading zero does not mean octal.
    for ((index = 0; index < part_count; index++)); do
        candidate_part=$((10#${candidate_parts[index]:-0}))
        installed_part=$((10#${installed_parts[index]:-0}))

        if ((candidate_part > installed_part)); then
            return 0
        fi
        if ((candidate_part < installed_part)); then
            return 1
        fi
    done

    return 1
}

# Installs one extension package when VS Code does not have it yet, or has an older version.
update_extension() {
    local vsix_file=$1
    local manifest_entry
    local bundled_id
    local bundled_version
    local installed_entry
    local installed_version
    local comparison_status=0

    # Skip a package that cannot be read, so one bad file does not hold back the others.
    manifest_entry="$(read_vsix_manifest "$vsix_file" || true)"
    if [[ -z "$manifest_entry" ]]; then
        printf "Could not read the bundled extension manifest from '%s'.\n" "$vsix_file" >&2
        return 0
    fi

    # Ask VS Code what it has now. An extension that is not installed gives an empty line. VS Code gets no input,
    # because it would otherwise read the list of packages that the caller is going through.
    bundled_id="${manifest_entry%@*}"
    bundled_version="${manifest_entry#*@}"
    installed_entry="$("$VS_CODE_CLI" --list-extensions --show-versions 2> /dev/null < /dev/null |
        grep -i "^${bundled_id}@" |
        head -n 1 ||
        true)"
    installed_version="${installed_entry#*@}"

    # Never replace an extension that the user updated to a newer version.
    if [[ -z "$installed_entry" ]]; then
        printf "Installing VS Code extension from '%s'.\n" "$vsix_file"
    else
        version_is_newer "$bundled_version" "$installed_version" || comparison_status=$?

        if ((comparison_status == 2)); then
            printf "Could not compare installed version '%s' with bundled version '%s'.\n" \
                "$installed_version" "$bundled_version" >&2
        fi

        if ((comparison_status != 0)); then
            return 0
        fi

        printf 'Updating VS Code extension from %s to %s.\n' "$installed_version" "$bundled_version"
    fi

    # Report a failed installation and go on, because VS Code also works without the extension.
    if ! "$VS_CODE_CLI" --install-extension "$vsix_file" < /dev/null; then
        printf 'Failed to install VS Code extension: %s\n' "$vsix_file" >&2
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

    # Point VS Code, its terminals and the bots it starts at the sandbox runtimes and the bundled curl. VS Code also
    # starts without them, so a failure here does not stop the launcher.
    # shellcheck source=add-runtime.sh
    source "$SCRIPT_DIR/add-runtime.sh" || true

    # Keep the debugger and the diagrams of C# Dev Tools in the sandbox. A failed link does not stop VS Code.
    # shellcheck source=link-home-folders.sh
    source "$SCRIPT_DIR/link-home-folders.sh" || true

    # Bring the extensions up to date before VS Code starts, because it loads them only once.
    local vsix_file
    if [[ -x "$VS_CODE_CLI" ]]; then
        while IFS= read -r vsix_file; do
            update_extension "$vsix_file"
        done < <(find "$VSIX_DIRECTORY" -maxdepth 1 -type f -name "*.vsix" 2> /dev/null | sort || true)
    else
        printf 'Bundled VS Code CLI was not found or is not executable: %s\n' "$VS_CODE_CLI" >&2
    fi

    # Start VS Code in the background, so the terminal is free again.
    if [[ -x "$VS_CODE_EXECUTABLE" ]]; then
        "$VS_CODE_EXECUTABLE" &
    elif [[ -x "$VS_CODE_CLI" ]]; then
        "$VS_CODE_CLI" &
    else
        printf 'Bundled VS Code executable was not found: %s\n' "$VS_CODE_EXECUTABLE" >&2
        return 1
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
