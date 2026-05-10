#!/usr/bin/env bash
# ============================================================================
# migrate.sh — GitHub → Codeberg Repository Migration Tool
# ============================================================================
# Automates the full mirror-clone + push workflow for migrating repositories
# from GitHub to Codeberg. Supports single repo, multiple repos, and batch
# file modes. Automatically preserves repository privacy settings.
#
# Usage:
#   ./migrate.sh <github_user/repo> [more repos...]
#   ./migrate.sh --file repos.txt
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
readonly VERSION="2.0.0"
readonly ENV_FILE="${SCRIPT_DIR}/.env"
readonly TMP_DIR_PREFIX="gh2cb_migrate_"

# ANSI color codes
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly CYAN='\033[0;36m'
readonly MAGENTA='\033[0;35m'
readonly BOLD='\033[1m'
readonly RESET='\033[0m'

# Migration counters
TOTAL_COUNT=0
SUCCESS_COUNT=0
FAIL_COUNT=0
# Per-repo working directory (managed per iteration)
WORK_DIR=""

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

log_progress() {
    local current="$1"
    local total="$2"
    local repo="$3"
    echo -e "\n${MAGENTA}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "${MAGENTA}${BOLD}  Processing ${current} of ${total}: ${repo}${RESET}"
    echo -e "${MAGENTA}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
}

# ──────────────────────────────────────────────────────────────────────────────
# Utility Functions
# ──────────────────────────────────────────────────────────────────────────────

# Print usage information and exit
usage() {
    cat <<EOF
${BOLD}${SCRIPT_NAME}${RESET} v${VERSION} — GitHub → Codeberg Migration Tool

${BOLD}Usage:${RESET}
  ./${SCRIPT_NAME} <github_user/repo> [more repos...]
  ./${SCRIPT_NAME} --file <repos.txt>

${BOLD}Arguments:${RESET}
  github_user/repo     Source repository on GitHub (e.g. octocat/hello-world)
                       Multiple repositories can be passed as separate arguments.

${BOLD}Options:${RESET}
  -h, --help           Show this help message
  -v, --version        Show version
  --dry-run            Simulate the migration without pushing
  --file <path>        Read repository list from a text file (one per line)

${BOLD}Batch File Format (repos.txt):${RESET}
  One repository per line in user/repo format.
  Lines starting with # are treated as comments and ignored.
  Empty lines are ignored.

${BOLD}Environment:${RESET}
  GITHUB_TOKEN         Personal access token for GitHub  (via .env or export)
  CODEBERG_TOKEN       Personal access token for Codeberg (via .env or export)

${BOLD}Privacy:${RESET}
  The script automatically queries the GitHub API to detect if a repository
  is private. If it is, the Codeberg repository will also be created as private.

${BOLD}Examples:${RESET}
  ./${SCRIPT_NAME} octocat/hello-world
  ./${SCRIPT_NAME} octocat/hello-world octocat/Spoon-Knife
  ./${SCRIPT_NAME} --file repos.txt
  ./${SCRIPT_NAME} --dry-run --file repos.txt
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
        return 1
    fi
}

# ──────────────────────────────────────────────────────────────────────────────
# Privacy Detection
# ──────────────────────────────────────────────────────────────────────────────

# Query GitHub API to check if a repository is private
# Returns: "true" or "false" via stdout
check_github_privacy() {
    local github_repo="$1"

    log_step "Checking repository privacy"
    log_info "Querying GitHub API for: ${github_repo}"

    local response_and_code
    response_and_code=$(curl -s -w "\n%{http_code}" \
        -H "Authorization: token ${GITHUB_TOKEN}" \
        -H "Accept: application/vnd.github.v3+json" \
        "https://api.github.com/repos/${github_repo}")

    local http_code
    http_code=$(echo "$response_and_code" | tail -1)
    local api_response
    api_response=$(echo "$response_and_code" | sed '$d')

    if [[ "$http_code" != "200" ]]; then
        if [[ "$http_code" == "401" ]]; then
            log_error "GitHub API returned 401. Check GITHUB_TOKEN has 'repo' scope."
        elif [[ "$http_code" == "403" ]]; then
            log_error "GitHub API returned 403. Rate limit may be exceeded."
        elif [[ "$http_code" == "404" ]]; then
            log_error "Repository '${github_repo}' not found on GitHub."
        else
            log_error "GitHub API returned HTTP ${http_code} for ${github_repo}."
        fi
        return 1
    fi

    if echo "$api_response" | grep -q '"private"[[:space:]]*:[[:space:]]*true'; then
        log_info "Repository is ${YELLOW}PRIVATE${RESET} on GitHub."
        log_info "Codeberg repository will be created as private."
        echo "true"
    elif echo "$api_response" | grep -q '"private"[[:space:]]*:[[:space:]]*false'; then
        log_info "Repository is ${GREEN}PUBLIC${RESET} on GitHub."
        echo "false"
    else
        log_error "Failed to parse privacy status from GitHub API response."
        return 1
    fi
}

