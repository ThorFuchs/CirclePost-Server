#!/usr/bin/env bash
# Runs the portable probes and the case adapters of CirclePost-Spec against
# circle-provider over real HTTPS on the loopback interface. Their outcomes are observations; every
# conformance case stays NOT_RUN.
#
#   scripts/conformance-probes.sh <checkout of CirclePost-Spec> [directory for the two reports]
#
# Needs circle-provider (swift build --package-path server --product
# circle-provider), Node 22, Python 3 and OpenSSL 3 or 4.
# scripts/conformance-spec.commit names the commit of CirclePost-Spec that CI uses.
set -euo pipefail
usage="usage: scripts/conformance-probes.sh <checkout of CirclePost-Spec> [directory for the two reports]"
spec="$(cd "${1:?$usage}" && pwd)"
root="$(cd "$(dirname "$0")/.." && pwd)"
provider="$(swift build --package-path "$root/server" --show-bin-path)/circle-provider"
[ -x "$provider" ] || { echo "$provider is missing; build it first" >&2; exit 1; }
work="$(mktemp -d)"
reports="${2:-$work}"
mkdir -p "$reports"
pid=""
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$work"' EXIT

"$root/scripts/local-ca.sh" "$work/ca" localhost >/dev/null
# The origin holds the port, so the port is chosen before the server starts.
port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
origin="https://localhost:$port"
"$provider" --capabilities "$root/vendor/circlepost-spec/capabilities-core.json" --dir "$work/data" \
  --port "$port" --origin "$origin" --control-port 0 \
  --tls-certificate "$work/ca/server.pem" --tls-key "$work/ca/server-key.pem" > "$work/server.log" 2>&1 &
pid=$!
for _ in $(seq 100); do
  ! grep -q '"listen"' "$work/server.log" || break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
grep -q '"listen"' "$work/server.log" || { cat "$work/server.log" >&2; exit 1; }

control="$(sed -n 's/.*"control":"\([^"]*\)".*/\1/p' "$work/server.log" | head -1)"
export NODE_EXTRA_CA_CERTS="$work/ca/ca.pem"
target=(--origin "$origin" --build "$(git -C "$root" rev-parse HEAD)" --environment isolated-sandbox --allow-sandbox-writes)
# 2 = no probe failed. The runner never answers 0 for a server, because its
# probes alone don't qualify one.
status=0
node "$spec/tools/run-conformance.mjs" --mode provider "${target[@]}" --out "$reports/probes.json" || status=$?
[ "$status" = 2 ] || { tail -50 "$work/server.log" >&2; exit 1; }
node "$spec/tools/observe-cases.mjs" "${target[@]}" --control "$control" --out "$reports/cases.json" ||
  { tail -50 "$work/server.log" >&2; exit 1; }
echo "no probe and no case adapter failed"
