#!/usr/bin/env bash
# ============================================================================
# init.sh — GitHub → Codeberg Migration Tool Setup
# ============================================================================
# Initializes the project by copying the env template, setting permissions,
# and verifying dependencies.
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MIGRATE_SCRIPT="${SCRIPT_DIR}/migrate.sh"
ENV_EXAMPLE="${SCRIPT_DIR}/.env.example"
ENV_FILE="${SCRIPT_DIR}/.env"

echo "============================================"
echo "  GitHub → Codeberg Migration Tool - Setup"
echo "============================================"
echo ""

# Step 1: Create .env from example if it doesn't exist
if [[ ! -f "$ENV_FILE" ]]; then
    if [[ -f "$ENV_EXAMPLE" ]]; then
        cp "$ENV_EXAMPLE" "$ENV_FILE"
        echo "[OK]  Created .env from .env.example"
        echo "      Edit .env and add your tokens before running migrate.sh"
    else
        echo "[WARN] .env.example not found"
    fi
else
    echo "[OK]  .env already exists"
fi

# Step 2: Set execute permission on migrate.sh
if [[ -f "$MIGRATE_SCRIPT" ]]; then
    chmod +x "$MIGRATE_SCRIPT"
    echo "[OK]  Execute permission set on migrate.sh"
else
    echo "[ERROR] migrate.sh not found"
    exit 1
fi

# Step 3: Check dependencies
echo ""
echo "Checking dependencies..."

check_dep() {
    if command -v "$1" &>/dev/null; then
        echo "[OK]  $1 found: $(command -v "$1")"
    else
        echo "[ERROR] $1 is not installed"
        FAILED=true
    fi
}

FAILED=false
check_dep git
check_dep curl

echo ""
if [[ "$FAILED" == true ]]; then
    echo "Setup completed with errors. Install missing dependencies and try again."
    exit 1
fi

echo "============================================"
echo "  Setup complete! Ready to migrate."
echo "  Run: ./migrate.sh <user/repo>"
echo "============================================"
