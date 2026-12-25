#!/usr/bin/env bash
# ============================================================================
# migrate.sh - GitHub to Codeberg Repository Migration Tool
# ============================================================================
# Automates mirroring Git branches and tags from GitHub to Codeberg.
# Supports single repo, multiple repos, and batch file modes while preserving
# repository privacy settings and keeping tokens out of URLs and arguments.
#
# Usage:
#   bash migrate.sh <github_user/repo> [more repos...]
#   bash migrate.sh --file repos.txt
#
# Dependencies: Bash 4+, Git 2.28+, curl 7.55+, Python 3.6+
# License: MIT
# ============================================================================

set +x
set -euo pipefail
umask 077

# Constants & Defaults
readonly SCRIPT_NAME="${0##*/}"
SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly CODEBERG_API="https://codeberg.org/api/v1"
readonly VERSION="2.0.0"
readonly ENV_FILE="${SCRIPT_DIR}/.env"
readonly TMP_DIR_PREFIX="gh2cb_migrate_"
readonly MAX_API_BYTES=10485760

CODEBERG_LOGIN=""
PYTHON=""
GH_BASIC_AUTH=""
CB_BASIC_AUTH=""
HTTP_CODE=""
API_BODY=""
WORK_DIR=""

# Colors (initialized per TTY in init_colors; honors NO_COLOR and TERM=dumb)
C_GREEN=""
C_YELLOW=""
C_BLUE=""
C_CYAN=""
C_BOLD=""
C_RESET=""
E_RED=""
E_YELLOW=""
E_RESET=""

# Migration counters
TOTAL_COUNT=0
SUCCESS_COUNT=0
FAIL_COUNT=0
DRY_CREATE_COUNT=0
DRY_MIRROR_COUNT=0

# Pre-validated queue
PARSED_SOURCES=()
PARSED_TARGETS=()

# ----------------------------------------------------------------------------
# Output & Formatting Helpers
# ----------------------------------------------------------------------------

init_colors() {
    if [[ -n "${NO_COLOR:-}" || "${TERM:-}" == "dumb" ]]; then
        return 0
    fi
    if [[ -t 1 ]]; then
        C_GREEN='\033[0;32m'
        C_YELLOW='\033[1;33m'
        C_BLUE='\033[0;34m'
        C_CYAN='\033[0;36m'
        C_BOLD='\033[1m'
        C_RESET='\033[0m'
    fi
    if [[ -t 2 ]]; then
        E_RED='\033[0;31m'
        E_YELLOW='\033[1;33m'
        E_RESET='\033[0m'
    fi
}

log_info() {
    printf '%b[INFO]%b  %s\n' "$C_BLUE" "$C_RESET" "$*"
}

log_success() {
    printf '%b[OK]%b    %s\n' "$C_GREEN" "$C_RESET" "$*"
}

log_warn() {
    printf '%b[WARN]%b  %s\n' "$E_YELLOW" "$E_RESET" "$*" >&2
}

log_error() {
    printf '%b[ERROR]%b %s\n' "$E_RED" "$E_RESET" "$*" >&2
}

log_step() {
    printf '\n%b==> %s%b\n' "${C_CYAN}${C_BOLD}" "$*" "$C_RESET"
}

log_progress() {
    local current="$1"
    local total="$2"
    local source="$3"
    local target="$4"
    local label="$source"
    if [[ "$source" != "$target" ]]; then
        label="${source} -> ${target}"
    fi
    printf '\n%b[%s/%s] %s%b\n' "$C_BOLD" "$current" "$total" "$label" "$C_RESET"
}

# Portable lowercasing (keeps script parseable on Bash 3.2 until version check).
to_lower() {
    LC_ALL=C tr '[:upper:]' '[:lower:]' <<< "$1"
}

# ----------------------------------------------------------------------------
# Help & Version
# ----------------------------------------------------------------------------

