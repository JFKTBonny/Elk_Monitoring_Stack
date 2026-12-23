#!/usr/bin/env bash
# Creates the passwords and TLS certificates the stack needs, in the cluster
# your current kubectl context points at. Nothing is written to the repo.
#
#   scripts/create-secrets.sh                 first-time setup
#   scripts/create-secrets.sh --renew-certs   reissue certificates from the same CA
set -euo pipefail
umask 077

NS=elk-stack
CERT_DAYS=825
CA_DAYS=3650
MODE=${1:-}
case "$MODE" in ''|--renew-certs) ;; *) echo "unknown option: $MODE" >&2; exit 2;; esac

cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

apply() { kubectl create "$@" --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f - ; }
exists() { [ -n "$(kubectl -n "$NS" get secret "$1" --ignore-not-found -o name)" ]; }

issue() { # name, subjectAltName
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$tmp/$1.key" 2>/dev/null
  openssl req -new -key "$tmp/$1.key" -subj "/CN=$1" -out "$tmp/$1.csr"
  printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth,clientAuth\n' "$2" > "$tmp/$1.ext"
  openssl x509 -req -in "$tmp/$1.csr" -CA "$tmp/ca.crt" -CAkey "$tmp/ca.key" -CAcreateserial \
    -days "$CERT_DAYS" -extfile "$tmp/$1.ext" -out "$tmp/$1.crt" 2>/dev/null
  apply secret generic "$1-certs" -n "$NS" --from-file=ca.crt="$tmp/ca.crt" \
    --from-file=tls.crt="$tmp/$1.crt" --from-file=tls.key="$tmp/$1.key"
}

kubectl apply -f namespace.yaml

if [ "$MODE" = --renew-certs ]; then
  for f in crt key; do
    kubectl -n "$NS" get secret elk-ca-key -o "jsonpath={.data.ca\.$f}" | base64 -d > "$tmp/ca.$f"
  done
else
  if exists elk-credentials || exists elk-ca-key; then
    echo "Secrets already exist in $NS; leaving them unchanged." >&2
    exit 1
  fi
  openssl req -x509 -newkey rsa:4096 -nodes -days "$CA_DAYS" -subj "/CN=elk-stack-ca" \
    -keyout "$tmp/ca.key" -out "$tmp/ca.crt" 2>/dev/null
  apply secret generic elk-ca-key -n "$NS" --from-file="$tmp/ca.crt" --from-file="$tmp/ca.key"
  apply configmap elk-ca -n "$NS" --from-file="$tmp/ca.crt"
fi

issue elasticsearch "DNS:elasticsearch,DNS:elasticsearch.$NS,DNS:elasticsearch.$NS.svc,DNS:elasticsearch.$NS.svc.cluster.local,DNS:localhost"
issue logstash "DNS:logstash-svc,DNS:logstash-svc.$NS,DNS:logstash-svc.$NS.svc,DNS:logstash-svc.$NS.svc.cluster.local"

if [ "$MODE" != --renew-certs ]; then
  mkdir "$tmp/creds"
  for k in elastic kibana_system logstash_writer kibana_security_key kibana_saved_objects_key kibana_reporting_key; do
    openssl rand -hex 24 | tr -d '\n' > "$tmp/creds/$k"
  done
  apply secret generic elk-credentials -n "$NS" --from-file="$tmp/creds"
fi
echo "Done."
