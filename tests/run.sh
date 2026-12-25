#!/usr/bin/env bash
# Offline regression tests for migrate.sh and init.sh.
# API calls are mocked. Git uses mocks and local repositories with network
# protocols disabled.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/gh2cb_test_XXXXXX")"
trap 'rm -rf "$SANDBOX"' EXIT
mkdir -p "$SANDBOX/bin" "$SANDBOX/app" "$SANDBOX/tmp"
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
export PYTHON_BIN

out=""
fail() { printf '%s\n' "${out:-}" >&2; printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$*"; }
reset_case() {
  export MOCK_EVENTS="$SANDBOX/events"
  : > "$MOCK_EVENTS"
  rm -f "$SANDBOX/app/.env"
}
check_no_secrets() {
  if grep -Eq 'fake-(gh|cb)-secret|tok\*\[secret\]' "$MOCK_EVENTS" 2>/dev/null; then
    fail 'credentials appeared in mocked argv/events'
  fi
  if [[ "${out:-}" == *fake-gh-secret* || "${out:-}" == *fake-cb-secret* || "${out:-}" == *'tok*[secret]'* ]]; then
    fail 'credentials appeared in output'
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
printf '%s\n' "$*" >> "$MOCK_EVENTS"
body=''; code=200; url="${!#}"; payload=''; method='GET'
headers=''
while (($#)); do
  case "$1" in
    -d) payload="$2"; shift 2;;
    -o) shift 2;;
    -w) shift 2;;
    -H) [[ "${2:-}" == '@-' ]] && headers="$(cat)"; shift 2;;
    -X) method="$2"; shift 2;;
    *) shift;;
  esac
done
[[ "$headers" == 'Authorization: token '* ]] || exit 22
if [[ "${MOCK_CURL_FAIL:-}" == yes ]]; then
  exit 7
fi
if [[ "$url" == *api.github.com/repos/* ]]; then
  repo="${url##*/repos/}"
  if [[ "$url" == *status301* ]]; then code=301; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *status401* ]]; then code=401; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *status403* ]]; then code=403; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *status429* ]]; then code=429; body='{"message":"SECRET_BODY_LEAK"}';
  elif [[ "$url" == *failgh* ]]; then code=404; body='{"message":"Not Found"}';
  elif [[ "$url" == *invalid* ]]; then body='{"full_name":"owner/invalid","parent":{"private":false}}';
  elif [[ "$url" == *internal* ]]; then body='{"full_name":"owner/internal","private":false,"visibility":"internal","default_branch":"main"}';
  elif [[ "$url" == *broken* ]]; then body='{';
  elif [[ "$url" == *private* ]]; then body='{"full_name":"owner/private","private":true,"default_branch":"develop"}';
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
    code=200; body='{"ok":true}'
  else
    code=404
    [[ "$url" == *error* ]] && code=503
    if [[ "$url" == *changing ]]; then
      code=200
      body='{"full_name":"owner/changing","private":true,"default_branch":"main"}'
      if grep -q 'clone --mirror' "$MOCK_EVENTS"; then
        body='{"full_name":"owner/changing","private":false,"default_branch":"main"}'
      fi
    fi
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
case " $* " in
  *' clone --mirror '*) mkdir -p "${!#}";;
  *' for-each-ref --format=%(refname) refs/heads '*)
    if [[ "${EMPTY_REPO:-}" != yes ]]; then
      printf 'refs/heads/main\nrefs/heads/develop\n'
    fi
    ;;
  *' for-each-ref refs/heads refs/tags '*)
    if [[ "${EMPTY_REPO:-}" != yes ]]; then
      printf '0000000000000000000000000000000000000000 commit\trefs/heads/main\n'
      printf '0000000000000000000000000000000000000000 commit\trefs/heads/develop\n'
    fi
    ;;
  *' grep -q filter=lfs '*)
    [[ "${MOCK_LFS:-}" == yes ]] && exit 0
    exit 1
    ;;
  *' show-ref --verify --quiet '*)
    exit 0
    ;;
  *' push --prune --atomic '*)
    if [[ "${FAIL_PUSH:-}" == yes ]]; then
      printf 'simulated failure: %s' "$MIRROR_TOKEN" >&2
      exit 1
    fi
    ;;