usage() {
    cat <<EOF
${SCRIPT_NAME} v${VERSION} - GitHub to Codeberg Migration Tool

Usage:
  bash ${SCRIPT_NAME} [options] <github_user/repo> [more repos...]
  bash ${SCRIPT_NAME} [options] --file <repos.txt>

Arguments:
  github_user/repo     Source repository on GitHub (e.g. octocat/hello-world).
                       Quote "source target" to rename on Codeberg.

Options:
  -h, --help           Show this help message
  -v, --version        Show version
  --dry-run            Check both APIs without cloning, creating or pushing
  --allow-existing     Allow overwriting and pruning refs on existing targets
  --file <path>        Read repository list from a text file (one per line)
  --                   Stop parsing options

Batch File Format (repos.txt):
  One source per line, optionally followed by a target owner/repo.
  Lines starting with # and empty lines are ignored. Inline comments are not
  supported.

Environment:
  GITHUB_TOKEN         Personal access token for GitHub (.env or export)
  CODEBERG_TOKEN       Personal access token for Codeberg (.env or export)
  NO_COLOR             Disable ANSI color output when non-empty
  TMPDIR               Override temporary clone directory (default: /tmp)

Privacy and Refs:
  New destinations inherit source privacy. Internal GitHub repositories are
  treated as private. Existing destinations keep their visibility, and pushing
  a private source to a public target is refused.

  Only refs/heads/* and refs/tags/* are pushed so GitHub hidden refs such as
  refs/pull/* do not break atomic pushes. Git LFS objects are not transferred;
  a warning is logged when LFS attributes are detected.

Exit Codes:
  0                    All entries succeeded (or passed dry run)
  1                    Configuration, validation, or migration error

Examples:
  bash ${SCRIPT_NAME} --dry-run octocat/hello-world
  bash ${SCRIPT_NAME} "octocat/hello-world myuser/hello-world"
  bash ${SCRIPT_NAME} --allow-existing "octocat/hello-world myuser/hello-world"
  bash ${SCRIPT_NAME} --file repos.txt
EOF
    exit 0
}

version() {
    printf '%s v%s\n' "$SCRIPT_NAME" "$VERSION"
    exit 0
}

# ----------------------------------------------------------------------------
# Dependency & Environment Validation
# ----------------------------------------------------------------------------

check_dependency() {
    local cmd="$1"
    if ! command -v "$cmd" &>/dev/null; then
        log_error "'${cmd}' is not installed or not in PATH."
        log_error "Please install '${cmd}' and try again."
        exit 1
    fi
    log_success "'${cmd}' found: $(command -v "$cmd")"
}

validate_dependencies() {
    log_step "Checking dependencies"
    check_dependency "git"
    check_dependency "curl"
    if [[ ! -r "$SCRIPT_DIR/lib/metadata.py" ]]; then
        log_error "Missing helper: lib/metadata.py"
        exit 1
    fi
    local candidate py_ver
    for candidate in python3 python; do
        if command -v "$candidate" &>/dev/null && \
            py_ver="$("$candidate" -I -c 'import json, sys; sys.exit(0 if sys.version_info >= (3, 6) else 1);' 2>/dev/null)"; then
            PYTHON="$candidate"
            py_ver="$("$PYTHON" -I -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null || true)"
            log_success "'${PYTHON}' found: $(command -v "$PYTHON") (${py_ver})"
            return 0
        fi
    done
    log_error "Python 3.6 or newer is required for JSON validation."
    exit 1
}

warn_env_permissions() {
    case "$(uname -s 2>/dev/null || true)" in
        MINGW*|MSYS*|CYGWIN*) return 0 ;;
    esac
    local mode=""
    if mode="$(stat -c '%a' "$ENV_FILE" 2>/dev/null)"; then
        :
    elif mode="$(stat -f '%Lp' "$ENV_FILE" 2>/dev/null)"; then
        :
    else
        return 0
    fi
    if [[ "$mode" =~ ^[0-7]{3,4}$ ]]; then
        local group_other="${mode: -2}"
        if [[ "$group_other" != "00" ]]; then
            log_warn ".env is accessible by group/others (mode ${mode}). Run: chmod 600 .env"
        fi
    fi
}

# Read only the two documented keys. Exported non-empty values take precedence;
# within .env, the last occurrence wins.
load_env() {
    local env_gh="${GITHUB_TOKEN:-}"
    local env_cb="${CODEBERG_TOKEN:-}"
    local file_gh="" file_cb="" line key value trimmed

    if [[ -L "$ENV_FILE" ]]; then
        log_error "Refusing to read symlinked .env file."
        exit 1
    fi
    if [[ -f "$ENV_FILE" ]]; then
        warn_env_permissions
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
            [[ "$line" == *=* ]] || continue
            key="${line%%=*}"
            value="${line#*=}"
            # Trim leading/trailing horizontal whitespace around key and optional export prefix.
            trimmed="${key#"${key%%[![:space:]]*}"}"
            trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
            if [[ "$trimmed" == export[[:space:]]* ]]; then
                trimmed="${trimmed#export}"
                trimmed="${trimmed#"${trimmed%%[![:space:]]*}"}"
            fi
            key="$trimmed"
            value="${value#"${value%%[![:space:]]*}"}"
            if (( ${#value} >= 2 )); then
                case "$value" in
                    \"*\") value="${value:1:${#value}-2}" ;;
                    \'*\') value="${value:1:${#value}-2}" ;;
                esac
            fi
            case "$key" in
                GITHUB_TOKEN) file_gh="$value" ;;
                CODEBERG_TOKEN) file_cb="$value" ;;
            esac
        done < "$ENV_FILE"
    fi

    GITHUB_TOKEN="${env_gh:-$file_gh}"
    CODEBERG_TOKEN="${env_cb:-$file_cb}"

    local name
    for name in GITHUB_TOKEN CODEBERG_TOKEN; do
        value="${!name:-}"
        if [[ -z "$value" || "$value" == *[[:space:]]* || "$value" == *[[:cntrl:]]* || "$value" == *your_*_token_here ]]; then
            log_error "Set a valid $name in .env or the environment."
            exit 1
        fi
    done
    export -n GITHUB_TOKEN CODEBERG_TOKEN
}

validate_repo_path() {
    local repo="$1" label="$2" owner name
    local LC_ALL=C
    if [[ "$repo" == *.git ]]; then
        log_error "Invalid $label path '$repo'. Omit the trailing .git suffix."
        return 1
    fi
    if [[ ! "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ||
          "$repo" =~ (^|/)\.{1,2}(/|$) ||
          "$repo" == *..* ]]; then
        log_error "Invalid $label path '$repo'. Expected owner/repo."
        return 1
    fi
    owner="${repo%%/*}"
    name="${repo#*/}"
    if [[ "$owner" == -* || "$name" == -* ]]; then
        log_error "Invalid $label path '$repo'. Names cannot start with '-'."
        return 1
    fi
}

