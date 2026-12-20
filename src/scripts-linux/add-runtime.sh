# shellcheck shell=bash
# Purpose:
#   Points the calling launcher at the sandbox's own runtimes. Linux and macOS equivalent of add-runtime.cmd.
#
# Usage:
#   source "$SCRIPT_DIR/add-runtime.sh"
#
#   The file is a sourced library, so it has no shebang and no command line of its own. Running it directly only
#   prints a notice and exits with 2.
#
# Inputs:
#   The sandbox root is the folder that holds this file; every path is anchored to it, never to the caller's
#   current directory.
#
# Environment (exported into the caller; always replaces the caller's value when the runtime exists):
#   JAVA_HOME         <sandbox>/runtime/jdk
#   DOTNET_ROOT       <sandbox>/runtime/dotnet
#   ANDROID_HOME      <sandbox>/runtime/android
#   ANDROID_SDK_ROOT  <sandbox>/runtime/android
#   PATH              gains, in front and without duplicates: jdk/bin, dotnet, nodejs/bin, android/platform-tools,
#                     the newest android/build-tools version, and bot-utilities/curl.
#
# Output:
#   Nothing on standard output. A runtime the sandbox was published without is skipped silently and the caller's
#   own value for it is left unchanged.
#
# Side effects:
#   Environment of the sourcing shell only. Nothing is written to disk, the user's profile or the machine.
#
# Exit codes:
#   0  Environment prepared.
#   2  The file was run instead of sourced.
#
# Compatibility:
#   Bash 3.2 and later, because macOS ships Bash 3.2 as /bin/bash and the launchers that source this file must run
#   there. The file uses only syntax that Bash 3.2 and 4.4 share, so it has no Bash 4.4 runtime guard. It also
#   leaves the caller's shell options (set -e, -u, pipefail) untouched. Linux and macOS (x64 sandboxes).

# Refuses to run as a command, because a child process cannot change its parent's environment.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    printf 'add-runtime.sh must be sourced: source "<sandbox>/add-runtime.sh"\n' >&2
    exit 2
fi

# Folders found so far, each followed by ':'; they are put in front of PATH in one step at the end.
ADD_RUNTIME_QUEUE=''

# Queues one folder for the front of PATH when it exists and PATH does not already hold it.
add_runtime_queue_folder() {
    local folder_path=$1

    # A missing folder or an entry already on PATH needs no change, which keeps repeated calls idempotent.
    if [ ! -d "$folder_path" ]; then
        return 0
    fi

    case ":${PATH:-}:" in
        *":$folder_path:"*) return 0 ;;
    esac

    ADD_RUNTIME_QUEUE="$ADD_RUNTIME_QUEUE$folder_path:"
}

# Queues the newest build-tools version folder (the last one in name order; the sandbox ships a single version).
add_runtime_queue_latest_build_tools() {
    local build_tools_root=$1
    local version_path
    local latest_path=''

    for version_path in "$build_tools_root"/*/; do
        if [ -d "$version_path" ]; then
            latest_path=${version_path%/}
        fi
    done

    if [ -n "$latest_path" ]; then
        add_runtime_queue_folder "$latest_path"
    fi
}

# Resolves the sandbox root and applies every runtime found under it.
add_runtime_apply() {
    local sandbox_root
    local runtime_root

    # Anchor to this file so the result does not depend on the caller's directory.
    if ! sandbox_root=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd); then
        printf 'add-runtime.sh could not resolve the sandbox folder.\n' >&2
        return 1
    fi

    runtime_root="$sandbox_root/runtime"

    # Java: the Selenium grid, Appium and VS Code extensions that need Java (SonarQube for IDE) read JAVA_HOME.
    if [ -x "$runtime_root/jdk/bin/java" ]; then
        export JAVA_HOME="$runtime_root/jdk"
        add_runtime_queue_folder "$runtime_root/jdk/bin"
    fi

    # .NET: the host that runs the Hub, the driver servers and the recorders.
    if [ -x "$runtime_root/dotnet/dotnet" ]; then
        export DOTNET_ROOT="$runtime_root/dotnet"
        add_runtime_queue_folder "$runtime_root/dotnet"
    fi

    # Node.js: node, npm and the globally installed packages (Appium).
    if [ -x "$runtime_root/nodejs/bin/node" ]; then
        add_runtime_queue_folder "$runtime_root/nodejs/bin"
    fi

    # Android SDK: adb, apksigner and aapt2. ANDROID_SDK_ROOT is the older name that some tools still read.
    if [ -x "$runtime_root/android/platform-tools/adb" ]; then
        export ANDROID_HOME="$runtime_root/android"
        export ANDROID_SDK_ROOT="$runtime_root/android"
        add_runtime_queue_folder "$runtime_root/android/platform-tools"
        add_runtime_queue_latest_build_tools "$runtime_root/android/build-tools"
    fi

    # curl: the bundled copy wins over the system one for VS Code terminals and the bots they start.
    if [ -x "$sandbox_root/bot-utilities/curl/curl" ]; then
        add_runtime_queue_folder "$sandbox_root/bot-utilities/curl"
    fi

    # Put every queued folder at the front of PATH in one step, in the order they were queued.
    if [ -n "$ADD_RUNTIME_QUEUE" ]; then
        export PATH="$ADD_RUNTIME_QUEUE${PATH:-}"
    fi
}

# Helpers and the queue are removed again so sourcing leaves only the exported variables behind.
if add_runtime_apply; then
    add_runtime_status=0
else
    add_runtime_status=1
fi

unset -f add_runtime_apply add_runtime_queue_folder add_runtime_queue_latest_build_tools
unset ADD_RUNTIME_QUEUE

# The status goes back to the caller, so a failed resolution is visible under set -e.
if [ "$add_runtime_status" -ne 0 ]; then
    unset add_runtime_status
    return 1
fi

unset add_runtime_status