esac
MOCK_GIT
chmod +x "$SANDBOX/bin/git"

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

# Missing lib/metadata.py in init.sh
mv "$SANDBOX/app/lib/metadata.py" "$SANDBOX/metadata.py.bak"
if out="$(bash "$SANDBOX/app/init.sh" 2>&1)"; then fail 'init.sh accepted missing metadata.py'; fi
mv "$SANDBOX/metadata.py.bak" "$SANDBOX/app/lib/metadata.py"
pass 'init.sh fails when lib/metadata.py is missing'

# 2. Help, version, NO_COLOR
reset_case
out="$(NO_COLOR=1 bash "$SANDBOX/app/migrate.sh" --help 2>&1)" || fail 'help failed'
[[ "$out" != *$'\033'* && "$out" != *'\033'* ]] || fail 'help emitted ANSI escape codes'
out="$(bash "$SANDBOX/app/migrate.sh" --version 2>&1)" || fail 'version failed'
[[ "$out" == migrate.sh\ v* ]] || fail 'unexpected version output'
pass 'help and version output are clean without ANSI escapes'

# 3. CLI errors & pre-validation before API calls
for args in '--unknown' '--file' '--file /nonexistent/file.txt' ''; do
  reset_case
  # shellcheck disable=SC2086
  if out="$(run $args 2>&1)"; then fail "accepted invalid CLI args: $args"; fi
  ! grep -q 'https://' "$MOCK_EVENTS" || fail "API called on invalid CLI args: $args"
done
reset_case
if out="$(run 'owner/a owner/dup' 'owner/b owner/dup' 2>&1)"; then fail 'duplicate targets accepted'; fi
! grep -q 'https://' "$MOCK_EVENTS" || fail 'API called despite duplicate targets'
pass 'CLI errors and duplicate destinations fail before API calls'

# 4. Dry run
reset_case
out="$(run --dry-run owner/repo 2>&1)" || fail 'dry run failed'
grep -q 'api.github.com/repos/owner/repo' "$MOCK_EVENTS" || fail 'dry run omitted GitHub lookup'
grep -q 'api/v1/repos/owner/repo' "$MOCK_EVENTS" || fail 'dry run omitted Codeberg lookup'
! grep -Eq 'POST|PATCH|clone|push' "$MOCK_EVENTS" || fail 'dry run mutated or used git'
[[ "$out" == *'Dry Run Completed'* && "$out" != *'All Migrations Completed'* ]] || fail 'dry run summary misleading'
check_no_secrets
pass 'dry-run checks both APIs without Git or POST and shows dry-run summary'

# 5. Existing destination & --allow-existing
reset_case
if out="$(run owner/existing 2>&1)"; then fail 'existing destination allowed without flag'; fi
grep -q 'api/v1/repos/owner/existing' "$MOCK_EVENTS" || fail 'destination was not checked'
! grep -Eq 'clone --mirror|push --prune' "$MOCK_EVENTS" || fail 'Git ran despite refusal'
check_no_secrets
pass 'existing destination requires explicit allow flag'

reset_case
out="$(run --allow-existing owner/existing 2>&1)" || fail 'allow-existing push failed'
grep -q 'push --prune --atomic' "$MOCK_EVENTS" || fail 'atomic push missing'
grep -q '+refs/heads/\*:refs/heads/\*' "$MOCK_EVENTS" || fail 'heads refspec missing'
grep -q '+refs/tags/\*:refs/tags/\*' "$MOCK_EVENTS" || fail 'tags refspec missing'
check_no_secrets
pass 'allow-existing uses explicit atomic heads/tags refspecs'