prevalidate_queue() {
    local -a raw_entries=("$@")
    local entry github_repo codeberg_repo extra key
    local seen_targets=$'\n'
    local errors=0

    PARSED_SOURCES=()
    PARSED_TARGETS=()

    for entry in "${raw_entries[@]}"; do
        github_repo=""
        codeberg_repo=""
        extra=""
        if ! read -r github_repo codeberg_repo extra <<< "$entry"; then
            github_repo=""
        fi
        if [[ -z "$github_repo" || -n "$extra" || "$entry" == *$'\n'* ]]; then
            log_error "Invalid entry '${entry}'. Expected 'owner/repo' or 'source target'."
            errors=$((errors + 1))
            continue
        fi
        codeberg_repo="${codeberg_repo:-$github_repo}"
        if ! validate_repo_path "$github_repo" GitHub || \
            ! validate_repo_path "$codeberg_repo" Codeberg; then
            errors=$((errors + 1))
            continue
        fi
        key="$(to_lower "$codeberg_repo")"
        if [[ "$seen_targets" == *$'\n'"${key}"$'\n'* ]]; then
            log_error "Duplicate destination '${codeberg_repo}' in queue."
            errors=$((errors + 1))
            continue
        fi
        seen_targets+="${key}"$'\n'
        PARSED_SOURCES+=("$github_repo")
        PARSED_TARGETS+=("$codeberg_repo")
    done

    if (( errors > 0 )); then
        log_error "Pre-validation failed with ${errors} error(s). No API calls were made."
        return 1
    fi
}

