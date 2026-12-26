#!/usr/bin/env bash
# Offline regression tests for migrate.sh and init.sh.
# API calls are mocked. Git uses mocks and local repositories via a test-only
# shim so production code keeps GIT_ALLOW_PROTOCOL=https unconditionally.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_GIT="$(command -v git)"

# With no arguments, run every group at once. Each group is a separate process
# with its own sandbox. Use "bash tests/run.sh 3" to run only group 3.
GROUP_COUNT=10
if (( $# == 0 )); then
  LOGS="$(mktemp -d "${TMPDIR:-/tmp}/gh2cb_logs_XXXXXX")"
  pids=()
  trap 'rm -rf "$LOGS"' EXIT
  trap 'kill "${pids[@]}" 2>/dev/null || true; exit 130' INT TERM
  for ((n = 1; n <= GROUP_COUNT; n++)); do
    bash "${BASH_SOURCE[0]}" "$n" > "$LOGS/$n" 2>&1 </dev/null &
    pids+=("$!")
  done
  failed=0
  for ((n = 1; n <= GROUP_COUNT; n++)); do
    status=0
    wait "${pids[n - 1]}" || status=$?
    cat "$LOGS/$n"
    if (( status != 0 )) || ! grep -q '^ok - ' "$LOGS/$n"; then
      printf 'FAIL: group %s (exit %s)\n' "$n" "$status" >&2
      failed=1
    fi
  done
  exit "$failed"
fi
GROUP="$1"
group() { [[ "$GROUP" == "$1" ]]; }
SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/gh2cb_test_XXXXXX")"
trap 'rm -rf "$SANDBOX"' EXIT
mkdir -p "$SANDBOX/bin" "$SANDBOX/realgit" "$SANDBOX/app" "$SANDBOX/tmp"
cp "$ROOT/migrate.sh" "$SANDBOX/app/"
cp -R "$ROOT/lib" "$SANDBOX/app/"

PYTHON_BIN=""
for candidate in python3 python; do
  if command -v "$candidate" &>/dev/null && \
    "$candidate" -I -c 'import json, sys; sys.exit(0 if sys.version_info >= (3, 6) else 1)' &>/dev/null; then
    PYTHON_BIN="$candidate"
    break
  fi
done
[[ -n "$PYTHON_BIN" ]] || { printf 'FAIL: Python 3.6+ required\n' >&2; exit 1; }
export PYTHON_BIN REAL_GIT

out=""
fail() { printf '%s\n' "${out:-}" >&2; printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$*"; }
reset_case() {
  export MOCK_EVENTS="$SANDBOX/events"
  : > "$MOCK_EVENTS"
  rm -f "$SANDBOX/app/.env"
}
check_no_secrets() {
  local gh_b64 cb_b64
  gh_b64="$(printf 'x-access-token:fake-gh-secret' | "$PYTHON_BIN" -I "$ROOT/lib/metadata.py" basic_auth)"
  cb_b64="$(printf 'owner:fake-cb-secret' | "$PYTHON_BIN" -I "$ROOT/lib/metadata.py" basic_auth)"
  if grep -Eq 'fake-(gh|cb)-secret|tok\*\[secret\]' "$MOCK_EVENTS" 2>/dev/null; then
    fail 'credentials appeared in mocked argv/events'
  fi
  if [[ "${out:-}" == *fake-gh-secret* || "${out:-}" == *fake-cb-secret* || \
        "${out:-}" == *'tok*[secret]'* || "${out:-}" == *"$gh_b64"* || "${out:-}" == *"$cb_b64"* ]]; then
    fail 'credentials (raw or Base64) appeared in output'
  fi
}
run() {
  (cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" \
    GITHUB_TOKEN="${TEST_GH_TOKEN:-fake-gh-secret}" CODEBERG_TOKEN="${TEST_CB_TOKEN:-fake-cb-secret}" \
    TMPDIR="$SANDBOX/tmp" bash ./migrate.sh "$@")
}

cat > "$SANDBOX/bin/curl" <<'MOCK_CURL'
#!/usr/bin/env bash
set -euo pipefail
# Enforce -q as the first curl flag so .curlrc is always ignored.
[[ "${1:-}" == "-q" ]] || { printf 'MOCK_CURL: -q must be first arg\n' >&2; exit 90; }
printf '%s\n' "$*" >> "$MOCK_EVENTS"
body=''; code=200; url="${!#}"; payload=''; method='GET'; has_proto=false
headers=''
while (($#)); do
  case "$1" in
    --proto) [[ "${2:-}" == "=https" ]] && has_proto=true; shift 2;;
    -d) payload="$2"; shift 2;;
    -o) shift 2;;
    -w) shift 2;;
    -H) [[ "${2:-}" == '@-' ]] && headers="$(cat)"; shift 2;;
    -X) method="$2"; shift 2;;
    *) shift;;
  esac
done
[[ "$has_proto" == true ]] || { printf 'MOCK_CURL: missing --proto =https\n' >&2; exit 91; }
[[ "$headers" == 'Authorization: token '* && "$headers" != *$'\n'* ]] || exit 22
if [[ "${LOG_AUTH_MATCH:-}" == yes && "$headers" == 'Authorization: token fake-gh-secret' ]]; then
  printf 'AUTH_GH_OK\n' >> "$MOCK_EVENTS"
fi
if [[ "${MOCK_CURL_FAIL:-}" == yes ]]; then
  exit 7
fi
if [[ "${MOCK_CURL_MAXSIZE:-}" == yes ]]; then
  exit 63
fi
if [[ "${MOCK_BAD_STATUS:-}" == yes ]]; then
  printf 'oops\nnotcode\n'
  exit 0
