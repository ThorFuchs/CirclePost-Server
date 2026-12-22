#!/usr/bin/env bash
# Makes a private CA and a server certificate for circle-provider on the local
# network (--tls-certificate, --tls-key). Usage:
#   scripts/local-ca.sh <directory> <host or IPv4 address> [more names ...]
# Writes ca.pem (install this one on the devices), ca-key.pem, server.pem and
# server-key.pem. An existing CA in the directory is reused, so a renewed
# server certificate needs no new trust on the devices; its names are fixed,
# because the CA may only issue for them and their subdomains (critical name
# constraints).
# Local development only. Needs OpenSSL 3 or 4, not the LibreSSL that macOS
# ships (macOS: brew install openssl; if another one is first in PATH, set
# OPENSSL="$(brew --prefix openssl)/bin/openssl").
set -euo pipefail
openssl="${OPENSSL:-openssl}"
usage="usage: scripts/local-ca.sh <directory> <host or IPv4 address> [more names ...]"
dir="${1:?$usage}"
shift
[ $# -gt 0 ] || { echo "$usage" >&2; exit 64; }
case "$("$openssl" version)" in
  "OpenSSL 3"* | "OpenSSL 4"*) ;;
  *) echo "OpenSSL 3 or 4 is needed (found: $("$openssl" version)); set OPENSSL" >&2; exit 1 ;;
esac
umask 077
mkdir -p "$dir"
cd "$dir"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "$dir is inside a Git work tree; choose a directory outside, it will hold private keys" >&2
  exit 1
fi

san="" permitted=""
for name in "$@"; do
  if [[ "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    san+=",IP:$name" permitted+=",permitted;IP:$name/255.255.255.255"
  elif [[ "$name" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; then
    san+=",DNS:$name" permitted+=",permitted;DNS:$name"
  else
    echo "not a lowercase host name or IPv4 address: $name" >&2; exit 64
  fi
done

if [ ! -f ca-key.pem ]; then
  # Kinds without a permitted name are excluded altogether; otherwise they
  # would stay unconstrained.
  [[ "$permitted" == *DNS:* ]] || permitted+=",excluded;DNS:"
  [[ "$permitted" == *IP:* ]] || permitted+=",excluded;IP:0.0.0.0/0.0.0.0"
  permitted+=",excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0"
  "$openssl" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out ca-key.pem
  "$openssl" req -x509 -new -key ca-key.pem -sha256 -days 3650 -out ca.pem \
    -subj "/CN=CirclePost local CA ($1)" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign" \
    -addext "nameConstraints=critical,${permitted#,}"
fi
# Written aside and moved into place once verified, so that a refused renewal
# leaves the working certificate alone.
trap 'rm -f new-server.pem new-server-key.pem' EXIT
"$openssl" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out new-server-key.pem
# Apple platforms accept at most 825 days from a private CA.
"$openssl" req -x509 -new -key new-server-key.pem -sha256 -days 397 -out new-server.pem \
  -CA ca.pem -CAkey ca-key.pem -subj "/CN=$1" \
  -addext "basicConstraints=critical,CA:FALSE" -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=serverAuth" -addext "subjectAltName=${san#,}"
"$openssl" verify -x509_strict -CAfile ca.pem new-server.pem >/dev/null || {
  echo "the CA in $dir does not cover these names; use a new directory" >&2; exit 1; }
mv new-server-key.pem server-key.pem
mv new-server.pem server.pem
echo "CA for the devices: $PWD/ca.pem"
echo "Server:             $PWD/server.pem, $PWD/server-key.pem"