# ----------------------------------------------------------------------------
# API & Metadata Helpers
# ----------------------------------------------------------------------------

describe_http_error() {
    local service="$1" code="$2" action="${3:-lookup}"
    case "$code" in
        301|302|307|308)
            printf 'Repository may have been renamed or moved (redirects are not followed).' ;;
        401)
            printf 'Check that your %s token is valid and not expired.' "$service" ;;
        403)
            if [[ "$action" == create ]]; then
                printf 'Check that your %s token has write:user and write:repository.' "$service"
            else
                printf 'Check token permissions, SSO authorization, or API rate limits.'
            fi ;;
        404)
            printf 'Check spelling and whether your %s token can read private repositories.' "$service" ;;
        409)
            if [[ "$action" == create ]]; then
                printf 'A repository with this name already exists.'
            else
                printf 'The request conflicts with the current repository state.'
            fi ;;
        413)
            printf '%s refused the request because a size or quota limit was exceeded.' "$service" ;;
        422)
            if [[ "$action" == create ]]; then
                printf 'Repository name may be invalid or reserved.'
            else
                printf 'The provider rejected the request parameters.'
            fi ;;
        429)
            printf 'Rate limit reached; wait and retry later.' ;;
        5[0-9][0-9])
            printf '%s returned a server error; retry later.' "$service" ;;
        *)
            printf 'Unexpected HTTP response from %s.' "$service" ;;
    esac
}

# Keep headers out of process arguments. Never print untrusted response bodies.
api_request() {
    local token="$1" response
    shift
    if ! response=$(printf 'Authorization: token %s\n' "$token" |
        curl -q -sS --proto '=https' --connect-timeout 10 --max-time 60 \
            --max-filesize "$MAX_API_BYTES" -H @- -w '\n%{http_code}' "$@"); then
        log_error "API request failed."
        return 1
    fi
    if [[ "$response" != *$'\n'* ]]; then
        log_error "API request returned an unexpected response format."
        return 1
    fi
    HTTP_CODE="${response##*$'\n'}"
    API_BODY="${response%$'\n'*}"
    if [[ ! "$HTTP_CODE" =~ ^[0-9]{3}$ ]]; then
        log_error "API request returned an invalid HTTP status."
        return 1
    fi
}

metadata() {
    "$PYTHON" -I "$SCRIPT_DIR/lib/metadata.py" "$@" <<< "$API_BODY"
}

metadata_arg() {
    "$PYTHON" -I "$SCRIPT_DIR/lib/metadata.py" "$@" </dev/null
}

compute_basic_auth() {
    local user="$1" token="$2"
    printf '%s:%s' "$user" "$token" | "$PYTHON" -I "$SCRIPT_DIR/lib/metadata.py" basic_auth
}

load_codeberg_login() {
    [[ -z "$CODEBERG_LOGIN" ]] || return 0
    api_request "$CODEBERG_TOKEN" "$CODEBERG_API/user" || return 1
    if [[ "$HTTP_CODE" != 200 ]]; then
        log_error "Codeberg account lookup failed (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE")"
        return 1
    fi
    CODEBERG_LOGIN=$(metadata login "") || return 1
    if [[ -n "$PYTHON" && -n "$CODEBERG_TOKEN" ]]; then
        CB_BASIC_AUTH="$(compute_basic_auth "$CODEBERG_LOGIN" "$CODEBERG_TOKEN" 2>/dev/null || true)"
    fi
}