fi
if [[ "${MOCK_EMPTY_BODY:-}" == yes && "$url" == *api.github.com/repos/* ]]; then
  printf '\n200\n'
  exit 0
fi
if [[ "$url" == *api.github.com/user ]]; then
  if [[ "${MOCK_GH_401:-}" == yes ]]; then code=401; body='{"message":"SECRET_BODY_LEAK"}';
  else body='{"login":"ghuser"}';
  fi
elif [[ "$url" == *api.github.com/repos/* ]]; then
  repo="${url##*/repos/}"
  if [[ "$url" == *status301* ]]; then code=301; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *status401* ]]; then code=401; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *status403* ]]; then code=403; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *status429* ]]; then code=429; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *failgh* ]]; then code=404; body='{"message":"Not Found"}';
  elif [[ "$url" == *invalid* ]]; then body='{"full_name":"owner/invalid","parent":{"private":false}}';
  elif [[ "$url" == *internal* ]]; then body='{"full_name":"owner/internal","private":false,"visibility":"internal","default_branch":"main"}';
  elif [[ "$url" == *broken* ]]; then body='{';
  elif [[ "$url" == *srcflip* ]]; then
    if grep -q 'clone --bare' "$MOCK_EVENTS"; then
      body='{"full_name":"owner/srcflip","private":true,"default_branch":"main"}'
    else
      body='{"full_name":"owner/srcflip","private":false,"default_branch":"main"}'
    fi
  elif [[ "$url" == *private* ]]; then body="{\"full_name\":\"${repo}\",\"private\":true,\"default_branch\":\"develop\"}";
  elif [[ "$url" == *develop* ]]; then body="{\"full_name\":\"${repo}\",\"private\":false,\"default_branch\":\"develop\"}";
  else body="{\"full_name\":\"${repo}\",\"private\":false,\"default_branch\":\"main\"}";
  fi
elif [[ "$url" == *api/v1/user/repos ]]; then
  printf 'POST %s\n' "$payload" >> "$MOCK_EVENTS"
  if [[ -n "${MOCK_CREATE_CODE:-}" ]]; then
    code="$MOCK_CREATE_CODE"; body='{"message":"SECRET_BODY_LEAK"}'
  else
    priv="$("$PYTHON_BIN" -I -c 'import json,sys; print("true" if json.loads(sys.argv[1])["private"] else "false")' "$payload")"
    name="$("$PYTHON_BIN" -I -c 'import json,sys; print(json.loads(sys.argv[1])["name"])' "$payload")"
    code=201; body="{\"full_name\":\"owner/${name}\",\"private\":${priv},\"default_branch\":\"main\"}"
    [[ "${BAD_CREATE:-}" == yes ]] && body='{"full_name":"other/missing","private":true}'
  fi
elif [[ "$url" == *api/v1/user ]]; then
  body='{"login":"owner"}'
