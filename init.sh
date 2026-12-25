#!/usr/bin/env bash
# ============================================================================
# init.sh - GitHub to Codeberg Migration Tool Setup
# ============================================================================
# Initializes the project by copying the env template, setting permissions,
# and verifying dependencies and minimum versions.
# ============================================================================

set -euo pipefail
umask 077

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
MIGRATE_SCRIPT="${SCRIPT_DIR}/migrate.sh"
ENV_EXAMPLE="${SCRIPT_DIR}/.env.example"
ENV_FILE="${SCRIPT_DIR}/.env"
METADATA_HELPER="${SCRIPT_DIR}/lib/metadata.py"

version_ge() {
    local actual="$1" min="$2"
    local a1 a2 m1 m2
    IFS=. read -r a1 a2 _ <<< "$actual"
    IFS=. read -r m1 m2 _ <<< "$min"
    [[ "${a1:-}" =~ ^[0-9]+$ && "${a2:-0}" =~ ^[0-9]+$ ]] || return 1
    if (( a1 > m1 )); then return 0; fi
    if (( a1 == m1 && a2 >= m2 )); then return 0; fi
    return 1
}

echo "============================================"
echo "  GitHub to Codeberg Migration Tool - Setup"
echo "============================================"
echo ""

# Step 1: Create .env from example if missing
if [[ -L "$ENV_FILE" ]]; then
    echo "[ERROR] .env is a symlink; refusing to use or overwrite it." >&2
    exit 1
elif [[ ! -f "$ENV_FILE" ]]; then
    if [[ -f "$ENV_EXAMPLE" ]]; then
        cp "$ENV_EXAMPLE" "$ENV_FILE"
        chmod 600 "$ENV_FILE" 2>/dev/null || true
        echo "[OK]  Created .env from .env.example"
        echo "      Edit .env and add your tokens before running migrate.sh"
    else
        echo "[ERROR] .env.example not found" >&2
        exit 1
    fi
else
    chmod 600 "$ENV_FILE" 2>/dev/null || true
    echo "[OK]  .env already exists"
    if grep -q 'your_.*_token_here' "$ENV_FILE" 2>/dev/null; then
        echo "[WARN] .env still contains placeholder token values"
    fi
fi

# Step 2: Set execute permission on migrate.sh
if [[ -f "$MIGRATE_SCRIPT" ]]; then
    chmod +x "$MIGRATE_SCRIPT" 2>/dev/null || true
    echo "[OK]  Execute permission set on migrate.sh"
else
    echo "[ERROR] migrate.sh not found" >&2
    exit 1
fi

# Step 3: Check dependencies and minimum versions
echo ""
echo "Checking dependencies..."

FAILED=false
if (( BASH_VERSINFO[0] < 4 )); then
    echo "[ERROR] Bash 4.0 or newer is required (found ${BASH_VERSION})" >&2
    FAILED=true
else
    echo "[OK]  bash found: ${BASH_VERSION}"
fi

if command -v git &>/dev/null; then
    git_raw="$(git --version 2>/dev/null || true)"
    if [[ "$git_raw" =~ ([0-9]+\.[0-9]+) ]]; then
        git_ver="${BASH_REMATCH[1]}"
        if version_ge "$git_ver" "2.28"; then
            echo "[OK]  git found: $(command -v git) (${git_ver})"
        else
            echo "[ERROR] Git 2.28 or newer is required (found ${git_ver})" >&2
            FAILED=true
        fi
    else
        echo "[OK]  git found: $(command -v git)"
    fi
else
    echo "[ERROR] git is not installed" >&2
    FAILED=true
fi

if command -v curl &>/dev/null; then
    curl_raw="$(curl --version 2>/dev/null | sed -n '1p' || true)"
    if [[ "$curl_raw" =~ curl[[:space:]]+([0-9]+\.[0-9]+) ]]; then
        curl_ver="${BASH_REMATCH[1]}"
        if version_ge "$curl_ver" "7.55"; then
            echo "[OK]  curl found: $(command -v curl) (${curl_ver})"
        else
            echo "[ERROR] curl 7.55 or newer is required (found ${curl_ver})" >&2
            FAILED=true
        fi
    else
        echo "[OK]  curl found: $(command -v curl)"
    fi
else
    echo "[ERROR] curl is not installed" >&2
    FAILED=true
fi

if [[ ! -r "$METADATA_HELPER" ]]; then
    echo "[ERROR] lib/metadata.py not found or unreadable" >&2
    FAILED=true
else
    echo "[OK]  lib/metadata.py found"
fi

PYTHON_FOUND=""
for candidate in python3 python; do
    if command -v "$candidate" &>/dev/null && \
        "$candidate" -I -c 'import json, sys; sys.exit(0 if sys.version_info >= (3, 6) else 1)' &>/dev/null; then
        PYTHON_FOUND="$candidate"
        py_ver="$("$candidate" -I -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null || true)"
        echo "[OK]  ${candidate} found: $(command -v "$candidate") (${py_ver})"
        break
    fi
done
if [[ -z "$PYTHON_FOUND" ]]; then
    echo "[ERROR] Python 3.6 or newer is required" >&2
    FAILED=true
fi

echo ""
if [[ "$FAILED" == true ]]; then
    echo "Setup completed with errors. Install or upgrade missing dependencies and try again." >&2
    exit 1
fi

echo "============================================"
echo "  Setup complete. Configure your tokens before migrating."
echo "  Run: bash migrate.sh --dry-run owner/repo"
echo "============================================"