# 6. Privacy preservation on create + default_branch PATCH
reset_case
out="$(run 'owner/private owner/missing' 2>&1)" || fail 'creation migration failed'
grep -q 'POST .*"private":true' "$MOCK_EVENTS" || fail 'private source was not created private'
grep -q 'PATCH .*"default_branch":"develop"' "$MOCK_EVENTS" || fail 'default branch PATCH missing'
check_no_secrets
pass 'creation preserves private setting and sets default branch'

reset_case
out="$(run 'owner/repo owner/missing' 2>&1)" || fail 'public creation migration failed'
grep -q 'POST .*"private":false' "$MOCK_EVENTS" || fail 'public source creation payload missing'
! grep -q '"private":true' "$MOCK_EVENTS" || fail 'public source became private'
check_no_secrets
pass 'creation preserves public setting'

# 7. Default branch mismatch warning on existing target
reset_case
out="$(run --allow-existing 'owner/develop owner/existing' 2>&1)" || fail 'existing develop failed'
[[ "$out" == *'Default branch differs'* ]] || fail 'missing default branch mismatch warning'
pass 'existing target warns when default branch differs'

# 8. LFS warning
reset_case
out="$(MOCK_LFS=yes run 'owner/repo owner/missing' 2>&1)" || fail 'LFS repo migration failed'
[[ "$out" == *'Git LFS attributes detected'* ]] || fail 'missing LFS warning'
pass 'warns when Git LFS attributes are detected'

# 9. Empty source repo behavior
reset_case
out="$(EMPTY_REPO=yes run 'owner/repo owner/missing' 2>&1)" || fail 'empty repo create failed'
grep -q 'POST .*"private":false' "$MOCK_EVENTS" || fail 'empty repo not created'
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'empty repo attempted push'
pass 'empty source creates empty destination without pushing'

reset_case
if out="$(EMPTY_REPO=yes run --allow-existing 'owner/repo owner/existing' 2>&1)"; then
  fail 'empty source allowed to prune existing target'
fi
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'pushed empty source to existing target'
pass 'empty source refuses to prune existing destination'

# 10. Batch continue-on-error + exit 1 + cleanup + secret check
reset_case
printf 'owner/failgh\r\nowner/repo owner/missing' > "$SANDBOX/batch"
if out="$(run --file "$SANDBOX/batch" 2>&1)"; then fail 'batch with failed repo returned success'; fi
grep -q 'api.github.com/repos/owner/repo' "$MOCK_EVENTS" || fail 'batch stopped after first failure'
grep -q 'push --prune --atomic' "$MOCK_EVENTS" || fail 'second migration failed'
check_no_secrets
[[ -z "$(ls -A "$SANDBOX/tmp")" ]] || fail 'temporary directories remain'
pass 'batch returns failure, continues after error, protects secrets, and cleans up'

# 11. Invalid entries
for entry in 'owner/private owner/existing' 'owner/invalid' 'owner/broken' 'owner/error' \
  'owner/repo other/missing' 'owner/repo owner/repo extra' '../repo' '-owner/repo' \
  'owner/-repo' 'owner/repo.git' 'owner/a..b'; do
  reset_case
  if out="$(run --allow-existing "$entry" 2>&1)"; then fail "accepted $entry"; fi
  ! grep -Eq 'POST|push --prune' "$MOCK_EVENTS" || fail "unsafe write for $entry"
  check_no_secrets
  pass "rejected $entry"
done

# 12. HTTP error hints without leaking response body
for pair in 'status301:renamed or moved' 'status401:expired' 'status403:permissions' 'status429:Rate limit'; do
  slug="${pair%%:*}"
  hint="${pair#*:}"
  reset_case
  if out="$(run "owner/${slug}" 2>&1)"; then fail "accepted $slug"; fi
  [[ "$out" == *"$hint"* && "$out" != *SECRET_BODY_LEAK* ]] || fail "bad hint or body leak for $slug"