elif [[ "$url" == *api/v1/repos/* ]]; then
  if [[ "$method" == "PATCH" ]]; then
    printf 'PATCH %s\n' "$payload" >> "$MOCK_EVENTS"
    if [[ "${MOCK_PATCH_FAIL:-}" == yes ]]; then code=500; body='{"message":"boom"}';
    else code=200; body='{"ok":true}';
    fi
  else
    code=404
    [[ "$url" == *error* ]] && code=503
    if [[ "$url" == *changing ]]; then
      code=200
      body='{"full_name":"owner/changing","private":true,"default_branch":"main"}'
      if grep -q 'clone --bare' "$MOCK_EVENTS"; then
        body='{"full_name":"owner/changing","private":false,"default_branch":"main"}'
      fi
    fi
    [[ "$url" == *halfdone ]] && code=200 && body='{"full_name":"owner/halfdone","private":false,"empty":true,"default_branch":"main"}'
    [[ "$url" == *ownerhidden ]] && code=200 && body='{"full_name":"owner/ownerhidden","private":false,"internal":true,"default_branch":"main"}'
    [[ "$url" == *existing* ]] && code=200 && body='{"full_name":"owner/existing","private":false,"default_branch":"main"}'
  fi
else
  code=500
fi
printf '%s\n' "$body"
printf '%s\n' "$code"
MOCK_CURL
chmod +x "$SANDBOX/bin/curl"

cat > "$SANDBOX/bin/git" <<'MOCK_GIT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MOCK_EVENTS"
printf 'PROTO=%s\n' "${GIT_ALLOW_PROTOCOL:-unset}" >> "$MOCK_EVENTS"
case " $* " in
  *' clone --bare '*) mkdir -p "${!#}";;
  *' for-each-ref --format=%(refname) refs/heads refs/tags '*)
    if [[ "${EMPTY_REPO:-}" != yes ]]; then
      printf 'refs/heads/main\nrefs/heads/develop\n'
    fi
    ;;
  *' for-each-ref refs/heads refs/tags '*)
    if [[ "${FAIL_FOREACH:-}" == yes ]]; then exit 128; fi
    if [[ "${EMPTY_REPO:-}" != yes ]]; then
      printf '0000000000000000000000000000000000000000 commit\trefs/heads/main\n'
      printf '0000000000000000000000000000000000000000 commit\trefs/heads/develop\n'
    fi
    ;;
  *' rev-parse --verify '*)
    printf 'tree-%s\n' "${*: -1}"
    ;;
  *' grep -q filter=lfs '*)
    [[ "${MOCK_LFS:-}" == yes ]] && exit 0
    exit 1
    ;;
  *' show-ref --verify --quiet '*)
    exit 0
    ;;
  *' push --prune --atomic '*)
    if [[ "${FAIL_PUSH_B64:-}" == yes ]]; then
      b64="$(printf 'owner:%s' "$MIRROR_TOKEN" | "$PYTHON_BIN" -I -c 'import base64,sys; print(base64.b64encode(sys.stdin.buffer.read()).decode("ascii"))')"
      printf 'Authorization: Basic %s\n' "$b64" >&2
      exit 1
    fi
    if [[ "${FAIL_PUSH:-}" == yes ]]; then
      printf 'simulated failure: %s' "$MIRROR_TOKEN" >&2
      exit 1
    fi
    ;;
esac
MOCK_GIT
chmod +x "$SANDBOX/bin/git"

# Only the sandbox bypasses terminal detection for scripted prompt tests.
guided() (
  cd "$SANDBOX/app"
  export PATH="$SANDBOX/bin:$PATH" TMPDIR="$SANDBOX/tmp"
  export GITHUB_TOKEN=fake-gh-secret CODEBERG_TOKEN=fake-cb-secret
  # shellcheck source=migrate.sh
  source ./migrate.sh
  interactive_terminal() { return 0; }
  main --interactive "$@"
)

if group 1; then
# 1. init.sh setup & error paths
cp "$ROOT/init.sh" "$ROOT/.env.example" "$SANDBOX/app/"
bash "$SANDBOX/app/init.sh" >/dev/null
cmp "$SANDBOX/app/.env.example" "$SANDBOX/app/.env" || fail 'setup did not copy template'
printf 'KEEP=unchanged\n' > "$SANDBOX/app/.env"
bash "$SANDBOX/app/init.sh" >/dev/null
grep -qx 'KEEP=unchanged' "$SANDBOX/app/.env" || fail 'setup overwrote configuration'
rm "$SANDBOX/app/.env"
ln -s "$SANDBOX/app/.env.example" "$SANDBOX/app/.env" 2>/dev/null || true
if [[ -L "$SANDBOX/app/.env" ]]; then
  if out="$(bash "$SANDBOX/app/init.sh" 2>&1)"; then fail 'init.sh accepted symlinked .env'; fi
  rm "$SANDBOX/app/.env"
fi
pass 'setup initializes configuration once, preserves edits, and rejects symlinks'

mv "$SANDBOX/app/lib/metadata.py" "$SANDBOX/metadata.py.bak"
if out="$(bash "$SANDBOX/app/init.sh" 2>&1)"; then fail 'init.sh accepted missing metadata.py'; fi
mv "$SANDBOX/metadata.py.bak" "$SANDBOX/app/lib/metadata.py"
pass 'init.sh fails when lib/metadata.py is missing'

# 2. Help, version, NO_COLOR
reset_case
out="$(NO_COLOR=1 bash "$SANDBOX/app/migrate.sh" --help 2>&1)" || fail 'help failed'
[[ "$out" != *$'\033'* && "$out" != *'\033'* ]] || fail 'help emitted ANSI escape codes'
[[ "$out" == *'--check'* && "$out" == *'--skip-existing'* ]] || fail 'help missing new options'
out="$(bash "$SANDBOX/app/migrate.sh" --version 2>&1)" || fail 'version failed'
[[ "$out" == migrate.sh\ v* ]] || fail 'unexpected version output'
pass 'help and version output are clean and document new flags'

reset_case
if out="$(run -i </dev/null 2>&1)"; then fail 'non-terminal input accepted'; fi
if out="$(guided --allow-existing 2>&1)"; then fail 'unsafe flag combination'; fi
[[ ! -s "$MOCK_EVENTS" ]] || fail 'invalid mode contacted APIs'
out="$(guided --dry-run <<< $'invalid\nhttps://github.com/other/repo.git\n' 2>&1)" || fail 'guided preview'
[[ "$out" == *'owner/repo (public)'* && "$out" != *'to confirm'* ]] || fail 'incorrect suggested target'
out="$(guided <<< $'owner/existing\n\nwrong' 2>&1)" || fail 'guided cancellation'
[[ "$out" == *'delete branches'* && "$out" == *'Canceled.'* ]] || fail 'missing update warning'
out="$(guided <<< $'owner/repo\n' 2>&1)" || fail 'EOF on confirmation'
[[ "$out" == *'Canceled.'* ]] || fail 'EOF did not cancel'
! grep -Eq 'clone --bare|POST |push --prune' "$MOCK_EVENTS" || fail 'writes without confirmation'
pass 'guided preview, retry, default target and cancellation are safe'

reset_case
out="$(guided <<< $'owner/private\nowner/missing\nowner/missing' 2>&1)" || fail 'guided creation'
[[ "$out" == *'owner/missing (private)'* ]] || fail 'missing private label'
grep -q 'push --prune --atomic' "$MOCK_EVENTS" || fail 'confirmed push missing'
check_no_secrets
pass 'guided confirmation creates a private destination'

fi

if group 2; then
# Run the actual picker with a local list instead of the GitHub endpoint.
mv "$SANDBOX/app/lib/picker.py" "$SANDBOX/app/lib/picker_impl.py"
cat > "$SANDBOX/app/lib/picker.py" <<'PICKER'
import os, runpy, sys
module = runpy.run_path(os.path.join(os.path.dirname(__file__), "picker_impl.py"))
module["line_picker"].__globals__["fetch_page"] = lambda token, page: [
    {"full_name": "owner/" + repo, "private": False, "archived": False}
    for repo in ("missing", "existing")]
sys.exit(module["main"]())
PICKER
pick_test() (
  cd "$SANDBOX/app"
  export PATH="$SANDBOX/bin:$PATH" TMPDIR="$SANDBOX/tmp" TERM=dumb
  export GITHUB_TOKEN=fake-gh-secret CODEBERG_TOKEN=fake-cb-secret
  # shellcheck source=migrate.sh
  source ./migrate.sh
  interactive_terminal() { return 0; }
  # Model separate terminal reads. Python buffers piped stdin beyond the review.
  pick_repositories() {
    PICKER_SCREEN="$1" GITHUB_TOKEN="$GITHUB_TOKEN" "$PYTHON" -I "$SCRIPT_DIR/lib/picker.py" "$CODEBERG_LOGIN" <<< $'1\n2\nr\n'
  }
  main "$@"
)
reset_case
out="$(pick_test --tui --dry-run <<< $'1\n2\nr\n' 2>&1)" || fail 'line fallback preview failed'
[[ "$out" == *'Would create: 1'* && "$out" == *'Would skip:   1'* ]] || fail 'picker plan'
out="$(pick_test --pick <<< no 2>&1)" || fail 'selection cancellation'
! grep -Eq 'POST |push --prune|clone --bare' "$MOCK_EVENTS" || fail 'unconfirmed selection wrote'
out="$(pick_test --pick <<< 'migrate 2' 2>&1)" || fail 'confirmed picker batch'
[[ "$(grep -c 'push --prune' "$MOCK_EVENTS")" == 1 ]] || fail 'picker updated existing target'
check_no_secrets
reset_case
if out="$(run --pick </dev/null 2>&1)"; then fail 'picker accepted non-terminal input'; fi
[[ ! -s "$MOCK_EVENTS" ]] || fail 'refused picker contacted APIs'
pass 'picker fallback, plan, cancellation and create-only batch'

# 3. --check mode
reset_case
out="$(run --check 2>&1)" || fail '--check failed'
[[ "$out" == *'ghuser'* && "$out" == *'owner'* && "$out" == *'Check Passed'* ]] || fail '--check missing logins'
check_no_secrets
reset_case
if out="$(MOCK_GH_401=yes run --check 2>&1)"; then fail '--check accepted invalid GitHub token'; fi
[[ "$out" != *SECRET_BODY_LEAK* && "$out" == *'github.com/settings/tokens'* ]] || fail '--check leaked body or omitted hint'
pass '--check validates both tokens and gives actionable errors'

# 4. CLI errors & pre-validation before API calls
reset_case
if out="$(run 2>&1)"; then fail 'zero args accepted'; fi
[[ "$out" == *'No repositories specified'* ]] || fail 'missing 0-arg message'
if out="$(run --allow-existing --skip-existing owner/repo 2>&1)"; then fail 'conflicting flags accepted'; fi
for args in '--unknown' '--file' '--file /nonexistent/file.txt' ''; do
  reset_case
  # shellcheck disable=SC2086
  if out="$(run $args 2>&1)"; then fail "accepted invalid CLI args: $args"; fi
  ! grep -q 'https://' "$MOCK_EVENTS" || fail "API called on invalid CLI args: $args"
done
reset_case
if out="$(run 'owner/a owner/dup' 'owner/b owner/DUP' 2>&1)"; then fail 'case-insensitive duplicate targets accepted'; fi
! grep -q 'https://' "$MOCK_EVENTS" || fail 'API called despite duplicate targets'
pass 'CLI errors, conflicting flags, and case-insensitive duplicates fail before API calls'

fi

if group 3; then
# 5. Safe anchored URL normalization, arrow syntax, inline comments, line numbers
reset_case
printf 'https://github.com/owner/repo.git -> https://codeberg.org/owner/target/  # note\r\n' > "$SANDBOX/batch_url"
out="$(run --dry-run --file "$SANDBOX/batch_url" 2>&1)" || fail 'URL/arrow/inline-comment dry run failed'
grep -q 'api.github.com/repos/owner/repo' "$MOCK_EVENTS" || fail 'source URL not normalized'
grep -q 'api/v1/repos/owner/target' "$MOCK_EVENTS" || fail 'target URL not normalized'
reset_case
out="$(run --dry-run https://github.com/owner/repo.git 2>&1)" || fail 'single source URL dry run failed'
grep -q 'api/v1/repos/owner/repo' "$MOCK_EVENTS" || fail 'single source URL did not default the target path'
for bad_url in 'http://github.com/owner/repo' 'https://user:pass@github.com/owner/repo' \
  'https://github.com/owner/repo?x=1' 'https://github.com.evil.invalid/owner/repo' \
  'https://codeberg.org/owner/repo'; do
  reset_case
  if out="$(run --dry-run "$bad_url" 2>&1)"; then fail "accepted unsafe URL: $bad_url"; fi
done
reset_case
printf 'owner/ok\nbad entry extra\n' > "$SANDBOX/batch_ln"
if out="$(run --dry-run --file "$SANDBOX/batch_ln" 2>&1)"; then fail 'invalid batch line accepted'; fi
[[ "$out" == *'batch_ln:2'* ]] || fail 'missing line number in batch validation error'
pass 'URL normalization, arrow syntax, inline comments, and line numbers work safely'

# 6. Dry run & --skip-existing
reset_case
out="$(run --dry-run owner/repo 2>&1)" || fail 'dry run failed'
grep -q 'api.github.com/repos/owner/repo' "$MOCK_EVENTS" || fail 'dry run omitted GitHub lookup'
grep -q 'api/v1/repos/owner/repo' "$MOCK_EVENTS" || fail 'dry run omitted Codeberg lookup'
! grep -Eq 'POST|PATCH|clone|push' "$MOCK_EVENTS" || fail 'dry run mutated or used git'
[[ "$out" == *'Dry Run Completed'* && "$out" != *'All Migrations Completed'* ]] || fail 'dry run summary misleading'
check_no_secrets
pass 'dry-run checks both APIs without Git or POST and shows dry-run summary'

reset_case
out="$(run --skip-existing 'owner/private owner/existing' 2>&1)" || fail '--skip-existing failed'
! grep -Eq 'clone --bare|push --prune' "$MOCK_EVENTS" || fail 'Git ran for skipped repo'
[[ "$out" == *'Skipped: 1'* && "$out" == *'Warnings (1)'* && "$out" == *'PUBLIC target'* ]] || fail 'skip summary/warning missing'
reset_case
out="$(run --skip-existing 'owner/repo owner/halfdone' 2>&1)" || fail '--skip-existing failed on empty target'
! grep -Eq 'clone --bare|push --prune' "$MOCK_EVENTS" || fail 'Git ran for skipped empty target'
[[ "$out" == *'EMPTY target'* && "$out" == *'Warnings (1)'* ]] || fail 'missing empty target warning'
pass '--skip-existing skips existing targets and warns on private/public mismatch and empty targets'

reset_case
if out="$(run --allow-existing 'owner/private owner/ownerhidden' 2>&1)"; then
  fail 'private source accepted for a non-private target of a hidden owner'
fi
! grep -Eq 'clone --bare|push --prune' "$MOCK_EVENTS" || fail 'Git ran for a non-private target'
pass 'a hidden owner profile does not make a target private'

fi

if group 4; then
# 7. Existing destination & --allow-existing + unconditional GIT_ALLOW_PROTOCOL=https
reset_case
if out="$(run owner/existing 2>&1)"; then fail 'existing destination allowed without flag'; fi
grep -q 'api/v1/repos/owner/existing' "$MOCK_EVENTS" || fail 'destination was not checked'
! grep -Eq 'clone --bare|push --prune' "$MOCK_EVENTS" || fail 'Git ran despite refusal'
[[ "$out" == *'--dry-run --allow-existing'* ]] || fail 'missing copy-pasteable retry command'
check_no_secrets
pass 'existing destination requires explicit allow flag with retry hint'

reset_case
out="$( (export GIT_ALLOW_PROTOCOL=file; run --allow-existing owner/existing) 2>&1)" || fail 'allow-existing push failed'
grep -q 'push --prune --atomic' "$MOCK_EVENTS" || fail 'atomic push missing'
grep -q '+refs/heads/\*:refs/heads/\*' "$MOCK_EVENTS" || fail 'heads refspec missing'
grep -q '+refs/tags/\*:refs/tags/\*' "$MOCK_EVENTS" || fail 'tags refspec missing'
grep -qx 'PROTO=https' < <(grep -A1 'clone --bare' "$MOCK_EVENTS") || fail 'clone did not force GIT_ALLOW_PROTOCOL=https'
grep -qx 'PROTO=https' < <(grep -A1 'push --prune --atomic' "$MOCK_EVENTS") || fail 'push did not force GIT_ALLOW_PROTOCOL=https'
check_no_secrets
pass 'allow-existing uses atomic heads/tags refspecs and forces GIT_ALLOW_PROTOCOL=https'

# 8. Privacy preservation on create + default_branch PATCH + PATCH warning
reset_case
out="$(run 'owner/private owner/missing' 2>&1)" || fail 'creation migration failed'
grep -q 'POST .*"private":true' "$MOCK_EVENTS" || fail 'private source was not created private'
grep -q 'PATCH .*"default_branch":"develop"' "$MOCK_EVENTS" || fail 'default branch PATCH missing'
check_no_secrets
reset_case
out="$(MOCK_PATCH_FAIL=yes run 'owner/private owner/missing' 2>&1)" || fail 'PATCH failure aborted migration'
[[ "$out" == *'Could not update default branch'* && "$out" == *'Warnings (1)'* ]] || fail 'missing PATCH warning roll-up'
pass 'creation preserves private setting, sets default branch, and rolls up PATCH warnings'

reset_case
out="$(run 'owner/repo owner/missing' 2>&1)" || fail 'public creation migration failed'
grep -q 'POST .*"private":false' "$MOCK_EVENTS" || fail 'public source creation payload missing'
! grep -q '"private":true' "$MOCK_EVENTS" || fail 'public source became private'
check_no_secrets
pass 'creation preserves public setting'

# 9. Default branch mismatch warning & LFS warning
reset_case
out="$(run --allow-existing 'owner/develop owner/existing' 2>&1)" || fail 'existing develop failed'
[[ "$out" == *'Default branch differs'* && "$out" == *'Warnings (1)'* ]] || fail 'missing default branch mismatch warning'
reset_case
out="$(MOCK_LFS=yes run 'owner/repo owner/missing' 2>&1)" || fail 'LFS repo migration failed'
[[ "$out" == *'Git LFS attributes detected'* && "$out" == *'Warnings (1)'* ]] || fail 'missing LFS warning'
pass 'warns and rolls up default_branch mismatch and Git LFS attributes'

fi

if group 5; then
# 10. Empty source repo & for-each-ref failure
reset_case
out="$(EMPTY_REPO=yes run 'owner/repo owner/missing' 2>&1)" || fail 'empty repo create failed'
grep -q 'POST .*"private":false' "$MOCK_EVENTS" || fail 'empty repo not created'
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'empty repo attempted push'
reset_case
if out="$(EMPTY_REPO=yes run --allow-existing 'owner/repo owner/existing' 2>&1)"; then
  fail 'empty source allowed to prune existing target'
fi
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'pushed empty source to existing target'
reset_case
if out="$(FAIL_FOREACH=yes run 'owner/repo owner/missing' 2>&1)"; then
  fail 'for-each-ref failure was masked as empty repo'
fi
! grep -q 'POST ' "$MOCK_EVENTS" || fail 'created target despite for-each-ref failure'
pass 'empty source handled safely and for-each-ref failure aborts without creating target'

# 11. Batch continue-on-error + stderr pasteable retry list + cleanup
reset_case
printf 'owner/failgh owner/custom\r\nowner/repo owner/missing' > "$SANDBOX/batch"
if out="$(run --file "$SANDBOX/batch" 2>&1)"; then fail 'batch with failed repo returned success'; fi
grep -q 'api.github.com/repos/owner/repo' "$MOCK_EVENTS" || fail 'batch stopped after first failure'
grep -q 'push --prune --atomic' "$MOCK_EVENTS" || fail 'second migration failed'
[[ "$out" == *'owner/failgh owner/custom'* ]] || fail 'retry list missing pasteable source target entry'
check_no_secrets
[[ -z "$(ls -A "$SANDBOX/tmp")" ]] || fail 'temporary directories remain'
pass 'batch continues after error, prints pasteable retry entry, protects secrets, and cleans up'

fi

if group 6; then
# 12. Invalid entries & HTTP errors (including curl fail, max-filesize, invalid status, empty body)
for entry in 'owner/private owner/existing' 'owner/invalid' 'owner/broken' 'owner/error' \
  'owner/repo other/missing' 'owner/repo owner/repo extra' '../repo' '-owner/repo' \
  'owner/-repo' 'owner/repo.git' 'owner/repo.GIT' 'owner/a..b'; do
  reset_case
  if out="$(run --allow-existing "$entry" 2>&1)"; then fail "accepted $entry"; fi
  ! grep -Eq 'POST|push --prune' "$MOCK_EVENTS" || fail "unsafe write for $entry"
  check_no_secrets
done
pass 'invalid entries and unsafe paths are rejected without writes'
fi

if group 7; then
for pair in 'status301:renamed or moved' 'status401:expired' 'status403:scopes' 'status429:Rate limit'; do
  slug="${pair%%:*}"
  hint="${pair#*:}"
  reset_case
  if out="$(run "owner/${slug}" 2>&1)"; then fail "accepted $slug"; fi
  [[ "$out" == *"$hint"* && "$out" != *SECRET_BODY_LEAK* ]] || fail "bad hint or body leak for $slug"
done
for pair in '403:write:user + write:repository' '409:already exists' '413:quota' '422:invalid or reserved'; do
  code="${pair%%:*}"
  hint="${pair#*:}"
  reset_case
  if out="$(MOCK_CREATE_CODE="$code" run 'owner/repo owner/missing' 2>&1)"; then fail "accepted $code create"; fi
  [[ "$out" == *"$hint"* && "$out" != *SECRET_BODY_LEAK* ]] || fail "bad $code create hint"
done
for flag in MOCK_CURL_FAIL MOCK_CURL_MAXSIZE MOCK_BAD_STATUS MOCK_EMPTY_BODY; do
  reset_case
  if out="$(env "$flag=yes" bash -c "cd '$SANDBOX/app' && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH='$SANDBOX/bin:$PATH' GITHUB_TOKEN=fake-gh-secret CODEBERG_TOKEN=fake-cb-secret TMPDIR='$SANDBOX/tmp' bash ./migrate.sh --dry-run owner/repo" 2>&1)"; then
    fail "accepted $flag"
  fi
done
pass 'HTTP hints, curl errors, max-filesize, invalid status, and empty body handled safely'

# 13. TOCTOU checks (source public->private AND target private->public)
reset_case
if out="$(run 'owner/srcflip owner/missing' 2>&1)"; then fail 'source visibility flip ignored'; fi
! grep -Eq 'POST|push --prune' "$MOCK_EVENTS" || fail 'created or pushed after source became private'
reset_case
if out="$(run --allow-existing 'owner/private owner/changing' 2>&1)"; then fail 'target visibility change ignored'; fi
grep -q 'clone --bare' "$MOCK_EVENTS" || fail 'expected a clone before target changed'
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'target visibility change allowed a push'
pass 'source and target visibility TOCTOU changes block creation and push'

fi

if group 8; then
# 14. Post-create validation failure, push failure, raw + Base64 + glob redaction
reset_case
if out="$(BAD_CREATE=yes run 'owner/internal owner/missing' 2>&1)"; then fail 'wrong target accepted'; fi
grep -q 'POST .*"private":true' "$MOCK_EVENTS" || fail 'internal repository exposed'
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'pushed to mismatched target'
[[ "$out" == *'HTTP 201'* && "$out" == *'--allow-existing'* ]] || fail 'lost HTTP 201 warning on bad create response'

reset_case
if out="$(FAIL_PUSH=yes run 'owner/repo owner/missing' 2>&1)"; then fail 'push error ignored'; fi
[[ -z "$(ls -A "$SANDBOX/tmp")" ]] || fail 'failed push left temporary clone'
[[ "$out" == *'simulated failure: [REDACTED]'* && "$out" == *'--allow-existing'* ]] || fail 'failed push did not redact or warn'
check_no_secrets

reset_case
if out="$(FAIL_PUSH_B64=yes run 'owner/repo owner/missing' 2>&1)"; then fail 'b64 push error ignored'; fi
[[ "$out" == *'Authorization: Basic [REDACTED]'* ]] || fail 'Base64 Basic Auth was not redacted'
check_no_secrets

reset_case
if out="$(FAIL_PUSH=yes TEST_CB_TOKEN='tok*[secret]' run 'owner/repo owner/missing' 2>&1)"; then fail 'glob token push error ignored'; fi
[[ "$out" == *'simulated failure: [REDACTED]'* ]] || fail 'glob-char token not redacted'
check_no_secrets
pass 'post-create HTTP 201 warning and raw/Base64/glob token redaction work'

# 15. .env parser hardening (CRLF, BOM, trailing space, last-wins, malformed quotes, symlink, control/non-ASCII)
reset_case
"$PYTHON_BIN" -I - "$SANDBOX/app/.env" <<'PY'
import sys
open(sys.argv[1], "wb").write(
    b"\xef\xbb\xbf# comment\r\n"
    b"PATH=invalid\r\n"
    b"exportGITHUB_TOKEN=nope\r\n"
    b'GITHUB_TOKEN = "first-token"  \r\n'
    b'export GITHUB_TOKEN="fake-gh-secret"  \r\n'
    b"CODEBERG_TOKEN='fake-cb-secret'  \r\n"
)
PY
out="$(cd "$SANDBOX/app" && LOG_AUTH_MATCH=yes env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)" || fail 'BOM/CRLF/.env parser failed'
grep -qx 'AUTH_GH_OK' "$MOCK_EVENTS" || fail 'last-wins token was not actually sent'

reset_case
printf 'GITHUB_TOKEN="a"b"\nCODEBERG_TOKEN=fake-cb-secret\n' > "$SANDBOX/app/.env"
if out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)"; then
  fail 'malformed quoted token accepted'
fi
reset_case
"$PYTHON_BIN" -I - "$SANDBOX/app/.env" <<'PY'
import sys
open(sys.argv[1], "wb").write(b"GITHUB_TOKEN=bad\x01tok\nCODEBERG_TOKEN=fake-cb-secret\n")
PY
if out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)"; then
  fail 'control char token accepted'
fi
reset_case
"$PYTHON_BIN" -I - "$SANDBOX/app/.env" <<'PY'
import sys
open(sys.argv[1], "wb").write(b"GITHUB_TOKEN=caf\xc3\xa9\nCODEBERG_TOKEN=fake-cb-secret\n")
PY
if out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)"; then
  fail 'non-ASCII token accepted'
fi
reset_case
ln -s "$ROOT/.env.example" "$SANDBOX/app/.env" 2>/dev/null || true
if [[ -L "$SANDBOX/app/.env" ]]; then
  if out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)"; then
    fail 'migrate.sh accepted symlinked .env'
  fi
fi
pass '.env parser handles BOM/CRLF/trailing-space/last-wins and rejects bad quotes, control, non-ASCII, and symlinks'

# 16. API request reuse & SCRIPT_DIR resolution
reset_case
out="$(run --dry-run owner/repo owner/second owner/third 2>&1)" || fail 'batch preflight failed'
[[ "$(grep -c '/api/v1/user$' "$MOCK_EVENTS")" == 1 ]] || fail 'account lookup was repeated'
[[ "$(grep -c 'https://' "$MOCK_EVENTS")" == 7 ]] || fail 'unexpected API request count'
(
  cd "$SANDBOX"
  # shellcheck source=migrate.sh
  source "$SANDBOX/app/migrate.sh"
  [[ "$SCRIPT_DIR" == "$SANDBOX/app" ]] || exit 1
) || fail 'SCRIPT_DIR did not resolve via BASH_SOURCE'
pass 'batch shares account lookup (7 API calls) and SCRIPT_DIR resolves when sourced'

fi

if group 9; then
# 17. Real Git offline mirror tests (via test-only git shim enabling file transport)
reset_case
cat > "$SANDBOX/realgit/git" <<'SHIM_GIT'
#!/usr/bin/env bash
export GIT_ALLOW_PROTOCOL=file
if [[ " $* " == *' clone --bare '* ]]; then
  "$REAL_GIT" "$@" || exit $?
  refs=$("$REAL_GIT" -C "${!#}" for-each-ref --format='%(refname)' refs/pull)
  [[ -z "$refs" ]] || { printf 'Unexpected pull request refs in clone\\n' >&2; exit 1; }
  exit 0
fi
exec "$REAL_GIT" "$@"
SHIM_GIT
chmod +x "$SANDBOX/realgit/git"
cp "$SANDBOX/bin/curl" "$SANDBOX/realgit/curl"
run_realgit() {
  (cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/realgit:$PATH" \
    GITHUB_TOKEN='fake-gh-secret' CODEBERG_TOKEN='fake-cb-secret' \
    TMPDIR="$SANDBOX/tmp" bash ./migrate.sh "$@")
}
export HOME="$SANDBOX" XDG_CONFIG_HOME="$SANDBOX" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$SANDBOX/.gitconfig"
"$REAL_GIT" init -q -b main "$SANDBOX/source"
printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$SANDBOX/source/.gitattributes"
"$REAL_GIT" -C "$SANDBOX/source" add .gitattributes
"$REAL_GIT" -C "$SANDBOX/source" -c user.name=Test -c user.email=test@example.invalid commit -qm initial
"$REAL_GIT" -C "$SANDBOX/source" branch topic
"$REAL_GIT" -C "$SANDBOX/source" tag v1
orphan=$(printf 'tag-only object' | "$REAL_GIT" -C "$SANDBOX/source" hash-object -w --stdin)
"$REAL_GIT" -C "$SANDBOX/source" -c user.name=Test -c user.email=test@example.invalid tag -am 'Tag-only object' orphan "$orphan"
"$REAL_GIT" -C "$SANDBOX/source" update-ref refs/pull/1/head refs/heads/main
"$REAL_GIT" init -q --bare "$SANDBOX/target"
"$REAL_GIT" -C "$SANDBOX/source" push -q "$SANDBOX/target" refs/heads/main:refs/pull/99/head
"$REAL_GIT" -C "$SANDBOX/target" config receive.hideRefs refs/pull
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" "url.$SANDBOX/source.insteadOf" https://github.com/owner/repo.git
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" "url.$SANDBOX/target.insteadOf" https://codeberg.org/owner/missing.git
out="$(run_realgit 'owner/repo owner/missing' 2>&1)" || fail 'real Git mirror with refs/pull failed'
[[ "$out" == *'Git LFS attributes detected'* ]] || fail 'real Git LFS check did not detect .gitattributes'
[[ "$("$REAL_GIT" -C "$SANDBOX/source" for-each-ref refs/heads refs/tags)" == "$("$REAL_GIT" -C "$SANDBOX/target" for-each-ref refs/heads refs/tags)" ]] ||
  fail 'mirrored branches/tags differ'
"$REAL_GIT" -C "$SANDBOX/target" show-ref --verify --quiet refs/pull/99/head || fail 'target hidden ref was deleted'
! "$REAL_GIT" -C "$SANDBOX/target" show-ref --verify --quiet refs/pull/1/head || fail 'source hidden ref was pushed'
pass 'real Git mirrors branches/tags, ignores hidden refs/pull/*, and detects LFS .gitattributes'

# Atomic rollback via --allow-existing against an existing target.
"$REAL_GIT" -C "$SANDBOX/source" branch blocked
"$REAL_GIT" -C "$SANDBOX/source" tag v2
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'test "$1" != refs/heads/blocked' > "$SANDBOX/target/hooks/update"
chmod +x "$SANDBOX/target/hooks/update"
before=$("$REAL_GIT" -C "$SANDBOX/target" show-ref)
if out="$(run_realgit --allow-existing 'owner/repo owner/missing' 2>&1)"; then fail 'rejected branch ignored'; fi
[[ "$("$REAL_GIT" -C "$SANDBOX/target" show-ref)" == "$before" ]] || fail 'partial mirror'
pass 'real Git atomic push leaves all refs intact on rejection'

# 18. Credential helper protocol hardening
(
  # shellcheck source=migrate.sh
  source "$SANDBOX/app/migrate.sh"
  result=$(printf 'protocol=https\nhost=github.com\n\n' |
    authenticated_git github.com x-access-token fake-gh-secret credential fill)
  [[ "$result" == *'password=fake-gh-secret'* ]] || exit 1
  if printf 'protocol=https\nhost=unexpected.invalid\n\n' |
    authenticated_git github.com x-access-token fake-gh-secret credential fill >/dev/null 2>&1; then
    exit 1
  fi
  if printf 'protocol=http\nhost=github.com\n\n' |
    authenticated_git github.com x-access-token fake-gh-secret credential fill >/dev/null 2>&1; then
    exit 1
  fi
  if printf '\n' | protocol=https host=github.com \
    authenticated_git github.com x-access-token fake-gh-secret credential fill >/dev/null 2>&1; then
    exit 1
  fi
) || fail 'credential helper hardening check failed'
pass 'credential helper enforces https, host, and ignores inherited env vars'

fi

if group 10; then
# 19. Milestone 1: --check is exclusive and dry-run renders mismatch before refusal.
reset_case
if out="$(run --check --dry-run 2>&1)"; then fail '--check accepted migration flags'; fi
! grep -q 'https://' "$MOCK_EVENTS" || fail '--check flag validation happened after API calls'
reset_case
if out="$(run --dry-run 'owner/develop owner/existing' 2>&1)"; then fail 'dry run silently authorized an update'; fi
[[ "$out" == *'Default branch differs'* ]] || fail 'dry-run omitted default branch mismatch'
if out="$(run --dry-run 'owner/repo owner/existing' 2>&1)"; then fail 'dry-run authorized existing destination'; fi
pass '--check rejects migration flags and dry-run shows branch mismatch before refusal'

# Guided edit must collect a replacement destination, then confirm only that path.
reset_case
out="$(guided <<< $'owner/repo\n\nedit\nowner/missing\nowner/missing' 2>&1)" || fail 'guided edit flow failed'
grep -q 'api/v1/repos/owner/missing' "$MOCK_EVENTS" || fail 'edited target was not looked up'
grep -q 'POST .*"name":"missing"' "$MOCK_EVENTS" || fail 'edited target was not created'
! grep -q 'api/v1/repos/owner/existing' "$MOCK_EVENTS" || fail 'unexpected original destination lookup'
reset_case
out="$(guided <<< $'owner/develop\nowner/existing\nedit\nowner/missing\nowner/missing' 2>&1)" || fail 'guided edit after warning failed'
[[ "$out" != *'Warnings ('* ]] || fail 'summary kept a warning about the abandoned target'
pass 'guided edit refreshes and confirms the replacement target'

# All skips get an explicit zero-work summary. Retry output never overwrites prior runs.
reset_case
out="$(run --skip-existing 'owner/repo owner/existing' 2>&1)" || fail 'all-skipped batch failed'
[[ "$out" == *'No repositories migrated'* ]] || fail 'all-skipped batch lacks zero-work headline'

reset_case
retry="$SANDBOX/retry list.txt"
printf 'keep this line\n' > "$retry"
if out="$(run --retry-file "$retry" owner/failgh 2>&1)"; then fail 'accepted existing retry file'; fi
[[ "$(cat "$retry")" == 'keep this line' && ! -s "$MOCK_EVENTS" ]] || fail 'existing retry file not protected'
retry="$SANDBOX/new retry.txt"
if out="$(run --retry-file "$retry" 'owner/failgh owner/custom' 'owner/repo owner/missing' 2>&1)"; then
  fail 'retry-file batch with failure returned success'
fi
[[ "$(cat "$retry")" == 'owner/failgh owner/custom' ]] || fail 'retry file overwrote or included successful entries'
pass 'all-skipped summary and exclusive retry file contain accurate results'

# 20. Python unit tests for lib/ (show output on failure)
"$PYTHON_BIN" -I -m unittest discover -s "$ROOT/tests" -p 'test_*.py' || fail 'Python unit tests failed'
pass 'Python unit tests pass'
fi
