#!/usr/bin/env bash
# ============================================================================
# migrate.sh — GitHub → Codeberg Repository Migration Tool
# ============================================================================
# Automates the full mirror-clone + push workflow for migrating repositories
# from GitHub to Codeberg. Supports both interactive and non-interactive modes.
#
# Usage:
#   ./migrate.sh <github_user/repo> [codeberg_user/repo]
#
# If codeberg_user/repo is omitted, the same user/repo path is used.
#
# Dependencies: git, curl
# License: MIT
# ============================================================================

set -euo pipefail

# ──────────────────────────────────────────────────────────────────────────────
# Constants & Defaults
# ──────────────────────────────────────────────────────────────────────────────
readonly SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
readonly VERSION="1.0.0"
readonly ENV_FILE="${SCRIPT_DIR}/.env"
readonly TMP_DIR_PREFIX="gh2cb_migrate_"

# ANSI color codes
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly CYAN='\033[0;36m'
readonly BOLD='\033[1m'
readonly RESET='\033[0m'

# ──────────────────────────────────────────────────────────────────────────────
# Logging Functions
# ──────────────────────────────────────────────────────────────────────────────

log_info() {
    echo -e "${BLUE}[INFO]${RESET}  $*"
}

log_success() {
    echo -e "${GREEN}[OK]${RESET}    $*"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${RESET}  $*"
}

log_error() {
    echo -e "${RED}[ERROR]${RESET} $*" >&2
}

log_step() {
    echo -e "\n${CYAN}${BOLD}▶ $*${RESET}"
}

# ──────────────────────────────────────────────────────────────────────────────
# Utility Functions
# ──────────────────────────────────────────────────────────────────────────────

# Print usage information and exit
usage() {
    cat <<EOF
${BOLD}${SCRIPT_NAME}${RESET} v${VERSION} — GitHub → Codeberg Migration Tool

${BOLD}Usage:${RESET}
  ./${SCRIPT_NAME} <github_user/repo> [codeberg_user/repo]

${BOLD}Arguments:${RESET}
  github_user/repo     Source repository on GitHub (e.g. octocat/hello-world)
  codeberg_user/repo   Target repository on Codeberg (optional; defaults to same path)

${BOLD}Options:${RESET}
  -h, --help           Show this help message
  -v, --version        Show version
  --dry-run            Simulate the migration without pushing

${BOLD}Environment:${RESET}
  GITHUB_TOKEN         Personal access token for GitHub  (via .env or export)
  CODEBERG_TOKEN       Personal access token for Codeberg (via .env or export)

${BOLD}Examples:${RESET}
  ./${SCRIPT_NAME} octocat/hello-world
  ./${SCRIPT_NAME} octocat/hello-world myuser/hello-world
  ./${SCRIPT_NAME} --dry-run octocat/hello-world
EOF
    exit 0
}