done
for pair in '403:write:user and write:repository' '409:already exists' '413:quota' '422:invalid or reserved'; do
  code="${pair%%:*}"
  hint="${pair#*:}"
  reset_case
  if out="$(MOCK_CREATE_CODE="$code" run 'owner/repo owner/missing' 2>&1)"; then fail "accepted $code create"; fi
  [[ "$out" == *"$hint"* && "$out" != *SECRET_BODY_LEAK* ]] || fail "bad $code create hint"
done
pass 'HTTP status hints are actionable and never print untrusted response bodies'

# 13. Missing credentials & .env parser edge cases
reset_case
if out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh owner/repo 2>&1)"; then
  fail 'missing credentials accepted'
fi
pass 'missing credentials fail'

reset_case
if out="$(run --allow-existing 'owner/private owner/changing' 2>&1)"; then fail 'visibility change ignored'; fi
grep -q 'clone --mirror' "$MOCK_EVENTS" || fail 'expected a clone before target changed'
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'visibility change allowed a push'
pass 'destination visibility change during clone blocks a push'

reset_case
if out="$(BAD_CREATE=yes run 'owner/internal owner/missing' 2>&1)"; then fail 'wrong target accepted'; fi
grep -q 'POST .*"private":true' "$MOCK_EVENTS" || fail 'internal repository exposed'
! grep -q 'push --prune' "$MOCK_EVENTS" || fail 'pushed to mismatched target'
pass 'internal source stays private and mismatched creation is rejected'

reset_case
if out="$(FAIL_PUSH=yes run 'owner/repo owner/missing' 2>&1)"; then fail 'push error ignored'; fi
grep -q 'push --prune --atomic' "$MOCK_EVENTS" || fail 'did not reach push'
[[ -z "$(ls -A "$SANDBOX/tmp")" ]] || fail 'failed push left temporary clone'
[[ "$out" == *'simulated failure: [REDACTED]'* && "$out" == *'requires --allow-existing'* ]] ||
  fail 'failed push did not redact or warn about created repository'
check_no_secrets
pass 'failed push after create propagates, redacts, cleans up, and warns about retry'

reset_case
if out="$(FAIL_PUSH=yes TEST_CB_TOKEN='tok*[secret]' run 'owner/repo owner/missing' 2>&1)"; then fail 'glob token push error ignored'; fi
[[ "$out" == *'simulated failure: [REDACTED]'* ]] || fail 'glob-char token not redacted'
check_no_secrets
pass 'redacts tokens containing glob characters'

reset_case
printf '# comment\r\nPATH=invalid\r\nGITHUB_TOKEN = "first-token"\r\nexport GITHUB_TOKEN="fake-gh-secret"\r\nCODEBERG_TOKEN=fake-cb-secret' > "$SANDBOX/app/.env"
out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)" || fail 'CRLF/.env parser failed'
pass 'restricted .env parser supports CRLF, comments, export, spaces, and last-wins'

reset_case
"$PYTHON_BIN" -I -c 'open(r"'"$SANDBOX"'/app/.env","wb").write(b"GITHUB_TOKEN=bad\x01tok\nCODEBERG_TOKEN=fake-cb-secret\n")'
if out="$(cd "$SANDBOX/app" && env -u GITHUB_TOKEN -u CODEBERG_TOKEN PATH="$SANDBOX/bin:$PATH" bash ./migrate.sh --dry-run owner/repo 2>&1)"; then
  fail 'control char token accepted'
fi
pass '.env parser rejects control characters in tokens'

# 14. API request reuse
reset_case
out="$(run --dry-run owner/repo owner/second owner/third 2>&1)" || fail 'batch preflight failed'
[[ "$(grep -c '/api/v1/user$' "$MOCK_EVENTS")" == 1 ]] || fail 'account lookup was repeated'
[[ "$(grep -c 'https://' "$MOCK_EVENTS")" == 7 ]] || fail 'unexpected API request count'
pass 'three dry runs share one account lookup (7 API calls)'

