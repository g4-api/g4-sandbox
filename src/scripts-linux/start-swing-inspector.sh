#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=add-runtime.sh
source "$SCRIPT_DIR/add-runtime.sh"

cd "$SCRIPT_DIR/bot-utilities/swing-inspector-x64"

# macOS keeps the program inside an application folder, and Linux beside its files.
if [[ -d "G4 Swing Inspector.app" ]]; then
    exec "./G4 Swing Inspector.app/Contents/MacOS/G4 Swing Inspector"
fi

exec ./g4-swing-inspector
