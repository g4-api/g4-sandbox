#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=add-runtime.sh
source "$SCRIPT_DIR/add-runtime.sh"

cd "$SCRIPT_DIR/drivers/swing-driver-server"
exec "$SCRIPT_DIR/runtime/dotnet/dotnet" Swing.DriverServer.dll
