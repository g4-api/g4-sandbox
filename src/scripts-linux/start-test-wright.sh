#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=add-runtime.sh
source "$SCRIPT_DIR/add-runtime.sh"

cd "$SCRIPT_DIR/bot-utilities/g4-test-wright"
exec ./g4-test-wright
