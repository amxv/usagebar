#!/bin/bash
# Exercises usagebar's credential paths against a loopback mock, using a
# scratch config dir and its own scratch Keychain item (never the real one).
# Each step prints usagebar's result and what the mock server received.
set -u
BIN="${1:?usage: Tests/credential-paths.sh path/to/usagebar}"; HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="$(mktemp -d /tmp/usagebar-cfg.XXXXXX)"; PORT=48731
SVC="Claude Code-credentials-$(printf %s "$CFG" | shasum -a 256 | cut -c1-8)"
put() { security delete-generic-password -a "$USER" -s "$SVC" >/dev/null 2>&1; security add-generic-password -a "$USER" -s "$SVC" -w "$1"; }
show() { security find-generic-password -a "$USER" -s "$SVC" -w | python3 -c 'import json,sys,time;d=json.load(sys.stdin);o=d["claudeAiOauth"];print("  stored: access=%s refresh=%s expires_in=%ds scopes=%s sub=%s mcpOAuth=%s"%(o["accessToken"],o["refreshToken"],o["expiresAt"]/1000-time.time(),o.get("scopes"),o.get("subscriptionType"),"mcpOAuth" in d))'; }
start() { python3 -I "$HERE/mock-auth-server.py" $PORT "$1" > "$CFG.server.log" 2>&1 & SP=$!; sleep 0.5; }
stop() { kill $SP; wait $SP 2>/dev/null; sed 's/^/  server: /' "$CFG.server.log"; }
once() { out=$(USAGEBAR_TEST_SERVER=http://127.0.0.1:$PORT "$BIN" --config-dir "$CFG" --once 2>&1); echo "  exit=$? $(printf %s "$out" | grep -E 'headline|needed|refreshing|rate limited|rejected' | tr -s ' ')"; }
PAST=$(( ($(date +%s) - 600) * 1000 )); FUTURE=$(( ($(date +%s) + 3600) * 1000 ))
cred() { echo "{\"mcpOAuth\":{\"srv\":{\"accessToken\":\"keep-me\"}},\"claudeAiOauth\":{\"accessToken\":\"$1\",\"refreshToken\":\"fake-r1\",\"expiresAt\":$2,\"scopes\":[\"user:inference\",\"user:profile\"],\"subscriptionType\":\"max\",\"rateLimitTier\":\"t\"}}"; }

echo "1. expired token: refresh, write back to Keychain, then read usage"
put "$(cred fake-old $PAST)"; start ok; once; stop; show
echo "2. unexpired but revoked token (401): one forced refresh, then retry"
put "$(cred fake-revoked $FUTURE)"; start ok; once; stop; show
echo "3. Claude Code holds the refresh lock: no refresh, no write"
put "$(cred fake-old $PAST)"; mkdir "$CFG/.oauth_refresh.lock"; start ok; once; stop; show; rmdir "$CFG/.oauth_refresh.lock"
echo "4. Claude Code already rotated it while we waited: lock taken, re-read, no POST"
put "$(cred fake-new $FUTURE)"; start ok; once; stop
echo "5. refresh token rejected"
put "$(cred fake-old $PAST | sed s/fake-r1/dead-r/)"; start ok; once; stop
echo "6. 429 with Retry-After"
put "$(cred fake-new $FUTURE)"; start 429; once; stop
security delete-generic-password -a "$USER" -s "$SVC" >/dev/null 2>&1; rm -rf "$CFG" "$CFG.server.log"