check_github_source() {
    api_request "$GITHUB_TOKEN" "https://api.github.com/repos/$1" || return 1
    if [[ "$HTTP_CODE" != 200 ]]; then
        log_error "GitHub lookup failed for $1 (HTTP $HTTP_CODE). $(describe_http_error GitHub "$HTTP_CODE")"
        return 1
    fi
    metadata source_info "$1"
}

# ----------------------------------------------------------------------------
# Git Transport & Safety Helpers
# ----------------------------------------------------------------------------

# Git asks for credentials only over HTTPS on the expected host.
authenticated_git() {
    local host="$1" username="$2" token="$3"
    shift 3
    # Git's helper shell expands its own arguments and environment.
    # shellcheck disable=SC2016
    env -u GIT_TRACE -u GIT_TRACE_CURL -u GIT_TRACE_CURL_NO_DATA \
        -u GIT_TRACE_PACKET -u GIT_TRACE_PERFORMANCE -u GIT_TRACE_SETUP \
        -u GIT_CURL_VERBOSE -u GIT_ASKPASS -u SSH_ASKPASS \
        -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS \
        GIT_ALLOW_PROTOCOL="${GIT_ALLOW_PROTOCOL:-https}" \
        GIT_TERMINAL_PROMPT=0 \
        MIRROR_HOST="$host" MIRROR_USER="$username" MIRROR_TOKEN="$token" \
        git -c core.askPass= -c http.followRedirects=false \
            -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 \
            -c credential.helper= -c credential.helper='!f() {
            test "$1" = get || return 0
            protocol=""
            host=""
            while IFS="=" read -r key value && test -n "$key"; do
                case "$key" in
                    protocol) protocol=$value ;;
                    host) host=$value ;;
                esac
            done
            test "$protocol" = https && test "$host" = "$MIRROR_HOST" || exit 1
            printf "username=%s\npassword=%s\n" "$MIRROR_USER" "$MIRROR_TOKEN"
        }; f' "$@"
}

# Keep Git diagnostics useful while filtering accidental credential echoes.
git_transfer() {
    local line
    authenticated_git "$@" 2>&1 | while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "${GH_BASIC_AUTH:-}" ]] && line="${line//"$GH_BASIC_AUTH"/[REDACTED]}"
        [[ -n "${CB_BASIC_AUTH:-}" ]] && line="${line//"$CB_BASIC_AUTH"/[REDACTED]}"
        [[ -n "${GITHUB_TOKEN:-}" ]] && line="${line//"$GITHUB_TOKEN"/[REDACTED]}"
        [[ -n "${CODEBERG_TOKEN:-}" ]] && line="${line//"$CODEBERG_TOKEN"/[REDACTED]}"
        printf '%s\n' "$line" >&2
    done
}

check_lfs_warning() {
    local repo_dir="$1" ref
    while IFS= read -r ref; do
        [[ -n "$ref" ]] || continue
        if git -C "$repo_dir" grep -q 'filter=lfs' "$ref" -- ':(glob)**/.gitattributes' 2>/dev/null; then
            log_warn "Git LFS attributes detected (.gitattributes). LFS objects are NOT transferred by this tool."
            return 0
        fi
    done < <(git -C "$repo_dir" for-each-ref --format='%(refname)' refs/heads 2>/dev/null || true)
}

cleanup_repo() {
    if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
        chmod -R u+w -- "$WORK_DIR" 2>/dev/null || true
        rm -rf -- "$WORK_DIR" || return 1
    fi
    WORK_DIR=""
}

check_target_visibility() {
    local target="$1" private="$2" info actual branch
    info=$(metadata target_info "$target") || return 1
    IFS=$'\t' read -r actual branch <<< "$info"
    if [[ "$private" == true && "$actual" != true ]]; then
        log_error "Refusing to push a private source to a public repository."
        return 1
    fi
    TARGET_DEFAULT_BRANCH="$branch"
}

