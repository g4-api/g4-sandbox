#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=add-runtime.sh
source "$SCRIPT_DIR/add-runtime.sh"

cd "$SCRIPT_DIR/bot-utilities/chromium-recorder-x64"
exec "$SCRIPT_DIR/runtime/dotnet/dotnet" G4.Recorders.Chromium.dll
