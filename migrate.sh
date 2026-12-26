#!/usr/bin/env bash
# ============================================================================
# migrate.sh - GitHub to Codeberg Repository Migration Tool
# ============================================================================
# Automates mirroring Git branches and tags from GitHub to Codeberg.
# Supports single repo, multiple repos, and batch file modes while preserving
# repository privacy settings and keeping tokens out of URLs and arguments.
#
# Usage:
#   bash migrate.sh --check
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
TARGET_DEFAULT_BRANCH=""
CREATED_TARGET=false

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
CREATE_COUNT=0
UPDATE_COUNT=0
INCOMPLETE_COUNT=0
SKIPPED_COUNT=0
FAIL_COUNT=0
DRY_CREATE_COUNT=0
DRY_MIRROR_COUNT=0
WARNINGS_SUMMARY=()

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

record_warning() {
    log_warn "$1"
    WARNINGS_SUMMARY+=("$1")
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
  bash ${SCRIPT_NAME} --interactive [--dry-run]
  bash ${SCRIPT_NAME} --pick [--dry-run]
  bash ${SCRIPT_NAME} --check
  bash ${SCRIPT_NAME} [options] <github_user/repo> [more repos...]
  bash ${SCRIPT_NAME} [options] --file <repos.txt>

Arguments:
  github_user/repo     Source repository on GitHub (owner/repo or an anchored
                       https://github.com/owner/repo[.git] URL).
                       Quote "source target" to rename on Codeberg; target may
                       also use https://codeberg.org/owner/repo[.git].

Options:
  -h, --help           Show this help message
  -v, --version        Show version
  --pick               Choose GitHub repositories from a numbered list.
                       Existing targets are skipped
  --tui                Like --pick, with arrow keys where the terminal allows
  --retry-file PATH    Save failed pairs to a new private file for review
  -i, --interactive    Guide one migration and confirm before writing
  --check              Verify dependencies and that both API tokens are accepted
                       (no repo needed; does not test token scopes)
  --dry-run            Check both APIs without cloning, creating or pushing
  --allow-existing     Allow overwriting and pruning refs on existing targets
  --skip-existing      Skip destinations that already exist on Codeberg
  --file <path>        Read repository list from a text file (one per line)
  --                   Stop parsing options

Batch File Format (repos.txt):
  One source per line, optionally followed by a target owner/repo (or
  "source -> target"). Lines starting with # and empty lines are ignored.
  Inline comments prefixed by whitespace (" # ...") are also ignored.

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
  0                    All entries succeeded (or passed check / dry run)
  1                    Configuration, validation, or migration error

Examples:
  bash ${SCRIPT_NAME} --check
  bash ${SCRIPT_NAME} --dry-run octocat/hello-world
  bash ${SCRIPT_NAME} "octocat/hello-world myuser/hello-world"
  bash ${SCRIPT_NAME} --allow-existing "octocat/hello-world myuser/hello-world"
  bash ${SCRIPT_NAME} --skip-existing --file repos.txt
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
            py_ver="$("$candidate" -I -c 'import json, sys; sys.exit(1) if sys.version_info < (3, 6) else print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null)"; then
            PYTHON="$candidate"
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
    if [[ "$mode" =~ ^[0-7]{1,4}$ ]] && (( (8#$mode & 077) != 0 )); then
        log_warn ".env is accessible by group/others (mode ${mode}). Run: chmod 600 .env"
    fi
}

# Read only the two documented keys. Exported non-empty values take precedence;
# within .env, the last occurrence wins.
load_env() {
    local LC_ALL=C
    local env_gh="${GITHUB_TOKEN:-}"
    local env_cb="${CODEBERG_TOKEN:-}"
    local file_gh="" file_cb="" line key value trimmed first=true

    if [[ -L "$ENV_FILE" ]]; then
        log_error "Refusing to read symlinked .env file."
        exit 1
    fi
    if [[ -f "$ENV_FILE" ]]; then
        warn_env_permissions
        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$first" == true ]]; then
                line="${line#$'\xef\xbb\xbf'}"
                first=false
            fi
            line="${line%$'\r'}"
            [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
            [[ "$line" == *=* ]] || continue
            key="${line%%=*}"
            value="${line#*=}"
            # Trim horizontal whitespace around key and optional export prefix.
            trimmed="${key#"${key%%[![:space:]]*}"}"
            trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
            if [[ "$trimmed" == export[[:space:]]* ]]; then
                trimmed="${trimmed#export}"
                trimmed="${trimmed#"${trimmed%%[![:space:]]*}"}"
            fi
            key="$trimmed"
            # Trim outer horizontal whitespace around value before quote checks.
            value="${value#"${value%%[![:space:]]*}"}"
            value="${value%"${value##*[![:space:]]}"}"
            case "$key" in
                GITHUB_TOKEN|CODEBERG_TOKEN)
                    if [[ "$value" == \"* || "$value" == \'* ]]; then
                        local q="${value:0:1}"
                        if (( ${#value} < 2 )) || [[ "${value: -1}" != "$q" ]]; then
                            log_error "Malformed quoted value for ${key} in .env."
                            exit 1
                        fi
                        value="${value:1:${#value}-2}"
                        if [[ "$value" == *"$q"* ]]; then
                            log_error "Unexpected quote character inside ${key} in .env."
                            exit 1
                        fi
                    fi
                    if [[ "$key" == GITHUB_TOKEN ]]; then
                        file_gh="$value"
                    else
                        file_cb="$value"
                    fi
                    ;;
            esac
        done < "$ENV_FILE"
    fi

    GITHUB_TOKEN="${env_gh:-$file_gh}"
    CODEBERG_TOKEN="${env_cb:-$file_cb}"

    local name reason
    for name in GITHUB_TOKEN CODEBERG_TOKEN; do
        value="${!name:-}"
        reason=""
        if [[ -z "$value" ]]; then
            reason="is empty or missing"
        elif [[ "$value" == *your_*_token_here ]]; then
            reason="still uses a placeholder value"
        elif [[ "$value" == *[[:space:]]* ]]; then
            reason="contains whitespace"
        elif [[ -n "$(printf '%s' "$value" | LC_ALL=C tr -d '\041-\176')" ]]; then
            reason="contains control or non-ASCII characters"
        fi
        if [[ -n "$reason" ]]; then
            log_error "${name} ${reason}. Run 'bash init.sh' and configure .env or export ${name}."
            exit 1
        fi
    done
    export -n GITHUB_TOKEN CODEBERG_TOKEN
}

# Normalize an anchored HTTPS URL for the matching service to owner/repo.
# Rejects non-HTTPS, userinfo, queries, fragments, ports, and foreign hosts.
normalize_repo_ref() {
    local raw="$1" service="$2" prefix ref lower
    if [[ "$service" == GitHub ]]; then
        prefix="https://github.com/"
    else
        prefix="https://codeberg.org/"
    fi
    ref="$raw"
    lower="$(to_lower "$ref")"
    if [[ "$lower" == "${prefix}"* ]]; then
        ref="${ref:${#prefix}}"
        ref="${ref%/}"
        lower="$(to_lower "$ref")"
        if [[ "$lower" == *.git ]]; then
            ref="${ref:0:${#ref}-4}"
        fi
    fi
    printf '%s' "$ref"
}

validate_repo_path() {
    local repo="$1" label="$2" owner name lower
    local LC_ALL=C
    lower="$(to_lower "$repo")"
    if [[ "$lower" == *.git ]]; then
        log_error "Invalid $label path '$repo'. Omit the trailing .git suffix (or pass the full https:// URL)."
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
    local -a raw_labels=()
    local count="${#raw_entries[@]}"
    local idx raw entry label github_repo codeberg_repo arrow extra key
    local -A seen_targets=()
    local errors=0

    # Caller sets QUEUE_LABELS in parallel when available.
    if (( ${#QUEUE_LABELS[@]} == count )); then
        raw_labels=("${QUEUE_LABELS[@]}")
    fi

    PARSED_SOURCES=()
    PARSED_TARGETS=()

    for idx in "${!raw_entries[@]}"; do
        raw="${raw_entries[$idx]}"
        label="${raw_labels[$idx]:-arg $((idx + 1))}"
        entry="$raw"
        # Strip inline comments prefixed by whitespace (GitHub/Codeberg names never contain #).
        if [[ "$entry" =~ ^([^#]*)[[:space:]]+#.*$ ]]; then
            entry="${BASH_REMATCH[1]}"
        fi
        github_repo=""
        codeberg_repo=""
        arrow=""
        extra=""
        if ! IFS=$' \t\n' read -r github_repo codeberg_repo arrow extra <<< "$entry"; then
            github_repo=""
        fi
        # Allow optional "source -> target" form.
        if [[ "$codeberg_repo" == "->" && -n "$arrow" ]]; then
            codeberg_repo="$arrow"
            arrow="$extra"
            extra=""
        fi
        if [[ -z "$github_repo" || -n "$arrow" || -n "$extra" || "$raw" == *$'\n'* ]]; then
            log_error "Invalid entry (${label}): '${raw}'. Expected 'owner/repo' or 'source target'."
            errors=$((errors + 1))
            continue
        fi
        github_repo="$(normalize_repo_ref "$github_repo" GitHub)"
        codeberg_repo="${codeberg_repo:-$github_repo}"
        codeberg_repo="$(normalize_repo_ref "$codeberg_repo" Codeberg)"
        if ! validate_repo_path "$github_repo" GitHub || \
            ! validate_repo_path "$codeberg_repo" Codeberg; then
            errors=$((errors + 1))
            continue
        fi
        key="$(to_lower "$codeberg_repo")"
        if [[ -n "${seen_targets[$key]:-}" ]]; then
            log_error "Duplicate destination '${codeberg_repo}' (${label})."
            errors=$((errors + 1))
            continue
        fi
        seen_targets["$key"]=1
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
    local scopes url
    if [[ "$service" == GitHub ]]; then
        scopes="fine-grained read-only Contents+Metadata (or classic public_repo/repo)"
        url="https://github.com/settings/tokens"
    else
        scopes="write:user + write:repository"
        url="https://codeberg.org/user/settings/applications"
    fi
    case "$code" in
        301|302|307|308)
            if [[ "$action" == account ]]; then
                printf 'Unexpected redirect from %s (redirects are not followed).' "$service"
            else
                printf 'Repository may have been renamed or moved (redirects are not followed).'
            fi ;;
        401)
            printf 'Check that your %s token is valid and not expired (%s).' "$service" "$url" ;;
        403)
            printf 'Check token scopes (%s), SSO authorization, or API rate limits (%s).' "$scopes" "$url" ;;
        404)
            if [[ "$action" == account ]]; then
                printf '%s account endpoint returned 404. Verify the API URL and token.' "$service"
            else
                printf 'Check spelling and whether your %s token can read private repositories (%s).' "$service" "$scopes"
            fi ;;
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
    printf '%s' "$API_BODY" | "$PYTHON" -I "$SCRIPT_DIR/lib/metadata.py" "$@"
}

metadata_arg() {
    "$PYTHON" -I "$SCRIPT_DIR/lib/metadata.py" "$@" </dev/null
}

compute_basic_auth() {
    local user="$1" token="$2"
    printf '%s:%s' "$user" "$token" | "$PYTHON" -I "$SCRIPT_DIR/lib/metadata.py" basic_auth
}

load_github_login() {
    api_request "$GITHUB_TOKEN" "https://api.github.com/user" || return 1
    if [[ "$HTTP_CODE" != 200 ]]; then
        log_error "GitHub account lookup failed (HTTP $HTTP_CODE). $(describe_http_error GitHub "$HTTP_CODE" account)"
        return 1
    fi
    metadata login
}

load_codeberg_login() {
    [[ -z "$CODEBERG_LOGIN" ]] || return 0
    api_request "$CODEBERG_TOKEN" "$CODEBERG_API/user" || return 1
    if [[ "$HTTP_CODE" != 200 ]]; then
        log_error "Codeberg account lookup failed (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE" account)"
        return 1
    fi
    CODEBERG_LOGIN=$(metadata login) || return 1
    if ! CB_BASIC_AUTH="$(compute_basic_auth "$CODEBERG_LOGIN" "$CODEBERG_TOKEN")"; then
        log_error "Could not initialize Codeberg credential redaction helper."
        return 1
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

run_check_mode() {
    local gh_login ok=true
    log_step "Checking API tokens"
    if gh_login="$(load_github_login)"; then
        log_success "GitHub token valid (authenticated as: ${gh_login})"
    else
        ok=false
    fi
    if load_codeberg_login; then
        log_success "Codeberg token valid (authenticated as: ${CODEBERG_LOGIN})"
    else
        ok=false
    fi
    if [[ "$ok" == true ]]; then
        printf '\n%bCheck Passed%b - ready to run a dry run (e.g. bash %s --dry-run owner/repo).\n\n' \
            "${C_GREEN}${C_BOLD}" "$C_RESET" "$SCRIPT_NAME"
        return 0
    fi
    printf '\n'
    return 1
}

# ----------------------------------------------------------------------------
# Git Transport & Safety Helpers
# ----------------------------------------------------------------------------

# Git asks for credentials only over HTTPS on the expected host.
authenticated_git() {
    local host="$1" username="$2" token="$3"
    shift 3
    (
        unset GIT_TRACE GIT_TRACE_CURL GIT_TRACE_CURL_NO_DATA \
            GIT_TRACE_PACKET GIT_TRACE_PERFORMANCE GIT_TRACE_SETUP \
            GIT_TRACE_REFS GIT_TRACE_FSMONITOR GIT_TRACE_REDACT \
            GIT_TRACE2 GIT_TRACE2_EVENT GIT_TRACE2_PERF \
            GIT_TRACE2_BRIEF GIT_TRACE2_CONFIG_PARAMS \
            GIT_CURL_VERBOSE GIT_ASKPASS SSH_ASKPASS \
            GIT_SSL_NO_VERIFY GIT_PROXY_COMMAND \
            GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS \
            GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR \
            GIT_OBJECT_DIRECTORY GIT_INDEX_FILE GIT_ALTERNATE_OBJECT_DIRECTORIES \
            BASH_ENV ENV
        # Git's helper shell expands its own arguments and environment.
        # shellcheck disable=SC2016
        GIT_ALLOW_PROTOCOL=https \
        GIT_TERMINAL_PROMPT=0 \
        MIRROR_HOST="$host" MIRROR_USER="$username" MIRROR_TOKEN="$token" \
        exec git -c core.askPass= -c http.followRedirects=false \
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
    )
}

# Keep Git diagnostics and live progress useful while filtering credential echoes.
git_transfer() {
    if [[ -n "${PYTHON:-}" && -r "$SCRIPT_DIR/lib/metadata.py" ]]; then
        authenticated_git "$@" 2>&1 | \
            GH_BASIC_AUTH="${GH_BASIC_AUTH:-}" CB_BASIC_AUTH="${CB_BASIC_AUTH:-}" \
            GITHUB_TOKEN="${GITHUB_TOKEN:-}" CODEBERG_TOKEN="${CODEBERG_TOKEN:-}" \
            "$PYTHON" -I -u "$SCRIPT_DIR/lib/metadata.py" redact_stream >&2
        return $?
    fi
    local line
    authenticated_git "$@" 2>&1 | while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "${GH_BASIC_AUTH:-}" ]] && line="${line//"$GH_BASIC_AUTH"/[REDACTED]}"
        [[ -n "${CB_BASIC_AUTH:-}" ]] && line="${line//"$CB_BASIC_AUTH"/[REDACTED]}"
        [[ -n "${GITHUB_TOKEN:-}" ]] && line="${line//"$GITHUB_TOKEN"/[REDACTED]}"
        [[ -n "${CODEBERG_TOKEN:-}" ]] && line="${line//"$CODEBERG_TOKEN"/[REDACTED]}"
        printf '%s\n' "$line" >&2
    done
}

git_progress_args() {
    if [[ -t 2 && "${TERM:-}" != "dumb" ]]; then
        printf '%s' "--progress"
    fi
}

# Deduplicate tree OIDs across branches and tags so LFS checks stay fast.
check_lfs_warning() {
    local repo_dir="$1" source="$2" oid ref
    local -A seen_trees=()
    while IFS= read -r ref; do
        [[ -n "$ref" ]] || continue
        oid="$(git -C "$repo_dir" rev-parse --verify "${ref}^{tree}" 2>/dev/null || true)"
        [[ -n "$oid" ]] || continue
        if [[ -n "${seen_trees[$oid]:-}" ]]; then
            continue
        fi
        seen_trees["$oid"]=1
        if git -C "$repo_dir" grep -q 'filter=lfs' "$oid" -- ':(glob)**/.gitattributes' 2>/dev/null; then
            record_warning "${source}: Git LFS attributes detected (.gitattributes). LFS objects are NOT transferred."
            return 0
        fi
    done < <(git -C "$repo_dir" for-each-ref --format='%(refname)' refs/heads refs/tags 2>/dev/null || true)
}

cleanup_repo() {
    if [[ -n "$WORK_DIR" && -d "$WORK_DIR" && ! -L "$WORK_DIR" ]]; then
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
    TARGET_PRIVATE="$actual"
    TARGET_DEFAULT_BRANCH="$branch"
}

create_target() {
    local target="$1" private="$2" payload actual
    [[ "$private" == true || "$private" == false ]] || return 1
    payload=$(metadata_arg create_payload "${target#*/}" "$private") || return 1
    if ! api_request "$CODEBERG_TOKEN" -H 'Content-Type: application/json' \
        -d "$payload" "$CODEBERG_API/user/repos"; then
        log_error "Creation outcome for $target may be unknown. Check Codeberg before retrying."
        return 1
    fi
    if [[ "$HTTP_CODE" != 201 ]]; then
        log_error "Codeberg creation failed for $target (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE" create)"
        return 1
    fi
    CREATED_TARGET=true
    if ! actual=$(metadata target "$target"); then
        log_error "Codeberg returned HTTP 201 for $target, but response validation failed. Push canceled; inspect Codeberg before retrying (retry requires --allow-existing)."
        return 1
    fi
    if [[ "$actual" != "$private" ]]; then
        log_error "Unexpected visibility after creating $target. Push canceled; inspect Codeberg before retrying (retry requires --allow-existing)."
        return 1
    fi
}

set_default_branch() {
    local target="$1" branch="$2" payload
    if ! payload=$(metadata_arg branch_payload "$branch"); then
        record_warning "${target}: Could not build default branch payload for '$branch'."
        return 0
    fi
    if ! api_request "$CODEBERG_TOKEN" -X PATCH -H 'Content-Type: application/json' \
        -d "$payload" "$CODEBERG_API/repos/$target"; then
        record_warning "${target}: Could not update default branch to '$branch'."
        return 0
    fi
    if [[ "$HTTP_CODE" != 200 ]]; then
        record_warning "${target}: Could not update default branch to '$branch' (HTTP $HTTP_CODE)."
        return 0
    fi
    log_info "Default branch set to '$branch' on $target."
}

# ----------------------------------------------------------------------------
# Core Migration Flow
# ----------------------------------------------------------------------------

# Prompt on stderr so redirected output never hides a decision.
interactive_terminal() { [[ -t 0 && -t 2 ]]; }

pick_repositories() {
    PICKER_SCREEN="$1" GITHUB_TOKEN="$GITHUB_TOKEN" "$PYTHON" -I "$SCRIPT_DIR/lib/picker.py" "$CODEBERG_LOGIN"
}

prompt_repo() {
    local service="$1" suggested="${2:-}" input ref
    while true; do
        printf '%s repository%s (q to cancel): ' "$service" "${suggested:+ [$suggested]}" >&2
        IFS= read -r input || return 1
        [[ "$input" != q ]] || return 1
        ref=$(normalize_repo_ref "${input:-$suggested}" "$service")
        if [[ "$ref" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] &&
            validate_repo_path "$ref" "$service"; then
            printf '%s' "$ref"
            return 0
        fi
        printf 'Enter owner/repo or a %s HTTPS repository URL.\n' "$service" >&2
    done
}

stage() {
    printf '  > %s\n' "$1" >&2
}

review_plan() {
    local source="$1" target="$2" create="$3" private="$4" branch="$5" preview="$6" guided="$7"
    local action=Create visibility=public source_visibility=public answer
    [[ "$private" == true ]] && source_visibility=private
    if [[ "$create" == false ]]; then
        action=Update
        private="$TARGET_PRIVATE"
    fi
    [[ "$private" == true ]] && visibility=private
    if [[ "$guided" == true || "$preview" == true ]]; then
        printf '\nMigration plan\n  GitHub     %s (%s)\n  Codeberg   %s (%s)\n  Action     %s\n  Source default branch   %s\n' \
            "$source" "$source_visibility" "$target" "$visibility" "$action" "${branch:-unknown}" >&2
        if [[ "$create" == false ]]; then
            printf '  Target default branch   %s\n' "${TARGET_DEFAULT_BRANCH:-unknown}" >&2
        fi
        printf '  Transfers branches and tags only. Ref differences and write access are unverified.\n' >&2
    fi
    if [[ "$create" == false ]]; then
        if [[ -n "$branch" && -n "$TARGET_DEFAULT_BRANCH" && "$branch" != "$TARGET_DEFAULT_BRANCH" ]]; then
            record_warning "$target: Default branch differs (source='$branch', target='$TARGET_DEFAULT_BRANCH'). Review the target before updating."
        fi
        printf '  Back up %s. Updating can overwrite history and delete branches and tags.\n' "$target" >&2
    fi
    if [[ "$preview" == true || "$guided" != true ]]; then
        return 0
    fi
    printf '\nType %s to confirm, edit to change destination, or Enter to cancel: ' "$target" >&2
    IFS= read -r answer || return 2
    [[ "$answer" != edit ]] || return 3
    [[ "$answer" == "$target" ]] || return 2
}

migrate_single_repo() {
    local source="$1" target="$2" dry_run="$3" allow_existing="$4" skip_existing="$5" guided="${6:-false}"
    local info private src_default_branch owner="${2%%/*}" create=false
    local recheck_info recheck_private tmp_base ref_count=0
    local tgt_info tgt_private tgt_empty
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
            if [[ "$skip_existing" == true ]]; then
                tgt_info=$(metadata target_info "$target") || return 1
                tgt_empty=$(metadata target_empty "$target") || return 1
                IFS=$'\t' read -r tgt_private _ <<< "$tgt_info"
                if [[ "$private" == true && "$tgt_private" != true ]]; then
                    record_warning "${source} -> ${target}: Skipped existing PUBLIC target for a PRIVATE source (not pushed)."
                elif [[ "$tgt_empty" == true ]]; then
                    record_warning "${source} -> ${target}: Skipped existing EMPTY target; an earlier push may have failed. Inspect it, then retry this entry with --allow-existing."
                else
                    log_info "Skipping existing target $target (private=${tgt_private})."
                fi
                SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
                return 0
            fi
            check_target_visibility "$target" "$private" || return 1
            ;;
        404)
            if [[ "$(to_lower "$owner")" != "$(to_lower "$CODEBERG_LOGIN")" ]]; then
                log_error "Can only create repositories under $CODEBERG_LOGIN (got '$owner'). For an organization, create $target on Codeberg first, verify its visibility, and re-run with --allow-existing."
                return 1
            fi
            create=true
            ;;
        *)
            log_error "Codeberg lookup failed for $target (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE")"
            return 1
            ;;
    esac

    review_plan "$source" "$target" "$create" "$private" "$src_default_branch" "$dry_run" "$guided" || return $?
    if [[ "$create" == false ]]; then
        if [[ "$allow_existing" != true && "$guided" != true ]]; then
            log_error "Target $target already exists. Review it and retry with:"
            log_error "  bash ${SCRIPT_NAME} --dry-run --allow-existing \"${source} ${target}\""
            log_error "  (Or use --skip-existing to skip existing destinations.)"
            return 1
        fi
    fi
    local reviewed_private="${TARGET_PRIVATE:-}" reviewed_branch="$TARGET_DEFAULT_BRANCH"
    if [[ "$dry_run" == true ]]; then
        if [[ "$create" == true ]]; then
            DRY_CREATE_COUNT=$((DRY_CREATE_COUNT + 1))
        else
            DRY_MIRROR_COUNT=$((DRY_MIRROR_COUNT + 1))
        fi
        log_success "Dry-run: $source -> $target (private=$private, create=$create, default_branch=${src_default_branch:-unknown}). No writes."
        return 0
    fi

    stage "Cloning $source"
    tmp_base="${TMPDIR:-/tmp}"
    tmp_base="${tmp_base%/}"
    tmp_base="${tmp_base%\\}"
    tmp_base="${tmp_base:-/}"
    WORK_DIR=$(mktemp -d "${tmp_base}/${TMP_DIR_PREFIX}XXXXXX") || return 1
    local -a progress_args=()
    local pflag
    pflag="$(git_progress_args)"
    [[ -n "$pflag" ]] && progress_args+=("$pflag")
    if ! git_transfer github.com x-access-token "$GITHUB_TOKEN" \
        clone --bare --no-local --no-tags -c 'remote.origin.fetch=+refs/tags/*:refs/tags/*' \
        ${progress_args[@]+"${progress_args[@]}"} "https://github.com/$source.git" "$WORK_DIR/repo.git"; then
        log_error "GitHub clone failed for $source."
        return 1
    fi

    stage "Checking branches, tags and visibility"
    if ! ref_count=$(git -C "$WORK_DIR/repo.git" for-each-ref refs/heads refs/tags | wc -l); then
        log_error "Failed to list refs in cloned repository $source."
        return 1
    fi
    ref_count="${ref_count//[[:space:]]/}"
    [[ "$ref_count" =~ ^[0-9]+$ ]] || {
        log_error "Unexpected ref count for cloned repository $source."
        return 1
    }

    if (( ref_count == 0 )) && [[ "$create" == false ]]; then
        log_error "Source $source has no branches or tags. Refusing to prune existing target $target."
        return 1
    fi
    if (( ref_count > 0 )); then
        check_lfs_warning "$WORK_DIR/repo.git" "$source"
    fi

    # Recheck source privacy after cloning so a public -> private flip cannot leak.
    if [[ "$private" == false ]]; then
        if ! recheck_info=$(check_github_source "$source"); then
            log_error "Cannot recheck GitHub source privacy for $source after cloning. Aborting."
            return 1
        fi
        IFS=$'\t' read -r recheck_private _ <<< "$recheck_info"
        if [[ "$recheck_private" != false ]]; then
            log_error "Source $source became private/internal during cloning. Aborting before creating or pushing."
            return 1
        fi
    fi

    if [[ "$create" == true ]]; then
        stage "Creating $target"
        create_target "$target" "$private" || return 1
    else
        # A long clone can leave the preflight visibility check stale.
        api_request "$CODEBERG_TOKEN" "$CODEBERG_API/repos/$target" || return 1
        if [[ "$HTTP_CODE" != 200 ]]; then
            log_error "Cannot recheck Codeberg target $target (HTTP $HTTP_CODE). $(describe_http_error Codeberg "$HTTP_CODE")"
            return 1
        fi
        check_target_visibility "$target" "$private" || return 1
        if [[ "$TARGET_PRIVATE" != "$reviewed_private" || "$TARGET_DEFAULT_BRANCH" != "$reviewed_branch" ]]; then
            log_error "Target visibility or default branch changed. Review $target again before pushing."
            return 1
        fi
    fi

    if (( ref_count == 0 )) && [[ "$create" == true ]]; then
        record_warning "${source} -> ${target}: Source has no branches or tags; created empty destination."
        log_success "Migration completed (empty): $source -> $target"
        return 0
    fi

    # Push explicit branch/tag namespaces so GitHub hidden refs (e.g. refs/pull/*)
    # do not abort atomic pushes or delete Codeberg's own hidden refs.
    stage "Pushing branches and tags to $target"
    if ! git_transfer codeberg.org "$CODEBERG_LOGIN" "$CODEBERG_TOKEN" \
        -C "$WORK_DIR/repo.git" push --prune --atomic ${progress_args[@]+"${progress_args[@]}"} "https://codeberg.org/$target.git" \
        '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'; then
        if [[ "$CREATED_TARGET" == true ]]; then
            log_error "Repository $target was created on Codeberg (private=$private), but the push failed."
            log_error "Inspect $target first, then retry with:"
            log_error "  bash ${SCRIPT_NAME} --allow-existing \"${source} ${target}\""
        else
            log_error "Codeberg push failed for $target. Check the destination before retrying."
        fi
        return 1
    fi

    if [[ "$create" == true ]] && [[ -n "$src_default_branch" ]]; then
        if git -C "$WORK_DIR/repo.git" show-ref --verify --quiet "refs/heads/$src_default_branch"; then
            stage "Setting default branch to $src_default_branch"
            set_default_branch "$target" "$src_default_branch"
        fi
    fi

    log_success "Migration completed: $source -> $target"
}

# ----------------------------------------------------------------------------
# Main Entrypoint
# ----------------------------------------------------------------------------

main() {
    init_colors
    if (( BASH_VERSINFO[0] < 4 )); then
        log_error "Bash 4 or newer is required (found ${BASH_VERSION})."
        log_error "On macOS, install a newer Bash with: brew install bash"
        exit 1
    fi
    local interactive=false dry_run=false allow_existing=false skip_existing=false check_only=false
    trap cleanup_repo EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    local batch_file="" retry_file="" pick=false screen=false
    local -a repo_queue=()
    QUEUE_LABELS=()

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)        usage ;;
            -v|--version)     version ;;
            -i|--interactive) interactive=true; shift ;;
            --tui) pick=true; screen=true; shift ;;
            --pick) pick=true; shift ;;
            --retry-file)
                if [[ -n "$retry_file" || -z "${2:-}" || "$2" == -* ]]; then
                    log_error "Specify --retry-file once with a new file path."
                    exit 1
                fi
                retry_file="$2"
                shift 2
                ;;
            --check)          check_only=true; shift ;;
            --dry-run)        dry_run=true; shift ;;
            --allow-existing) allow_existing=true; shift ;;
            --skip-existing)  skip_existing=true; shift ;;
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
                    QUEUE_LABELS+=("arg ${#repo_queue[@]}")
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
                QUEUE_LABELS+=("arg ${#repo_queue[@]}")
                shift
                ;;
        esac
    done

    if [[ "$allow_existing" == true && "$skip_existing" == true ]]; then
        log_error "Cannot combine --allow-existing and --skip-existing."
        exit 1
    fi

    if [[ "$check_only" == true && ( "$dry_run" == true || "$allow_existing" == true ||
          "$skip_existing" == true || -n "$retry_file" || "$pick" == true ) ]]; then
        log_error "Use --check by itself to verify credentials."
        exit 1
    fi
    if [[ -n "$retry_file" && ( "$dry_run" == true || -e "$retry_file" || -L "$retry_file" ) ]]; then
        log_error "Use --retry-file only on a real run with a new file path."
        exit 1
    fi
    if [[ "$pick" == true ]]; then
        if [[ "$interactive" == true || "$allow_existing" == true || -n "$batch_file" ||
              ${#repo_queue[@]} -gt 0 ]] || ! interactive_terminal; then
            log_error "Run --pick in a terminal without repository arguments, --interactive or --allow-existing."
            exit 1
        fi
        validate_dependencies
        load_env
        load_codeberg_login
        local selection entry
        selection=$(pick_repositories "$screen") || return 1
        [[ -n "$selection" ]] || { log_info "No repositories selected for migration."; return 0; }
        while IFS= read -r entry; do
            repo_queue+=("${entry%$'\r'}")
            QUEUE_LABELS+=("selection ${#repo_queue[@]}")
        done <<< "$selection"
        skip_existing=true
    fi

    if [[ "$interactive" == true ]]; then
        if [[ "$check_only" == true || "$allow_existing" == true || "$skip_existing" == true ||
              -n "$batch_file" || ${#repo_queue[@]} -gt 0 ]]; then
            log_error "Use --interactive alone or with --dry-run."
            exit 1
        fi
        if ! interactive_terminal; then
            log_error "Interactive mode needs a terminal. Use --dry-run owner/repo for scripts."
            exit 1
        fi
        validate_dependencies
        load_env
        load_codeberg_login
        local source_input target_input
        printf '\nGitHub to Codeberg  /  signed in as %s on Codeberg\nEnter owner/repo or an HTTPS URL. No changes before confirmation.\n' "$CODEBERG_LOGIN" >&2
        source_input=$(prompt_repo GitHub) || { log_info "Canceled. No changes made."; return 0; }
        target_input=$(prompt_repo Codeberg "$CODEBERG_LOGIN/${source_input#*/}") ||
            { log_info "Canceled. No changes made."; return 0; }
        repo_queue+=("$source_input $target_input")
        QUEUE_LABELS+=("interactive")
    fi

    if [[ "$check_only" == true ]]; then
        if [[ -n "$batch_file" || ${#repo_queue[@]} -gt 0 ]]; then
            log_error "Do not combine --check with repositories or --file."
            exit 1
        fi
        printf '\n%bGitHub to Codeberg Migration Tool v%s%b\n' "$C_BOLD" "$VERSION" "$C_RESET"
        validate_dependencies
        load_env
        if ! GH_BASIC_AUTH="$(compute_basic_auth x-access-token "$GITHUB_TOKEN")"; then
            log_error "Could not initialize GitHub credential redaction helper."
            exit 1
        fi
        run_check_mode
        return $?
    fi

    # Load repos from batch file if provided (allow regular files or FIFOs/process substitutions).
    if [[ -n "$batch_file" ]]; then
        if [[ ! -r "$batch_file" || -d "$batch_file" ]]; then
            log_error "Batch file not found or unreadable: ${batch_file}"
            exit 1
        fi
        log_info "Reading batch file: ${batch_file}"
        local line line_no=0
        while IFS= read -r line || [[ -n "$line" ]]; do
            line_no=$((line_no + 1))
            if (( line_no == 1 )); then
                line="${line#$'\xef\xbb\xbf'}"
            fi
            line="${line%$'\r'}"
            [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
            repo_queue+=("$line")
            QUEUE_LABELS+=("${batch_file}:${line_no}")
        done < "$batch_file"
    fi

    if [[ ${#repo_queue[@]} -eq 0 ]]; then
        log_error "No repositories specified."
        printf '  One repository   bash %s -i\n  Choose several   bash %s --pick\n  Check tokens     bash %s --check\n  Preview a batch  bash %s --dry-run --file repos.txt\n' "$SCRIPT_NAME" "$SCRIPT_NAME" "$SCRIPT_NAME" "$SCRIPT_NAME" >&2
        printf 'Use --help for usage information.\n' >&2
        exit 1
    fi

    TOTAL_COUNT=${#repo_queue[@]}

    printf '\n%bGitHub to Codeberg Migration Tool v%s%b\n' "$C_BOLD" "$VERSION" "$C_RESET"
    printf '  Repositories: %s\n' "$TOTAL_COUNT"
    [[ "$dry_run" == true ]] && printf '  Mode:         DRY RUN (no changes will be made)\n'
    [[ "$allow_existing" == true ]] && printf '  Existing:     ALLOWED (branches/tags may be overwritten or pruned)\n'
    [[ "$skip_existing" == true ]] && printf '  Existing:     SKIP\n'

    # Fail fast on malformed entries or duplicate targets before any API calls.
    prevalidate_queue "${repo_queue[@]}" || exit 1
    if [[ "$pick" == true && "$dry_run" != true ]]; then
        local confirm idx_pick
        printf '\nReview selection. Existing repositories will be skipped.\n' >&2
        for idx_pick in "${!PARSED_SOURCES[@]}"; do
            printf '  %s -> %s\n' "${PARSED_SOURCES[$idx_pick]}" "${PARSED_TARGETS[$idx_pick]}" >&2
        done
        printf 'Type migrate %s to start, or press Enter to cancel: ' "$TOTAL_COUNT" >&2
        if ! IFS= read -r confirm || [[ "$confirm" != "migrate $TOTAL_COUNT" ]]; then
            log_info "Canceled. No changes made."
            return 0
        fi
    fi
    if [[ "$interactive" != true && "$pick" != true ]]; then
        validate_dependencies
        load_env
    fi
    if ! GH_BASIC_AUTH="$(compute_basic_auth x-access-token "$GITHUB_TOKEN")"; then
        log_error "Could not initialize GitHub credential redaction helper."
        exit 1
    fi

    local idx current=0 github_repo codeberg_repo result prev_skipped
    local -a failed_entries=()

    for idx in "${!PARSED_SOURCES[@]}"; do
        current=$((idx + 1))
        github_repo="${PARSED_SOURCES[$idx]}"
        codeberg_repo="${PARSED_TARGETS[$idx]}"
        result=0
        prev_skipped=$SKIPPED_COUNT

        log_progress "$current" "$TOTAL_COUNT" "$github_repo" "$codeberg_repo"
        while true; do
            result=0
            migrate_single_repo "$github_repo" "$codeberg_repo" "$dry_run" "$allow_existing" "$skip_existing" "$interactive" || result=$?
            [[ "$interactive" == true && "$result" == 3 ]] || break
            # Guided mode has one entry, so these warnings describe the abandoned target.
            WARNINGS_SUMMARY=()
            codeberg_repo=$(prompt_repo Codeberg "$codeberg_repo") || { result=2; break; }
        done
        if [[ "$interactive" == true && "$result" == 2 ]]; then
            log_info "Canceled. No changes made."
            return 0
        fi
        if ! cleanup_repo; then
            log_warn "Could not remove temporary directory: ${WORK_DIR}"
            WORK_DIR=""
        fi

        if [[ $result -eq 0 ]]; then
            if (( SKIPPED_COUNT == prev_skipped )); then
                SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
                if [[ "$CREATED_TARGET" == true ]]; then
                    CREATE_COUNT=$((CREATE_COUNT + 1))
                else
                    UPDATE_COUNT=$((UPDATE_COUNT + 1))
                fi
            fi
        else
            FAIL_COUNT=$((FAIL_COUNT + 1))
            if [[ "$CREATED_TARGET" == true ]]; then
                INCOMPLETE_COUNT=$((INCOMPLETE_COUNT + 1))
            fi
            if [[ "$github_repo" != "$codeberg_repo" ]]; then
                failed_entries+=("${github_repo} ${codeberg_repo}")
            else
                failed_entries+=("$github_repo")
            fi
            local fail_label="$github_repo"
            if [[ "$github_repo" != "$codeberg_repo" ]]; then
                fail_label="${github_repo} -> ${codeberg_repo}"
            fi
            if (( current < TOTAL_COUNT )); then
                log_error "Failed: ${fail_label} - continuing with next entry."
            else
                log_error "Failed: ${fail_label}"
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
        (( SKIPPED_COUNT > 0 )) && printf '  Would skip:   %s\n' "$SKIPPED_COUNT"
        printf '  Failed:       %s\n' "$FAIL_COUNT"
    else
        if (( SKIPPED_COUNT == TOTAL_COUNT )); then
            printf 'No repositories migrated. All targets were skipped.\n'
        elif [[ $FAIL_COUNT -eq 0 ]]; then
            printf '%bAll Migrations Completed%b\n' "${C_GREEN}${C_BOLD}" "$C_RESET"
        else
            printf '%bMigration Finished with Errors%b\n' "${C_YELLOW}${C_BOLD}" "$C_RESET"
        fi
        printf '  Total:   %s\n' "$TOTAL_COUNT"
        printf '  Success: %s\n' "$SUCCESS_COUNT"
        printf '  Created: %s\n  Updated: %s\n' "$CREATE_COUNT" "$UPDATE_COUNT"
        (( INCOMPLETE_COUNT > 0 )) && printf '  Created but incomplete (included in failures): %s\n' "$INCOMPLETE_COUNT"
        (( SKIPPED_COUNT > 0 )) && printf '  Skipped: %s\n' "$SKIPPED_COUNT"
        printf '  Failed:  %s\n' "$FAIL_COUNT"
    fi

    if [[ ${#WARNINGS_SUMMARY[@]} -gt 0 ]]; then
        printf '\n  Warnings (%s):\n' "${#WARNINGS_SUMMARY[@]}" >&2
        local w
        for w in "${WARNINGS_SUMMARY[@]}"; do
            printf '    - %s\n' "$w" >&2
        done
    fi

    if [[ ${#failed_entries[@]} -gt 0 ]]; then
        printf '\n  Failed entries (paste into a retry batch file):\n' >&2
        if [[ -n "$retry_file" ]]; then
            if printf '%s\n' "${failed_entries[@]}" | "$PYTHON" -I -c '
import sys
with open(sys.argv[1], "xb") as output:
    output.write(sys.stdin.buffer.read())
' "$retry_file"; then
                printf '  Review failed entries with bash %q --dry-run --file %q\n' "$SCRIPT_NAME" "$retry_file" >&2
            else
                log_error "Could not save retry file. Use the failed entries below."
            fi
        fi
        local fr
        for fr in "${failed_entries[@]}"; do
            printf '    %s\n' "$fr" >&2
        done
        printf '\n'
        return 1
    fi
    printf '\n'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