create_target() {
    local target="$1" private="$2" payload actual
    [[ "$private" == true || "$private" == false ]] || return 1
    payload=$(metadata_arg create_payload "${target#*/}" "$private") || return 1
    api_request "$CODEBERG_TOKEN" -H 'Content-Type: application/json' \
        -d "$payload" "$CODEBERG_API/user/repos" || return 1
    if [[ "$HTTP_CODE" != 201 ]]; then
        log_error "Codeberg creation failed for $target (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE" create)"
        return 1
    fi
    CREATED_TARGET=true
    actual=$(metadata target "$target") || return 1
    if [[ "$actual" != "$private" ]]; then
        log_error "Unexpected visibility after creating $target. Push canceled; inspect the repository before retrying."
        return 1
    fi
}

set_default_branch() {
    local target="$1" branch="$2" payload
    payload=$(metadata_arg branch_payload "$branch") || return 1
    if ! api_request "$CODEBERG_TOKEN" -X PATCH -H 'Content-Type: application/json' \
        -d "$payload" "$CODEBERG_API/repos/$target"; then
        log_warn "Could not update default branch on $target to '$branch'."
        return 0
    fi
    if [[ "$HTTP_CODE" != 200 ]]; then
        log_warn "Could not update default branch on $target to '$branch' (HTTP $HTTP_CODE)."
        return 0
    fi
    log_info "Default branch set to '$branch' on $target."
}

# ----------------------------------------------------------------------------
# Core Migration Flow
# ----------------------------------------------------------------------------

