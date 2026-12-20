# shellcheck shell=bash
# Purpose:
#   Keeps folders that an extension insists on creating in the user's home inside the sandbox. Linux equivalent of
#   link-home-folders.cmd.
#
# Usage:
#   source "$SCRIPT_DIR/link-home-folders.sh"
#
#   The file is a sourced library, so it has no shebang and no command line of its own. Running it directly only
#   prints a notice and exits with 2.
#
# Why:
#   VS Code portable mode moves VS Code's own folders into bot-utilities/vs-code/data, but an extension may still
#   write to $HOME. C# Dev Tools keeps its debugger and diagrams in $HOME/.vscode-csharp-dev-tools.
#
# Effect:
#   $HOME/.vscode-csharp-dev-tools becomes a symbolic link to
#   <sandbox>/bot-utilities/vs-code/data/home/.vscode-csharp-dev-tools, so what the extension writes there lands in the
#   sandbox and travels with it. A real folder of that name is moved into the sandbox first (entries that already
#   exist there are left in place and the folder is then not linked), a link to another sandbox is pointed at this
#   one, and a link that is already right is left alone so a running VS Code is not disturbed.
#
# Output:
#   Nothing on standard output. A problem prints a warning on standard error and the launcher carries on, because the
#   link is a convenience and VS Code itself works without it.
#
# Side effects:
#   Creates folders under the sandbox, and one symbolic link in $HOME. Nothing else outside the sandbox is touched.
#
# Exit codes:
#   0  Done, or nothing to do.
#   2  The file was run instead of sourced.
#
# Compatibility:
#   Bash 3.2 and later (see add-runtime.sh); leaves the caller's shell options untouched. Linux; the macOS sandbox
#   has no VS Code portable.

# Refuses to run as a command, so a mistake cannot be mistaken for a working link.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    printf 'link-home-folders.sh must be sourced: source "<sandbox>/link-home-folders.sh"\n' >&2
    exit 2
fi

# Links one folder of the home directory to the same name under the sandbox's home mirror.
link_home_folder() {
    local folder_name=$1
    local sandbox_root=$2
    local link_path="$HOME/$folder_name"
    local target_path="$sandbox_root/bot-utilities/vs-code/data/home/$folder_name"
    local entry_path

    # Create the sandbox side first, so a link never points at nothing.
    if ! mkdir -p "$target_path"; then
        printf '[WARNING] Could not create "%s"; the extension will use "%s".\n' "$target_path" "$link_path" >&2
        return 0
    fi

    # Leave a link that already points here alone; replace a link to another place.
    if [ -L "$link_path" ]; then
        if [ "$(readlink "$link_path")" = "$target_path" ]; then
            return 0
        fi

        rm -f "$link_path"
    fi

    # Move the content of a real folder into the sandbox first, so a debugger installed earlier is kept.
    if [ -d "$link_path" ]; then
        for entry_path in "$link_path"/* "$link_path"/.[!.]* "$link_path"/..?*; do
            if [ ! -e "$entry_path" ] && [ ! -L "$entry_path" ]; then
                continue
            fi

            if [ -e "$target_path/${entry_path##*/}" ] || [ -L "$target_path/${entry_path##*/}" ]; then
                continue
            fi

            mv -- "$entry_path" "$target_path/"
        done

        if ! rmdir "$link_path" 2>/dev/null; then
            printf '[WARNING] "%s" still holds files that are also in the sandbox; it stays where it is.\n' "$link_path" >&2
            return 0
        fi
    elif [ -e "$link_path" ]; then
        printf '[WARNING] "%s" is not a folder; it stays where it is.\n' "$link_path" >&2
        return 0
    fi

    if ! ln -s "$target_path" "$link_path"; then
        printf '[WARNING] Could not link "%s" to "%s".\n' "$link_path" "$target_path" >&2
    fi

    return 0
}

# Resolves the sandbox root and links every folder of the list.
link_home_folders_apply() {
    local sandbox_root

    # Nothing to do without a home folder.
    if [ -z "${HOME:-}" ]; then
        return 0
    fi

    # Anchor to this file so the result does not depend on the caller's directory.
    if ! sandbox_root=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd); then
        printf 'link-home-folders.sh could not resolve the sandbox folder.\n' >&2
        return 0
    fi

    # A sandbox published without VS Code has nothing to link.
    if [ ! -d "$sandbox_root/bot-utilities/vs-code/data" ]; then
        return 0
    fi

    link_home_folder '.vscode-csharp-dev-tools' "$sandbox_root"
}

link_home_folders_apply

# The helpers are removed again so sourcing leaves nothing behind.
unset -f link_home_folders_apply link_home_folder
