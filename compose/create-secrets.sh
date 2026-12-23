#!/usr/bin/env bash
# Creates compose/.env (passwords) and compose/certs/ (TLS). Both are gitignored.
#
#   ./create-secrets.sh                 first-time setup
#   ./create-secrets.sh --renew-certs   reissue certificates from the same CA
set -euo pipefail
umask 077
cd "$(dirname "$0")"

MODE=${1:-}
case "$MODE" in ''|--renew-certs) ;; *) echo "unknown option: $MODE" >&2; exit 2;; esac

issue() { # name (also the hostname other containers use)
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "certs/$1.key.new" 2>/dev/null
  openssl req -new -key "certs/$1.key.new" -subj "/CN=$1" |
    openssl x509 -req -CA certs/ca.crt -CAkey certs/ca.key -set_serial "0x$(openssl rand -hex 16)" -days 825 \
      -extfile <(printf 'subjectAltName=DNS:%s,DNS:localhost\nextendedKeyUsage=serverAuth,clientAuth\n' "$1") \
      -out "certs/$1.crt.new" 2>/dev/null
  # Containers run as another user and must read these. Other users on this
  # machine still can't, because certs/ itself is closed to them.
  chmod 644 "certs/$1.key.new" "certs/$1.crt.new"
  mv "certs/$1.key.new" "certs/$1.key"
  mv "certs/$1.crt.new" "certs/$1.crt"
}

if [ "$MODE" = --renew-certs ]; then
  [ -f certs/ca.key ] || { echo "certs/ca.key not found" >&2; exit 1; }
else
  if [ -e .env ] || [ -e certs ]; then
    echo ".env or certs/ already exists; leaving them unchanged." >&2
    exit 1
  fi
  mkdir certs
  openssl req -x509 -newkey rsa:4096 -nodes -days 3650 -subj "/CN=elk-compose-ca" \
    -keyout certs/ca.key -out certs/ca.crt 2>/dev/null
  chmod 644 certs/ca.crt
fi
issue elasticsearch
issue logstash

if [ "$MODE" != --renew-certs ]; then
  for k in ELASTIC_PASSWORD KIBANA_PASSWORD LOGSTASH_PASSWORD \
           KIBANA_SECURITY_KEY KIBANA_SAVED_OBJECTS_KEY KIBANA_REPORTING_KEY; do
    echo "$k=$(openssl rand -hex 24)"
  done > .env
fi
echo "Done."