migrate_single_repo() {
    local source="$1" target="$2" dry_run="$3" allow_existing="$4"
    local info private src_default_branch owner="${2%%/*}" create=false
    local tmp_base ref_count=0
    TARGET_DEFAULT_BRANCH=""
    CREATED_TARGET=false

    validate_repo_path "$source" GitHub || return 1
    validate_repo_path "$target" Codeberg || return 1
    info=$(check_github_source "$source") || return 1
    IFS=$'\t' read -r private src_default_branch <<< "$info"
    log_info "Source private=${private}, default_branch=${src_default_branch:-unknown}. Target: ${target}"
    load_codeberg_login || return 1

    # Reject disallowed targets before transferring the repository.
    api_request "$CODEBERG_TOKEN" "$CODEBERG_API/repos/$target" || return 1
    case "$HTTP_CODE" in
        200)
            check_target_visibility "$target" "$private" || return 1
            log_warn "Updating existing target $target can overwrite or delete branches and tags."
            if [[ "$allow_existing" != true ]]; then
                log_error "Review the target and pass --allow-existing to authorize updating it."
                return 1
            fi
            ;;
        404)
            if [[ "$(to_lower "$owner")" != "$(to_lower "$CODEBERG_LOGIN")" ]]; then
                log_error "Can only create repositories under $CODEBERG_LOGIN. Check the target owner."
                return 1
            fi
            create=true
            ;;
        *)
            log_error "Codeberg lookup failed for $target (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE")"
            return 1
            ;;
    esac

    if [[ "$dry_run" == true ]]; then
        if [[ "$create" == true ]]; then
            DRY_CREATE_COUNT=$((DRY_CREATE_COUNT + 1))
        else
            DRY_MIRROR_COUNT=$((DRY_MIRROR_COUNT + 1))
        fi
        log_success "Dry-run: $source -> $target (private=$private, create=$create, default_branch=${src_default_branch:-unknown}). No writes."
        return 0
    fi

    tmp_base="${TMPDIR:-/tmp}"
    tmp_base="${tmp_base%/}"
    WORK_DIR=$(mktemp -d "${tmp_base}/${TMP_DIR_PREFIX}XXXXXX") || return 1
    if ! git_transfer github.com x-access-token "$GITHUB_TOKEN" \
        clone --mirror "https://github.com/$source.git" "$WORK_DIR/repo.git"; then
        log_error "GitHub mirror clone failed for $source."
        return 1
    fi

    ref_count=$(git -C "$WORK_DIR/repo.git" for-each-ref refs/heads refs/tags | wc -l)
    ref_count="${ref_count//[[:space:]]/}"
    [[ "$ref_count" =~ ^[0-9]+$ ]] || ref_count=0

    if (( ref_count == 0 )) && [[ "$create" == false ]]; then
        log_error "Source $source has no branches or tags. Refusing to prune existing target $target."
        return 1
    fi
    if (( ref_count > 0 )); then
        check_lfs_warning "$WORK_DIR/repo.git"
    fi

    if [[ "$create" == true ]]; then
        create_target "$target" "$private" || return 1
    else
        # A long clone can leave the preflight visibility check stale.
        api_request "$CODEBERG_TOKEN" "$CODEBERG_API/repos/$target" || return 1
        if [[ "$HTTP_CODE" != 200 ]]; then
            log_error "Cannot recheck Codeberg target $target (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE")"
            return 1
        fi
        check_target_visibility "$target" "$private" || return 1
    fi

    if (( ref_count == 0 )) && [[ "$create" == true ]]; then
        log_info "Source repository has no branches or tags; created empty destination $target (private=$private)."
        log_success "Migration completed: $source -> $target"
        return 0
    fi

    # Push explicit branch/tag namespaces so GitHub hidden refs (e.g. refs/pull/*)
    # do not abort atomic pushes or delete Codeberg's own hidden refs.
    if ! git_transfer codeberg.org "$CODEBERG_LOGIN" "$CODEBERG_TOKEN" \
        -C "$WORK_DIR/repo.git" push --prune --atomic "https://codeberg.org/$target.git" \
        '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'; then
        if [[ "$CREATED_TARGET" == true ]]; then
            log_error "Repository $target was created on Codeberg (private=$private), but the push failed. Inspect it before retrying; a retry requires --allow-existing."
        else
            log_error "Codeberg push failed for $target. Check the destination before retrying."
        fi
        return 1
    fi

    if [[ "$create" == true ]] && [[ -n "$src_default_branch" ]]; then
        if git -C "$WORK_DIR/repo.git" show-ref --verify --quiet "refs/heads/$src_default_branch"; then
            set_default_branch "$target" "$src_default_branch"
        fi
    elif [[ "$create" == false && -n "$src_default_branch" && -n "$TARGET_DEFAULT_BRANCH" && "$src_default_branch" != "$TARGET_DEFAULT_BRANCH" ]]; then
        log_warn "Default branch differs: source='$src_default_branch', target='$TARGET_DEFAULT_BRANCH'. Update it in Codeberg if needed."
    fi

    log_success "Migration completed: $source -> $target"
}

# ----------------------------------------------------------------------------
# Main Entrypoint
# ----------------------------------------------------------------------------

