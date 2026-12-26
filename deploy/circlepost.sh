#!/usr/bin/env bash
# Sets up the directory of one CirclePost server and looks after its access.
#
#   deploy/circlepost.sh init DIRECTORY HOST    a new server for https://HOST
#   deploy/circlepost.sh token DIRECTORY NAME   an enrollment token for one person, 90 days
#   deploy/circlepost.sh revoke DIRECTORY NAME  ends that token
#   deploy/circlepost.sh key DIRECTORY          a new signing key, once the last one has under 60 days left
#
# The server reads the changes when it starts: docker compose restart server.
# DIRECTORY will hold private keys, so it must be outside any Git work tree.
# Needs OpenSSL 3 or 4 and jq. CIRCLEPOST_IMAGE names another image for init than
# the one of the latest version, which release.yml compares with the tag.
set -euo pipefail
usage() { sed -n '4,7s/^#  *//p' "$0" >&2; exit 64; }
fail() { echo "$*" >&2; exit 1; }
[ $# -ge 2 ] || usage
image=ghcr.io/thorfuchs/circlepost-server:0.1.0
command="$1" directory="$2"
source="$(cd "$(dirname "$0")" && pwd)"
openssl="${OPENSSL:-openssl}"
case "$("$openssl" version)" in
  "OpenSSL 3"* | "OpenSSL 4"*) ;;
  *) fail "OpenSSL 3 or 4 is needed (found: $("$openssl" version)); set OPENSSL" ;;
esac
command -v jq >/dev/null || fail "jq is needed"
umask 077
day=86400
now="$(date +%s)"

base64url() { "$openssl" base64 -A | tr '+/' '-_' | tr -d '='; }
# The server knows only the SHA-256 of the 32 bytes behind a token.
token_hash() {
  { tr '_-' '/+' < "$1" | tr -d '\n'; printf '=\n'; } | "$openssl" base64 -d -A | "$openssl" dgst -sha256 -binary | base64url
}
configure() { # jq arguments; replaces the configuration in one step
  jq "$@" admission/admission.json > admission/admission.json.new
  mv admission/admission.json.new admission/admission.json
}
# A server started by root runs as the user of the image, who then owns the files.
hand_over() { [ "$(id -u)" != 0 ] || chown -R "$(sed -n 's/^CIRCLEPOST_USER=//p' .env)" data admission; }
new_key() {
  local name="issuer-$(date +%Y%m%d%H%M%S).pem"
  "$openssl" genpkey -quiet -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "admission/$name"
  configure --arg name "$name" --argjson end "$((now + 365 * day))" --argjson now "$now" \
    '.issuerKeys = ([.issuerKeys[] | select(.notAfter > $now)] + [{privateKey: $name, notAfter: $end}])'
}

if [ "$command" = init ]; then
  [ $# = 3 ] || usage
  host="$3"
  [[ "$host" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || fail "HOST is a name in lower case, without https:// and port"
  [ ! -e "$directory" ] || fail "$directory exists already"
  mkdir -p "$directory"
  cd "$directory"
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    rmdir "$PWD"
    fail "$directory is inside a Git work tree; choose a directory outside, it will hold private keys"
  fi
  mkdir data admission tokens
  cp "$source/compose.yaml" "$source/Caddyfile" .
  # Caddy reads this file as another user.
  chmod 644 Caddyfile
  user="$(id -u):$(id -g)"
  [ "$(id -u)" != 0 ] || user=10001:10001
  printf 'CIRCLEPOST_HOST=%s\nCIRCLEPOST_USER=%s\nCIRCLEPOST_IMAGE=%s\n' \
    "$host" "$user" "${CIRCLEPOST_IMAGE:-$image}" > .env
  cat > admission/admission.json <<'EOF'
{
  "required": ["provision"],
  "attesters": ["enrollment-token"],
  "issuerKeys": [],
  "issuance": {"maxTokensPerRequest": 8, "tokensPerCredentialPerDay": 20, "requestsPerMinute": 600},
  "newCirclesPerHour": 100,
  "enrollmentTokens": []
}
EOF
  new_key
  hand_over
  echo "$PWD is ready for https://$host"
  exit
fi

cd "$directory"
[ -f admission/admission.json ] || fail "$directory has no server; run init first"
case "$command" in
  token | revoke)
    [ $# = 3 ] || usage
    name="$3"
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || fail "NAME has letters, digits, - and _ only"
    file="tokens/$name"
    if [ "$command" = token ]; then
      [ ! -e "$file" ] || fail "$name has a token already: $PWD/$file"
      { "$openssl" rand 32 | base64url; echo; } > "$file"
      configure --arg hash "$(token_hash "$file")" --argjson end "$((now + 90 * day))" \
        '.enrollmentTokens += [{sha256: $hash, expiresAt: $end, revoked: false}]'
      echo "$PWD/$file"
    else
      [ -f "$file" ] || fail "$name has no token"
      configure --arg hash "$(token_hash "$file")" \
        '.enrollmentTokens |= map(if .sha256 == $hash then .revoked = true else . end)'
      mv "$file" "$file.revoked-$now"
      echo "revoked: $name"
    fi ;;
  key)
    [ $# = 2 ] || usage
    end="$(jq '[.issuerKeys[].notAfter] | max // 0' admission/admission.json)"
    if [ "$end" -gt "$((now + 60 * day))" ]; then
      echo "not yet: the last key has $(((end - now) / day)) days left"
      exit
    fi
    new_key
    echo "a new key for 365 days" ;;
  *) usage ;;
esac
hand_over
echo "Now restart the server: docker compose restart server"
