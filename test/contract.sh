#!/usr/bin/env bash
# Contract: usage test/contract.sh <image>. Boots the image and checks the auth
# shape end to end: healthz open, everything else behind basic auth, and a
# basic-authed browser lands on a working UI with upstream's own cookie.
set -euo pipefail
IMAGE="$1"; NAME="dsh-contract-$$"; PORT=18080; U=admin; P=contract-pass-123
J="$(mktemp)"; trap 'docker rm -f "$NAME" >/dev/null 2>&1; rm -f "$J"' EXIT
fail() { echo "FAIL: $*"; docker logs "$NAME" 2>&1 | tail -30; exit 1; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

# The image must carry exactly the dsh the Dockerfile pins, on a Node that
# satisfies that dsh's engines floor (a too-old Node is the 0.2.3 bump's trap).
WANT="$(sed -n 's/^ARG DSH_VERSION=//p' "$(dirname "$0")/../image/Dockerfile")"
GOT="$(docker run --rm --entrypoint dsh "$IMAGE" --version 2>&1 | tail -n1)"
case "$GOT" in *"$WANT"*) ;; *) echo "FAIL: dsh --version [$GOT] does not report [$WANT]"; exit 1;; esac
docker run --rm --entrypoint node "$IMAGE" -e '
  const need = require("/usr/local/lib/node_modules/@deepseek-ai/dsh/package.json").engines.node;
  const [a, b, c] = process.versions.node.split(".").map(Number);
  const ok = a === 24 ? (b > 22 || (b === 22 && c >= 3)) : a >= 26 && (a > 26 || b > 13 || (b === 13 && c >= 1));
  if (!ok) { console.error("FAIL: node", process.versions.node, "below engines", need); process.exit(1); }
  console.log("node", process.versions.node, "satisfies", need);'

docker run -d --name "$NAME" -p "$PORT:8080" -e DSH_UI_USERNAME=$U -e DSH_UI_USERPASS=$P "$IMAGE" >/dev/null
for _ in $(seq 1 120); do [ "$(code "http://127.0.0.1:$PORT/healthz")" = 200 ] && break; sleep 1; done
B="http://127.0.0.1:$PORT"
[ "$(code "$B/healthz")" = 200 ] || fail "healthz not 200"
[ "$(code "$B/")" = 401 ] || fail "/ without basic auth not 401"
[ "$(code "$B/api/remote.mux")" = 401 ] || fail "/api without basic auth not 401"
[ "$(code -u $U:wrong "$B/")" = 401 ] || fail "wrong password not 401"
[ "$(code -u $U:$P -c "$J" -b "$J" -L "$B/")" = 200 ] || fail "basic-authed browser did not reach the UI"
grep -q dsh-auth- "$J" || fail "no upstream session cookie issued"
[ "$(code -u $U:$P -b "$J" "$B/")" = 200 ] || fail "cookie not honoured on /"
docker restart "$NAME" >/dev/null
for _ in $(seq 1 120); do [ "$(code "$B/healthz")" = 200 ] && break; sleep 1; done
[ "$(code -u $U:$P -b "$J" "$B/")" = 200 ] || fail "cookie lost across restart"

# Deployers type their own username on the deploy form. A space, a quote or a
# backslash in it must neither crash the boot nor change what they log in with.
for U2 in 'John Doe' 'say "hi"' 'back\slash'; do
  docker rm -f "$NAME" >/dev/null 2>&1
  docker run -d --name "$NAME" -p "$PORT:8080" -e DSH_UI_USERNAME="$U2" -e DSH_UI_USERPASS=$P "$IMAGE" >/dev/null
  for _ in $(seq 1 120); do [ "$(code "$B/healthz")" = 200 ] && break; sleep 1; done
  [ "$(code "$B/healthz")" = 200 ] || fail "username [$U2] did not boot"
  [ "$(code -u "$U2:$P" -L -c "$J" -b "$J" "$B/")" = 200 ] || fail "username [$U2] cannot log in"
  [ "$(code -u "admin:$P" "$B/")" = 401 ] || fail "username [$U2]: other user accepted"
done
echo PASS
