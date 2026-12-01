#!/bin/bash
# Drives usagebar's credential and refresh paths against a loopback mock,
# using scratch config dirs and scratch Keychain items named after them
# (never the real credential), and checks each outcome. Needs a test build:
#   ./build.sh --test && Tests/credential-paths.sh
set -u
BIN="${1:-.build/test/usagebar.app/Contents/MacOS/usagebar}"
HERE="$(cd "$(dirname "$0")" && pwd)"
if [[ "$("$BIN" --test-build 2>/dev/null)" != "usagebar test build" ]]; then
  echo "$BIN is not a test build; run ./build.sh --test" >&2; exit 2
fi
ROOT="$(mktemp -d /tmp/usagebar-cred.XXXXXX)"; ROOT="$(cd "$ROOT" && pwd -P)"
CFG="$ROOT/cfg"; mkdir "$CFG"; LOG="$ROOT/server.log"; PORT=$((40000 + RANDOM % 20000)); FAILS=0
svc() { printf 'Claude Code-credentials-%s' "$(printf %s "$1" | shasum -a 256 | cut -c1-8)"; }
SVC="$(svc "$CFG")"; SERVICES=("$SVC")
put() { security delete-generic-password -a "$USER" -s "${2:-$SVC}" >/dev/null 2>&1; security add-generic-password -a "$USER" -s "${2:-$SVC}" -w "$1"; }
get() { security find-generic-password -a "$USER" -s "${1:-$SVC}" -w 2>/dev/null; }
drop() { security delete-generic-password -a "$USER" -s "${1:-$SVC}" >/dev/null 2>&1; }
# cred ACCESS EXPIRES [REFRESH] [EXTRA-JSON]: a credential as Claude Code stores it (non-ASCII as \uXXXX).
cred() { python3 -I -c 'import json,sys
d={"mcpOAuth":{"srv":{"accessToken":"keep-me"}},"claudeAiOauth":{"accessToken":sys.argv[1],"refreshToken":sys.argv[3],"expiresAt":int(sys.argv[2]),"scopes":["user:inference","user:profile"],"subscriptionType":"max","rateLimitTier":"t"}}
for k,v in (json.loads(sys.argv[4]) or {}).items():
    if k=="oauth": d["claudeAiOauth"].update(v)
    else: d[k]=v
print(json.dumps(d,separators=(",",":")),end="")' "$1" "$2" "${3:-fake-r1}" "${4:-null}"; }
# jv a.b.c: one value from the JSON on stdin.
jv() { python3 -I -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."): d=d[k]
print(d)' "$1"; }
start() { python3 -I "$HERE/mock-auth-server.py" $PORT "$1" > "$LOG" 2>&1 & SP=$!; sleep 0.5; }
stop() { kill $SP; wait $SP 2>/dev/null; sed 's/^/    server: /' "$LOG"; }
once() { OUT=$(env USAGEBAR_TEST_SERVER=http://127.0.0.1:$PORT "$@" "$BIN" --config-dir "${DIR:-$CFG}" --once 2>&1); RC=$?
         printf '%s\n' "$OUT" | grep -vE '^ *("|[{}\[\]])' | sed 's/^/    usagebar: /'; }
# same JSON: the stored object equals $B (a test write puts it back re-encoded, same content).
same() { python3 -I -c 'import json,sys;sys.exit(json.loads(sys.argv[1])!=json.loads(sys.argv[2]))' "$(get)" "$B"; }
check() { if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; FAILS=$((FAILS + 1)); fi; }
posts() { [[ "$(grep -c '^POST' "$LOG")" == "$1" ]]; }
says() { printf '%s' "$OUT" | grep -q -- "$1"; }
PAST=$(( ($(date +%s) - 600) * 1000 )); FUTURE=$(( ($(date +%s) + 3600) * 1000 ))
# The real items for this user must not change (attributes only, never the secret).
real() { for s in "Claude Code-credentials" ${CLAUDE_CONFIG_DIR:+"$(svc "$CLAUDE_CONFIG_DIR")"}; do security find-generic-password -a "$USER" -s "$s" 2>/dev/null | grep mdat; done; }
REAL_BEFORE="$(real)"

echo "1. expired token: refresh, write back to the Keychain, then read usage"
put "$(cred fake-old $PAST)"; start ok; once; stop
check "one refresh POST, usage read" 'posts 1 && says headline'
check "rotated tokens stored, other fields kept" '[[ "$(get | jv claudeAiOauth.accessToken)" == fake-new && "$(get | jv claudeAiOauth.refreshToken)" == fake-r2 && "$(get | jv claudeAiOauth.subscriptionType)" == max && "$(get | jv mcpOAuth.srv.accessToken)" == keep-me ]]'

echo "2. unexpired but revoked token (401): one forced refresh, then retry"
put "$(cred fake-revoked $FUTURE)"; start ok; once; stop
check "refreshed once and read usage" 'posts 1 && says headline && [[ "$(get | jv claudeAiOauth.accessToken)" == fake-new ]]'

echo "3. Claude Code holds the refresh lock: no refresh, no write"
put "$(cred fake-old $PAST)"; B="$(get)"; mkdir "$CFG/.oauth_refresh.lock"; start ok; once; stop; rmdir "$CFG/.oauth_refresh.lock"
check "no POST, item unchanged, says Claude Code is refreshing" 'posts 0 && [[ "$(get)" == "$B" ]] && says "is refreshing"'

echo "4. Claude Code holds its credential store's write lock: no refresh, no write"
put "$(cred fake-old $PAST)"; B="$(get)"; mkdir "$CFG/.storage-write.lock"; start ok; once; stop; rmdir "$CFG/.storage-write.lock"
check "no POST, item unchanged" 'posts 0 && [[ "$(get)" == "$B" ]] && says "is refreshing"'

echo "5. Claude Code already rotated it: no POST"
put "$(cred fake-new $FUTURE)"; start ok; once; stop
check "usage read without refresh" 'posts 0 && says headline'

echo "6. refresh token rejected"
put "$(cred fake-old $PAST dead-r)"; B="$(get)"; start ok; once; stop
check "sign-in needed, item unchanged" 'posts 1 && says "sign-in needed" && same'

echo "7. 429 with Retry-After"
put "$(cred fake-new $FUTURE)"; start 429; once; stop
check "rate limited, no POST" 'posts 0 && says "rate limited until"'

echo "8. 403 from the usage endpoint is not a sign-in problem"
put "$(cred fake-new $FUTURE)"; B="$(get)"; start 403; once; stop
check "no refresh, item unchanged" 'posts 0 && says "HTTP 403" && [[ "$(get)" == "$B" ]]'

echo "9. credential too large to save through one security -i line (MCP entries)"
put "$(cred fake-old $PAST fake-r1 "{\"mcpOAuth\":{\"big\":{\"accessToken\":\"$(printf 'm%.0s' {1..1500})\"}}}")"; B="$(get)"; start ok; once; stop
check "read-only: no POST, item byte-identical" 'posts 0 && says "Waiting for Claude Code" && [[ "$(get)" == "$B" ]]'

echo "10. Claude Code split the credential into Keychain overflow items"
put "$(cred fake-old $PAST fake-r1 '{"keychainOverflow":{"slot":"a","key":"k","login":"0123456789abcdef"}}')"; B="$(get)"; start ok; once; stop
check "read-only: no POST, item byte-identical" 'posts 0 && says "several Keychain" && [[ "$(get)" == "$B" ]]'

echo "11. the Keychain refuses the test write (simulated)"
put "$(cred fake-old $PAST)"; B="$(get)"; start ok; once USAGEBAR_TEST_FAULT=probe-write; stop
check "read-only: no POST, item unchanged" 'posts 0 && says "test write" && [[ "$(get)" == "$B" ]]'

echo "12. the Keychain is locked (simulated) while a stale .credentials.json exists"
put "$(cred fake-old $PAST)"; cred fake-file $PAST file-r > "$CFG/.credentials.json"; F="$(cat "$CFG/.credentials.json")"; start ok; once USAGEBAR_TEST_FAULT=keychain-locked; stop
check "the file is not used: no POST, file unchanged" 'posts 0 && says "locked" && [[ "$(cat "$CFG/.credentials.json")" == "$F" ]]'
rm "$CFG/.credentials.json"

echo "13. the save fails after the POST (simulated): new tokens kept in memory"
put "$(cred fake-old $PAST)"; B="$(get)"; start ok; once USAGEBAR_TEST_FAULT=final-write; stop
check "usage read with the in-memory token, item not corrupted" 'posts 1 && says headline && says "could not save" && same'

echo "14. the server returns tokens too long for one security -i line"
put "$(cred fake-old $PAST)"; B="$(get)"; start longtoken; once; stop
check "never a truncated write: item unchanged, usage read from memory" 'posts 1 && says headline && says "could not save" && same'

echo "15. stored clientId and non-ASCII values (stored the way Claude Code escapes them)"
put "$(cred fake-old $PAST fake-r1 '{"oauth":{"clientId":"fake-client"},"note":"café"}')"; start ok; once; stop
check "refresh sent the stored client" 'posts 1 && grep -q "client=fake-client ok=True" "$LOG"'
check "stored text stays ASCII and decodes to the same value" '[[ "$(get | LC_ALL=C tr -d "\040-\176\n" | wc -c | tr -d " ")" == 0 && "$(get | jv note)" == "café" && "$(get | jv claudeAiOauth.accessToken)" == fake-new ]]'

echo "16. no Keychain item: credential in <dir>/.credentials.json"
drop; cred fake-old $PAST > "$CFG/.credentials.json"; chmod 600 "$CFG/.credentials.json"; start ok; once; stop
check "refreshed into the file, fields kept, mode 600" 'posts 1 && says headline && [[ "$(jv claudeAiOauth.refreshToken < "$CFG/.credentials.json")" == fake-r2 && "$(jv mcpOAuth.srv.accessToken < "$CFG/.credentials.json")" == keep-me && "$(stat -f %Lp "$CFG/.credentials.json")" == 600 ]]'

echo "17. symlinked .credentials.json"
cred fake-old $PAST > "$ROOT/target.json"; rm "$CFG/.credentials.json"; ln -s "$ROOT/target.json" "$CFG/.credentials.json"; T="$(cat "$ROOT/target.json")"; start ok; once; stop
check "read-only: no POST, link and target unchanged" 'posts 0 && says "symlink" && [[ -L "$CFG/.credentials.json" && "$(cat "$ROOT/target.json")" == "$T" ]]'
rm "$CFG/.credentials.json"

echo "18. config dir missing: a clear error, not 'Claude Code is refreshing'"
GONE="$ROOT/missing"; SERVICES+=("$(svc "$GONE")"); put "$(cred fake-old $PAST)" "$(svc "$GONE")"; start ok; DIR="$GONE" once; stop
check "no POST, names the lock problem" 'posts 0 && says "cannot take" && ! says "is refreshing"'

echo "19. CLAUDE_CONFIG_DIR with a trailing slash is hashed as set"
SLASH="$(svc "$CFG/")"; SERVICES+=("$SLASH"); drop; put "$(cred fake-new $FUTURE)" "$SLASH"; start ok; DIR="$CFG/" once; stop
check "finds the item scoped by the exact string" 'says "keychain service: $SLASH" && says headline'
drop "$SLASH"

echo "20. CLAUDE_SECURESTORAGE_CONFIG_DIR moves the Keychain scope, credential file and locks"
SEC="$ROOT/secure"; mkdir "$SEC"; SECSVC="$(svc "$SEC")"; SERVICES+=("$SECSVC"); put "$(cred fake-old $PAST)" "$SECSVC"
mkdir "$SEC/.oauth_refresh.lock"; start ok; once CLAUDE_SECURESTORAGE_CONFIG_DIR="$SEC"; stop; rmdir "$SEC/.oauth_refresh.lock"
check "its lock is honoured" 'posts 0 && says "keychain service: $SECSVC" && says "is refreshing"'
start ok; once CLAUDE_SECURESTORAGE_CONFIG_DIR="$SEC"; stop
check "refresh writes its item" 'posts 1 && says headline && [[ "$(get "$SECSVC" | jv claudeAiOauth.accessToken)" == fake-new ]]'

check "the real Claude Code Keychain items were not touched" '[[ "$(real)" == "$REAL_BEFORE" ]]'
for s in "${SERVICES[@]}"; do drop "$s"; done; rm -rf "$ROOT"
[[ $FAILS == 0 ]] && echo "credential paths: all passed" || echo "credential paths: $FAILS failed"
exit $(( FAILS > 0 ))
