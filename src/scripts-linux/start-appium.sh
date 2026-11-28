#!/usr/bin/env bash
# Purpose:
#   Linux and macOS equivalent of start-appium.cmd. Starts the Appium server from the sandbox for G4 Android
#   sessions, on Appium's default address and port (0.0.0.0:4723).
#
# Usage:
#   ./start-appium.sh [appium arguments...]
#   ./start-appium.sh --port 4724
#   ./start-appium.sh --help
#
#   Every argument except -h/--help goes to Appium unchanged. The script exits with Appium's exit code, or with 1
#   when the sandbox has no Appium.
#
# Environment:
#   APPIUM_HOME      Set to <sandbox>/appium-home, so the installed drivers (UiAutomator2) stay inside the sandbox.
#   JAVA_HOME        Set to the bundled JDK when it is not already set.
#   ANDROID_HOME     Required by UiAutomator2 (adb, apksigner, aapt2). Taken from ANDROID_SDK_ROOT when unset, then
#                    from the sandbox's bundled SDK (<sandbox>/android); a warning is shown when no SDK is found.
#   ANDROID_SDK_ROOT Set to ANDROID_HOME when it is not already set.
#
# Compatibility:
#   Bash 3.2 and later. macOS ships Bash 3.2 as /bin/bash, so this launcher uses only syntax that Bash 3.2 and 4.4
#   share and has no Bash 4.4 runtime guard; Linux and macOS (x64 sandboxes).
set -Eeuo pipefail

# The sandbox root, which holds this launcher; every path below is anchored to it, not to the caller's directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

# The bundled Node.js and the Appium package installed into it by the sandbox builder.
readonly NODE_EXECUTABLE="$SCRIPT_DIR/runtime/nodejs/bin/node"
readonly APPIUM_PACKAGE="$SCRIPT_DIR/runtime/nodejs/lib/node_modules/appium"
readonly APPIUM_MAIN="$APPIUM_PACKAGE/index.js"

# Prints the launcher usage.
usage() {
    cat <<'EOF'
Usage: ./start-appium.sh [appium arguments...]

Starts the sandbox's Appium server (default 0.0.0.0:4723) with APPIUM_HOME inside the sandbox.
Every argument except -h/--help is passed to Appium, for example --port 4724.
The sandbox's Android SDK (android/) is used unless ANDROID_HOME or ANDROID_SDK_ROOT names another SDK.
EOF
}

# Re-creates the absolute paths Appium keeps for its drivers, so a moved or copied sandbox keeps working.
repair_appium_home() {
    local extension_directory
    local link_path

    # Appium links its own package into every installed extension (node_modules/appium); point each link at this
    # sandbox's Appium package, and leave a real folder of that name alone.
    for extension_directory in "$APPIUM_HOME"/node_modules/*/; do
        [ -d "${extension_directory}node_modules" ] || continue
        link_path="${extension_directory}node_modules/appium"

        if [ -L "$link_path" ] || [ ! -e "$link_path" ]; then
            rm -f "$link_path"
            ln -s "$APPIUM_PACKAGE" "$link_path"
        fi
    done

    # Drop the cached manifest, whose installPath entries are absolute; Appium rebuilds it from appium-home on start.
    rm -f "$APPIUM_HOME/node_modules/.cache/appium/extensions.yaml"
}

main() {
    # Answer --help here, so a help request never starts the server.
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        usage
        return 0
    fi

    # Stop with a clear message when the sandbox was published without Appium.
    if [ ! -f "$APPIUM_MAIN" ]; then
        echo "[ERROR] Appium was not found at \"$APPIUM_MAIN\"." >&2
        echo "[ERROR] This sandbox was published without Appium." >&2
        return 1
    fi

    # Keep Appium's drivers and manifest inside the sandbox for this process only, then repair their paths.
    export APPIUM_HOME="$SCRIPT_DIR/appium-home"
    repair_appium_home

    # Point Appium at the bundled JDK; nothing is written to the user's profile.
    if [ -z "${JAVA_HOME:-}" ] && [ -x "$SCRIPT_DIR/runtime/jdk/bin/java" ]; then
        export JAVA_HOME="$SCRIPT_DIR/runtime/jdk"
    fi

    # Use the caller's Android SDK first, then the sandbox's bundled SDK, so an explicit SDK always wins.
    if [ -z "${ANDROID_HOME:-}" ] && [ -n "${ANDROID_SDK_ROOT:-}" ]; then
        export ANDROID_HOME="$ANDROID_SDK_ROOT"
    fi

    if [ -z "${ANDROID_HOME:-}" ] && [ -x "$SCRIPT_DIR/android/platform-tools/adb" ]; then
        export ANDROID_HOME="$SCRIPT_DIR/android"
    fi

    # Warn without stopping when no SDK was found, because Appium itself still starts for other drivers.
    if [ -z "${ANDROID_HOME:-}" ]; then
        echo "[WARNING] No Android SDK was found in \"$SCRIPT_DIR/android\", and ANDROID_HOME and ANDROID_SDK_ROOT are not set." >&2
        echo "[WARNING] Appium starts, but Android sessions need the Android SDK." >&2
    elif [ -z "${ANDROID_SDK_ROOT:-}" ]; then
        export ANDROID_SDK_ROOT="$ANDROID_HOME"
    fi

    # Replace this shell with Appium, so signals and the exit code belong to the server.
    exec "$NODE_EXECUTABLE" "$APPIUM_MAIN" "$@"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