# 15. Sourcing migrate.sh from another cwd resolves SCRIPT_DIR properly
(
  cd "$SANDBOX"
  # shellcheck source=migrate.sh
  source "$SANDBOX/app/migrate.sh"
  [[ "$SCRIPT_DIR" == "$SANDBOX/app" ]] || { printf 'BAD SCRIPT_DIR: %s\n' "$SCRIPT_DIR" >&2; exit 1; }
)
pass 'SCRIPT_DIR resolves via BASH_SOURCE when sourced from another directory'

# 16. Real Git offline mirror tests (including refs/pull/* hidden refs and atomic rollback)
reset_case
rm "$SANDBOX/bin/git"
export HOME="$SANDBOX" XDG_CONFIG_HOME="$SANDBOX" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$SANDBOX/.gitconfig" GIT_ALLOW_PROTOCOL=file
git init -q -b main "$SANDBOX/source"
git -C "$SANDBOX/source" -c user.name=Test -c user.email=test@example.invalid \
  commit --allow-empty -qm initial
git -C "$SANDBOX/source" branch topic
git -C "$SANDBOX/source" tag v1
# Simulate GitHub read-only PR ref on source.
git -C "$SANDBOX/source" update-ref refs/pull/1/head refs/heads/main
git init -q --bare "$SANDBOX/target"
# Simulate Forgejo/Codeberg owning its own PR ref and hiding refs/pull/*.
git -C "$SANDBOX/source" push -q "$SANDBOX/target" refs/heads/main:refs/pull/99/head
git -C "$SANDBOX/target" config receive.hideRefs refs/pull
git config --file "$GIT_CONFIG_GLOBAL" "url.$SANDBOX/source.insteadOf" https://github.com/owner/repo.git
git config --file "$GIT_CONFIG_GLOBAL" "url.$SANDBOX/target.insteadOf" https://codeberg.org/owner/missing.git
out="$(run 'owner/repo owner/missing' 2>&1)" || fail 'local mirror with refs/pull failed'
[[ "$(git -C "$SANDBOX/source" for-each-ref refs/heads refs/tags)" == "$(git -C "$SANDBOX/target" for-each-ref refs/heads refs/tags)" ]] ||
  fail 'mirrored branches/tags differ'
git -C "$SANDBOX/target" show-ref --verify --quiet refs/pull/99/head || fail 'target hidden ref was deleted'
! git -C "$SANDBOX/target" show-ref --verify --quiet refs/pull/1/head || fail 'source hidden ref was pushed'
pass 'real Git mirrors branches/tags and ignores hidden refs/pull/*'

# A rejected branch must leave the tag and other branches untouched.
git -C "$SANDBOX/source" branch blocked
git -C "$SANDBOX/source" tag v2
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'test "$1" != refs/heads/blocked' > "$SANDBOX/target/hooks/update"
chmod +x "$SANDBOX/target/hooks/update"
before=$(git -C "$SANDBOX/target" show-ref)
if out="$(run 'owner/repo owner/missing' 2>&1)"; then fail 'rejected branch ignored'; fi
[[ "$(git -C "$SANDBOX/target" show-ref)" == "$before" ]] || fail 'partial mirror'
pass 'atomic push leaves all refs intact on rejection'

# 17. Credential helper protocol hardening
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
  # Ensure inherited protocol/host env vars cannot satisfy an empty query.
  if printf '\n' | protocol=https host=github.com \
    authenticated_git github.com x-access-token fake-gh-secret credential fill >/dev/null 2>&1; then
    exit 1
  fi
) || fail 'credential helper hardening check failed'
pass 'credential helper enforces https, host, and ignores inherited env vars'

# 18. Python unit tests for lib/metadata.py
"$PYTHON_BIN" -I -m unittest discover -s "$ROOT/tests" -p 'test_*.py' >/dev/null 2>&1 || fail 'Python unit tests failed'
pass 'Python metadata unit tests pass'