# ──────────────────────────────────────────────────────────────────────────────
# Core Migration Functions
# ──────────────────────────────────────────────────────────────────────────────

# Create a per-repo temporary working directory
create_temp_dir() {
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${TMP_DIR_PREFIX}XXXXXX")" || {
        log_error "Failed to create temporary directory."
        return 1
    }
    log_info "Temporary directory: ${WORK_DIR}"
}

# Remove the per-repo temporary directory
cleanup_repo() {
    if [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" ]]; then
        rm -rf "$WORK_DIR"
        log_info "Temporary directory cleaned up."
    fi
    WORK_DIR=""
}

# Clone the GitHub repository using --mirror
clone_mirror() {
    local github_repo="$1"
    local clone_url="https://${GITHUB_TOKEN}@github.com/${github_repo}.git"

    log_step "Cloning mirror from GitHub"
    log_info "Repository: github.com/${github_repo}"

    local clone_output
    if ! clone_output=$(git clone --mirror "$clone_url" "${WORK_DIR}/repo.git" 2>&1); then
        clone_output="${clone_output//${GITHUB_TOKEN}/[REDACTED]}"
        log_error "Failed to clone repository from GitHub."
        log_error "Check that the repository exists and your GITHUB_TOKEN has read access."
        log_error "${clone_output}"
        return 1
    fi

    log_success "Mirror clone completed."
}

# Verify the Codeberg repository exists (or create it via API)
# Now accepts a privacy flag to match the GitHub source
ensure_codeberg_repo() {
    local codeberg_repo="$1"
    local is_private="${2:-false}"
    local repo_name="${codeberg_repo#*/}"

    log_step "Verifying Codeberg target"
    log_info "Target: codeberg.org/${codeberg_repo}"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" \
        -H "Authorization: token ${CODEBERG_TOKEN}" \
        "https://codeberg.org/api/v1/repos/${codeberg_repo}")

    if [[ "$http_code" == "200" ]]; then
        log_success "Repository already exists on Codeberg."
    elif [[ "$http_code" == "404" ]]; then
        log_warn "Repository not found on Codeberg. Creating it..."
        log_info "Privacy setting: $([ "$is_private" == "true" ] && echo "PRIVATE" || echo "PUBLIC")"

        local create_code
        create_code=$(curl -s -o /dev/null -w "%{http_code}" \
            -X POST \
            -H "Authorization: token ${CODEBERG_TOKEN}" \
            -H "Content-Type: application/json" \
            -d "{\"name\": \"${repo_name}\", \"private\": ${is_private}}" \
            "https://codeberg.org/api/v1/user/repos")

        if [[ "$create_code" == "201" ]]; then
            log_success "Repository created on Codeberg: ${codeberg_repo} (private=${is_private})"
        else
            log_error "Failed to create repository on Codeberg (HTTP ${create_code})."
            log_error "Please create it manually and try again."
            return 1
        fi
    else
        log_error "Unexpected response from Codeberg API (HTTP ${http_code})."
        return 1
    fi
}

# Push the mirrored repository to Codeberg
push_mirror() {
    local codeberg_repo="$1"
    local push_url="https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git"

    log_step "Pushing mirror to Codeberg"
    log_info "Destination: codeberg.org/${codeberg_repo}"

    pushd "${WORK_DIR}/repo.git" > /dev/null 2>&1 || {
        log_error "Failed to enter repository directory."
        return 1
    }

    git remote set-url origin "$push_url"

    local push_output
    if ! push_output=$(git push --mirror 2>&1); then
        push_output="${push_output//${CODEBERG_TOKEN}/[REDACTED]}"
        popd > /dev/null 2>&1
        log_error "Failed to push repository to Codeberg."
        log_error "Check that your CODEBERG_TOKEN has write access."
        log_error "${push_output}"
        return 1
    fi

    popd > /dev/null 2>&1
    log_success "Mirror push completed."
}

# ──────────────────────────────────────────────────────────────────────────────
# Single Repo Migration (used inside the loop)
# ──────────────────────────────────────────────────────────────────────────────

# Migrate a single repository. Returns 0 on success, 1 on failure.
# On failure, cleanup is performed and the error is logged but NOT fatal.
migrate_single_repo() {
    local github_repo="$1"
    local codeberg_repo="$2"
    local dry_run="$3"

    # Validate format
    if ! validate_repo_path "$github_repo" "GitHub repository"; then
        return 1
    fi
    if ! validate_repo_path "$codeberg_repo" "Codeberg repository"; then
        return 1
    fi

    # Check privacy on GitHub
    local is_private
    is_private=$(check_github_privacy "$github_repo") || return 1

    if [[ "$dry_run" == true ]]; then
        log_success "Dry-run: ${github_repo} → ${codeberg_repo} (private=${is_private}) — skipped."
        return 0
    fi

    # Create per-repo temp dir
    create_temp_dir || {
        cleanup_repo
        return 1
    }

    # Clone
    if ! clone_mirror "$github_repo"; then
        cleanup_repo
        return 1
    fi

    # Ensure target exists (with correct privacy)
    if ! ensure_codeberg_repo "$codeberg_repo" "$is_private"; then
        cleanup_repo
        return 1
    fi

    # Push
    if ! push_mirror "$codeberg_repo"; then
        cleanup_repo
        return 1
    fi

    # Cleanup temp dir for this repo
    cleanup_repo

    log_success "Migration completed: ${github_repo} → ${codeberg_repo}"
    return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Main
# ──────────────────────────────────────────────────────────────────────────────

main() {
    local dry_run=false
    local batch_file=""
    local -a repo_queue=()

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)    usage ;;
            -v|--version) version ;;
            --dry-run)    dry_run=true; shift ;;
            --file)
                if [[ -z "${2:-}" ]]; then
                    log_error "Missing file path after --file."
                    exit 1
                fi
                batch_file="$2"
                shift 2
                ;;
            -*)
                log_error "Unknown option: $1"
                echo "Use --help for usage information."
                exit 1
                ;;
            *)
                repo_queue+=("$1")
                shift
                ;;
        esac
    done

    # Load repos from batch file if provided
    if [[ -n "$batch_file" ]]; then
        if [[ ! -f "$batch_file" ]]; then
            log_error "Batch file not found: ${batch_file}"
            exit 1
        fi
        log_info "Reading batch file: ${batch_file}"
        while IFS= read -r line || [[ -n "$line" ]]; do
            # Trim whitespace
            line="$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            # Skip comments and empty lines
            [[ -z "$line" || "$line" =~ ^# ]] && continue
            repo_queue+=("$line")
        done < "$batch_file"
    fi

    # Validate we have at least one repo
    if [[ ${#repo_queue[@]} -eq 0 ]]; then
        log_error "No repositories specified."
        echo "Use --help for usage information."
        exit 1
    fi

    TOTAL_COUNT=${#repo_queue[@]}

    # Banner
    echo ""
    echo -e "${BOLD}╔══════════════════════════════════════════════════════════╗${RESET}"
    echo -e "${BOLD}║       GitHub → Codeberg Migration Tool  v${VERSION}        ║${RESET}"
    echo -e "${BOLD}╚══════════════════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${CYAN}Repositories:${RESET} ${TOTAL_COUNT}"
    [[ "$dry_run" == true ]] && echo -e "  ${YELLOW}Mode:${RESET}         DRY RUN (no changes will be made)"
    echo ""

    # Pre-flight checks
    validate_dependencies
    load_env

    # Process queue
    local current=0
    local failed_repos=()

    for repo_entry in "${repo_queue[@]}"; do
        current=$((current + 1))

        # Support "github_repo codeberg_repo" format (space-separated on one line)
        local github_repo codeberg_repo
        github_repo="$(echo "$repo_entry" | awk '{print $1}')"
        codeberg_repo="$(echo "$repo_entry" | awk '{print $2}')"
        [[ -z "$codeberg_repo" ]] && codeberg_repo="$github_repo"

        log_progress "$current" "$TOTAL_COUNT" "$github_repo"

        # Disable exit-on-error for individual repo migration
        set +e
        migrate_single_repo "$github_repo" "$codeberg_repo" "$dry_run"
        local result=$?
        set -e

        if [[ $result -eq 0 ]]; then
            SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
        else
            FAIL_COUNT=$((FAIL_COUNT + 1))
            failed_repos+=("$github_repo")
            log_error "Failed to migrate: ${github_repo} — skipping to next."
        fi
    done

    # ── Final Summary ──
    echo ""
    echo -e "${BOLD}╔══════════════════════════════════════════════════════════╗${RESET}"
    if [[ $FAIL_COUNT -eq 0 ]]; then
        echo -e "${GREEN}${BOLD}║              ✅  All Migrations Completed!               ║${RESET}"
    else
        echo -e "${YELLOW}${BOLD}║              ⚠️  Migration Finished with Errors          ║${RESET}"
    fi
    echo -e "${BOLD}╚══════════════════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${CYAN}Total:${RESET}      ${TOTAL_COUNT}"
    echo -e "  ${GREEN}Success:${RESET}    ${SUCCESS_COUNT}"
    echo -e "  ${RED}Failed:${RESET}     ${FAIL_COUNT}"
    echo ""

    if [[ ${#failed_repos[@]} -gt 0 ]]; then
        echo -e "  ${RED}Failed repositories:${RESET}"
        for fr in "${failed_repos[@]}"; do
            echo -e "    - ${fr}"
        done
        echo ""
    fi
}

main "$@"
