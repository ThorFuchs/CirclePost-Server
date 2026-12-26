#!/usr/bin/env bash
# Starts the image as docs/guides/container.md describes it, on this computer:
# the server behind Caddy, for https://localhost with Caddy's own private CA.
# Needs Docker with Compose, curl, jq and OpenSSL 3 or 4, and the ports 80 and 443.
#
#   docker build -t circlepost-server .
#   scripts/container-check.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
site="$work/circlepost"
# A project name of its own, so that a server that runs here already is safe.
export COMPOSE_PROJECT_NAME="circlepost-check-$$"
export CIRCLEPOST_IMAGE="${CIRCLEPOST_IMAGE:-circlepost-server}"
finish() {
  status=$?
  if [ -f "$site/compose.yaml" ]; then
    cd "$site"
    [ "$status" = 0 ] || docker compose logs >&2 || true
    docker compose down -v --timeout 20 >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
}
trap finish EXIT
fail() { echo "$*" >&2; exit 1; }

"$root/deploy/circlepost.sh" init "$site" localhost
"$root/deploy/circlepost.sh" token "$site" anna >/dev/null
"$root/deploy/circlepost.sh" token "$site" ben >/dev/null
"$root/deploy/circlepost.sh" revoke "$site" ben >/dev/null
[ "$("$root/deploy/circlepost.sh" key "$site" | cut -d: -f1)" = "not yet" ]
jq -e '[.enrollmentTokens[].revoked] == [false, true] and (.issuerKeys | length) == 1' "$site/admission/admission.json" >/dev/null
# The hash has to be the one of the 32 bytes, as docs/guides/admission.md makes it.
python3 - "$site" <<'EOF'
import base64, hashlib, json, pathlib, sys
site = pathlib.Path(sys.argv[1])
token = base64.urlsafe_b64decode((site / "tokens/anna").read_text().strip() + "=")
want = base64.urlsafe_b64encode(hashlib.sha256(token).digest()).decode().rstrip("=")
assert len(token) == 32 and json.loads((site / "admission/admission.json").read_text())["enrollmentTokens"][0]["sha256"] == want
EOF

cd "$site"
# On GitHub's runners port 443 is taken now and then for a moment.
for attempt in 1 2 3 4 5; do
  docker compose up -d --quiet-pull && break
  echo "attempt $attempt; who has the ports:" >&2
  sudo -n ss -Htanp '( sport = :80 or sport = :443 )' >&2 || true
  [ "$attempt" != 5 ] || fail "the containers do not start"
  sleep 5
done
ask() { curl -s --cacert "$work/ca.pem" "$@"; }
ready() {
  for _ in $(seq 60); do
    docker compose cp https:/data/caddy/pki/authorities/local/root.crt "$work/ca.pem" >/dev/null 2>&1 &&
      [ "$(ask -o /dev/null -w '%{http_code}' https://localhost/v1/capabilities)" = 200 ] && return
    sleep 1
  done
  fail "the server does not answer over HTTPS"
}
ready
ask https://localhost/v1/capabilities | jq -e '.clientAdmission.required == ["provision"]' >/dev/null || fail "no client admission"
ask 'https://localhost/v1/circles/AAAAAAAAAAAAAAAAAAAAAA/messages?after=0' | jq -e '.code == "circlepost.authentication_required"' >/dev/null ||
  fail "an unsigned request was not refused"
[ "$(docker compose exec -T server id -u)" != 0 ] || fail "the server runs as root"
[ -s data/circle-provider.sqlite ] || fail "the store is not in data/"
if docker compose port server 8080 2>/dev/null | grep -q ':[1-9]'; then fail "the plain listener is reachable from outside"; fi

docker compose stop server
[ "$(docker inspect -f '{{.State.ExitCode}}' "$(docker compose ps -aq server)")" = 0 ] || fail "the server did not end cleanly"
docker compose up -d
ready
echo "the container works"