main() {
    init_colors
    if (( BASH_VERSINFO[0] < 4 )); then
        log_error "Bash 4 or newer is required."
        exit 1
    fi
    local dry_run=false allow_existing=false
    trap cleanup_repo EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    local batch_file=""
    local -a repo_queue=()

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)        usage ;;
            -v|--version)     version ;;
            --dry-run)        dry_run=true; shift ;;
            --allow-existing) allow_existing=true; shift ;;
            --file)
                if [[ -n "$batch_file" ]]; then
                    log_error "Specify --file only once."
                    exit 1
                fi
                if [[ -z "${2:-}" ]]; then
                    log_error "Missing file path after --file."
                    exit 1
                fi
                batch_file="$2"
                shift 2
                ;;
            --)
                shift
                while [[ $# -gt 0 ]]; do
                    repo_queue+=("$1")
                    shift
                done
                ;;
            -*)
                log_error "Unknown option: $1"
                printf 'Use --help for usage information.\n' >&2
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
        if [[ ! -f "$batch_file" || ! -r "$batch_file" ]]; then
            log_error "Batch file not found or unreadable: ${batch_file}"
            exit 1
        fi
        log_info "Reading batch file: ${batch_file}"
        local line
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
            repo_queue+=("$line")
        done < "$batch_file"
    fi

    if [[ ${#repo_queue[@]} -eq 0 ]]; then
        log_error "No repositories specified."
        printf 'Use --help for usage information.\n' >&2
        exit 1
    fi

    TOTAL_COUNT=${#repo_queue[@]}

    printf '\n%bGitHub to Codeberg Migration Tool v%s%b\n' "$C_BOLD" "$VERSION" "$C_RESET"
    printf '  Repositories: %s\n' "$TOTAL_COUNT"
    [[ "$dry_run" == true ]] && printf '  Mode:         DRY RUN (no changes will be made)\n'
    [[ "$allow_existing" == true ]] && printf '  Existing:     ALLOWED (branches/tags may be overwritten or pruned)\n'

    # Fail fast on malformed entries or duplicate targets before any API calls.
    prevalidate_queue "${repo_queue[@]}" || exit 1
    validate_dependencies
    load_env
    GH_BASIC_AUTH="$(compute_basic_auth x-access-token "$GITHUB_TOKEN" 2>/dev/null || true)"

    local idx current=0 github_repo codeberg_repo result
    local -a failed_repos=()

    for idx in "${!PARSED_SOURCES[@]}"; do
        current=$((idx + 1))
        github_repo="${PARSED_SOURCES[$idx]}"
        codeberg_repo="${PARSED_TARGETS[$idx]}"
        result=0

        log_progress "$current" "$TOTAL_COUNT" "$github_repo" "$codeberg_repo"
        migrate_single_repo "$github_repo" "$codeberg_repo" "$dry_run" "$allow_existing" || result=1
        if ! cleanup_repo; then
            log_warn "Could not remove temporary directory: ${WORK_DIR}"
            WORK_DIR=""
        fi

        if [[ $result -eq 0 ]]; then
            SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
        else
            FAIL_COUNT=$((FAIL_COUNT + 1))
            if [[ "$github_repo" != "$codeberg_repo" ]]; then
                failed_repos+=("${github_repo} -> ${codeberg_repo}")
            else
                failed_repos+=("$github_repo")
            fi
            if (( current < TOTAL_COUNT )); then
                log_error "Failed: ${github_repo} - continuing with next entry."
            else
                log_error "Failed: ${github_repo}"
            fi
        fi
    done

    printf '\n'
    if [[ "$dry_run" == true ]]; then
        if [[ $FAIL_COUNT -eq 0 ]]; then
            printf '%bDry Run Completed%b (no changes made)\n' "${C_GREEN}${C_BOLD}" "$C_RESET"
        else
            printf '%bDry Run Finished with Errors%b (no changes made)\n' "${C_YELLOW}${C_BOLD}" "$C_RESET"
        fi
        printf '  Total:        %s\n' "$TOTAL_COUNT"
        printf '  Would create: %s\n' "$DRY_CREATE_COUNT"
        printf '  Would update: %s\n' "$DRY_MIRROR_COUNT"
        printf '  Failed:       %s\n' "$FAIL_COUNT"
    else
        if [[ $FAIL_COUNT -eq 0 ]]; then
            printf '%bAll Migrations Completed%b\n' "${C_GREEN}${C_BOLD}" "$C_RESET"
        else
            printf '%bMigration Finished with Errors%b\n' "${C_YELLOW}${C_BOLD}" "$C_RESET"
        fi
        printf '  Total:   %s\n' "$TOTAL_COUNT"
        printf '  Success: %s\n' "$SUCCESS_COUNT"
        printf '  Failed:  %s\n' "$FAIL_COUNT"
    fi

    if [[ ${#failed_repos[@]} -gt 0 ]]; then
        printf '\n  Failed entries:\n'
        local fr
        for fr in "${failed_repos[@]}"; do
            printf '    - %s\n' "$fr"
        done
        printf '\n'
        return 1
    fi
    printf '\n'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