# Print version and exit
version() {
    echo "${SCRIPT_NAME} v${VERSION}"
    exit 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Validation Functions
# ──────────────────────────────────────────────────────────────────────────────

# Check that a required command is available on PATH
check_dependency() {
    local cmd="$1"
    if ! command -v "$cmd" &>/dev/null; then
        log_error "'${cmd}' is not installed or not in PATH."
        log_error "Please install '${cmd}' and try again."
        exit 1
    fi
    log_success "'${cmd}' found: $(command -v "$cmd")"
}

# Validate all runtime dependencies
validate_dependencies() {
    log_step "Checking dependencies"
    check_dependency "git"
    check_dependency "curl"
}

# Load environment variables from .env file
load_env() {
    log_step "Loading credentials"

    if [[ -f "$ENV_FILE" ]]; then
        log_info "Reading ${ENV_FILE}"
        # Source only lines that look like KEY=VALUE (no commands)
        while IFS='=' read -r key value; do
            # Skip comments and blank lines
            [[ -z "$key" || "$key" =~ ^# ]] && continue
            # Trim surrounding quotes from value
            value="${value%\"}"
            value="${value#\"}"
            value="${value%\'}"
            value="${value#\'}"
            export "$key=$value"
        done < "$ENV_FILE"
    else
        log_warn ".env file not found at ${ENV_FILE}"
        log_info "Falling back to environment variables."
    fi

    # Validate tokens
    if [[ -z "${GITHUB_TOKEN:-}" ]]; then
        log_error "GITHUB_TOKEN is not set. Add it to .env or export it."
        exit 1
    fi
    if [[ -z "${CODEBERG_TOKEN:-}" ]]; then
        log_error "CODEBERG_TOKEN is not set. Add it to .env or export it."
        exit 1
    fi

    log_success "Credentials loaded successfully."
}

# Validate the user/repo argument format
validate_repo_path() {
    local repo_path="$1"
    local label="$2"
    if [[ ! "$repo_path" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
        log_error "Invalid ${label} format: '${repo_path}'"
        log_error "Expected format: user/repo (e.g. octocat/hello-world)"
        exit 1
    fi
}

# ──────────────────────────────────────────────────────────────────────────────
# Core Migration Functions
# ──────────────────────────────────────────────────────────────────────────────

# Create a temporary working directory and register cleanup trap
create_temp_dir() {
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${TMP_DIR_PREFIX}XXXXXX")"
    log_info "Temporary directory: ${WORK_DIR}"

    # Register cleanup on exit (success or failure)
    trap cleanup EXIT
}

# Remove the temporary directory
cleanup() {
    if [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" ]]; then
        log_step "Cleaning up"
        rm -rf "$WORK_DIR"
        log_success "Temporary directory removed."
    fi
}

# Clone the GitHub repository using --mirror
clone_mirror() {
    local github_repo="$1"
    local clone_url="https://${GITHUB_TOKEN}@github.com/${github_repo}.git"

    log_step "Cloning mirror from GitHub"
    log_info "Repository: github.com/${github_repo}"

    if ! git clone --mirror "$clone_url" "${WORK_DIR}/repo.git" 2>&1; then
        log_error "Failed to clone repository from GitHub."
        log_error "Check that the repository exists and your GITHUB_TOKEN has read access."
        exit 1
    fi

    log_success "Mirror clone completed."
}

# Verify the Codeberg repository exists (or create it via API)
ensure_codeberg_repo() {
    local codeberg_repo="$1"
    local repo_name="${codeberg_repo#*/}"
    local org_or_user="${codeberg_repo%/*}"

    log_step "Verifying Codeberg target"
    log_info "Target: codeberg.org/${codeberg_repo}"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" \
        -H "Authorization: token ${CODEBERG_TOKEN}" \
        "https://codeberg.org/api/v1/repos/${codeberg_repo}")

    if [[ "$http_code" == "200" ]]; then
        log_success "Repository exists on Codeberg."
    elif [[ "$http_code" == "404" ]]; then
        log_warn "Repository not found on Codeberg. Attempting to create it..."

        local create_code
        create_code=$(curl -s -o /dev/null -w "%{http_code}" \
            -X POST \
            -H "Authorization: token ${CODEBERG_TOKEN}" \
            -H "Content-Type: application/json" \
            -d "{\"name\": \"${repo_name}\", \"private\": false}" \
            "https://codeberg.org/api/v1/user/repos")

        if [[ "$create_code" == "201" ]]; then
            log_success "Repository created on Codeberg: ${codeberg_repo}"
        else
            log_error "Failed to create repository on Codeberg (HTTP ${create_code})."
            log_error "Please create it manually and try again."
            exit 1
        fi
    else
        log_error "Unexpected response from Codeberg API (HTTP ${http_code})."
        exit 1
    fi
}

# Push the mirrored repository to Codeberg
push_mirror() {
    local codeberg_repo="$1"
    local push_url="https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git"

    log_step "Pushing mirror to Codeberg"
    log_info "Destination: codeberg.org/${codeberg_repo}"

    cd "${WORK_DIR}/repo.git"

    # Replace origin with Codeberg remote
    git remote set-url origin "$push_url"

    if ! git push --mirror 2>&1; then
        log_error "Failed to push repository to Codeberg."
        log_error "Check that your CODEBERG_TOKEN has write access."
        exit 1
    fi

    log_success "Mirror push completed."
}

# ──────────────────────────────────────────────────────────────────────────────
# Main
# ──────────────────────────────────────────────────────────────────────────────

main() {
    local dry_run=false
    local github_repo=""
    local codeberg_repo=""

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)    usage ;;
            -v|--version) version ;;
            --dry-run)    dry_run=true; shift ;;
            -*)
                log_error "Unknown option: $1"
                echo "Use --help for usage information."
                exit 1
                ;;
            *)
                if [[ -z "$github_repo" ]]; then
                    github_repo="$1"
                elif [[ -z "$codeberg_repo" ]]; then
                    codeberg_repo="$1"
                else
                    log_error "Too many arguments."
                    echo "Use --help for usage information."
                    exit 1
                fi
                shift
                ;;
        esac
    done

    # Validate required argument
    if [[ -z "$github_repo" ]]; then
        log_error "Missing required argument: github_user/repo"
        echo "Use --help for usage information."
        exit 1
    fi

    # Default: use the same path on Codeberg
    [[ -z "$codeberg_repo" ]] && codeberg_repo="$github_repo"

    # Validate formats
    validate_repo_path "$github_repo" "GitHub repository"
    validate_repo_path "$codeberg_repo" "Codeberg repository"

    # Banner
    echo ""
    echo -e "${BOLD}╔══════════════════════════════════════════════════════════╗${RESET}"
    echo -e "${BOLD}║       GitHub → Codeberg Migration Tool  v${VERSION}        ║${RESET}"
    echo -e "${BOLD}╚══════════════════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${CYAN}Source:${RESET}      github.com/${github_repo}"
    echo -e "  ${CYAN}Destination:${RESET} codeberg.org/${codeberg_repo}"
    [[ "$dry_run" == true ]] && echo -e "  ${YELLOW}Mode:${RESET}        DRY RUN (no changes will be made)"
    echo ""

    # Pre-flight checks
    validate_dependencies
    load_env

    if [[ "$dry_run" == true ]]; then
        log_step "Dry run complete"
        log_success "All checks passed. Run without --dry-run to perform the migration."
        exit 0
    fi

    # Execute migration
    create_temp_dir
    clone_mirror "$github_repo"
    ensure_codeberg_repo "$codeberg_repo"
    push_mirror "$codeberg_repo"

    # Final summary
    echo ""
    echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════════════════════╗${RESET}"
    echo -e "${GREEN}${BOLD}║              ✅  Migration Completed!                    ║${RESET}"
    echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${CYAN}From:${RESET} https://github.com/${github_repo}"
    echo -e "  ${CYAN}To:${RESET}   https://codeberg.org/${codeberg_repo}"
    echo ""
}

main "$@"
