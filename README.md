# Elk_Monitoring_Stack

Kubernetes manifests for collecting container logs with the Elastic stack (8.19):

    Filebeat (DaemonSet) -> Logstash (x2) -> Elasticsearch (x3) -> Kibana (x2)

There are two ways to deploy it:

- **Kubernetes** (production): the sections below. Everything goes into the
  `elk-stack` namespace.
- **Docker Compose** (one host): see [Docker Compose](#docker-compose). It runs
  one instance of each service, so it has no failover.

## Requirements

- At least 3 schedulable nodes: each Elasticsearch pod needs its own
- About 18 GiB of memory for the pods' requests, plus Filebeat on each node
- A default StorageClass (3 volumes of 100 GiB), or set `storageClassName` in
  `elk/elk_statefulset.yaml` before the first deploy
- A network plugin that enforces NetworkPolicy, such as Calico or Cilium
- Permission to run privileged pods in `elk-stack` (an init container sets
  `vm.max_map_count`)
- `kubectl` and `openssl` on your machine

## Deploy

    scripts/create-secrets.sh     # once: passwords and TLS certificates
    kubectl apply -k .
    kubectl -n elk-stack get pods -w

The `elasticsearch-setup` job creates the users, the index template and the
retention policy. Kibana and Logstash can't log in until it has finished.

## Access

Nothing is exposed outside the cluster. To open Kibana:

    kubectl -n elk-stack port-forward svc/kibana-svc 5601:5601

Then go to http://localhost:5601 and log in as `elastic`, with this password:

    kubectl -n elk-stack get secret elk-credentials -o jsonpath='{.data.elastic}' | base64 -d

Logs are in the `logs-kubernetes.container-default` data stream. They are
deleted 30 days after rollover; change this in `elk/elk_setup_cm.yaml`.

## TLS

`scripts/create-secrets.sh` uses `openssl` to create a private certificate
authority (CA) and the server certificates, and stores them in the cluster.
Keys are generated in a temporary directory that is deleted on exit, so nothing
is written to this repo.

| Object                        | Contents                                 | Used by                                                |
|-------------------------------|------------------------------------------|--------------------------------------------------------|
| Secret `elk-ca-key`           | CA certificate and private key (10 years) | Only the script, for renewals                          |
| ConfigMap `elk-ca`            | CA certificate only (public)             | Kibana, Filebeat and the setup job, to verify servers  |
| Secret `elasticsearch-certs`  | Server certificate and key (825 days)    | Elasticsearch                                          |
| Secret `logstash-certs`       | Server certificate and key (825 days)    | Logstash                                               |

### What is encrypted

| Connection                                             | Protection                                                        |
|--------------------------------------------------------|-------------------------------------------------------------------|
| Filebeat -> Logstash (5044)                            | TLS, verified against the CA                                      |
| Logstash, Kibana, setup job -> Elasticsearch (9200)    | HTTPS, verified against the CA, plus username and password        |
| Elasticsearch node <-> node (9300)                     | Mutual TLS; the CA is checked but not the hostname, because the nodes share one certificate |
| Browser -> Kibana (5601)                               | **Not encrypted.** Kibana serves plain HTTP inside the cluster    |

To publish Kibana, end TLS at your gateway or ingress with a certificate that
browsers trust. `kubectl port-forward` is already protected by the Kubernetes
API's own TLS connection.

### Renewing certificates

Renewal is manual. Before the 825 days are up:

    scripts/create-secrets.sh --renew-certs
    kubectl -n elk-stack rollout restart deployment/logstash-dep

Elasticsearch reloads changed certificate files by itself.

### CA key

The CA key is stored in the cluster, so anyone who can read Secrets in
`elk-stack` can issue certificates the stack trusts. You can move it to a vault,
but `elk-ca-key` must be put back before renewing.

If you run cert-manager, it can replace the script's certificates and renew them
automatically. Its secrets use the same `tls.crt`, `tls.key` and `ca.crt` names.

## Docker Compose

Collects the logs of every container on one Docker host. It uses the same TLS
setup and users as the Kubernetes version, with its own passwords and CA.

Requirements:

- Linux with Docker Engine (not rootless), Compose v2 and `openssl`
- About 6 GiB of free memory
- The `json-file` logging driver, which is Docker's default
- `vm.max_map_count` of at least 262144 (`sudo sysctl -w vm.max_map_count=262144`)

Deploy:

    cd compose
    ./create-secrets.sh           # once: writes .env and certs/, both gitignored
    docker compose up -d --wait

Open http://localhost:5601 and log in as `elastic`, with `ELASTIC_PASSWORD` from
`compose/.env`. Kibana listens on this machine only, and Elasticsearch and
Logstash aren't published at all. Logs are in `logs-docker.container-default` and
are deleted 30 days after rollover; change this in `compose/setup.sh`.

Optional settings in `.env`: `ES_MEM_LIMIT` (default `2g`), `KIBANA_PORT`
(default `5601`) and `STACK_VERSION`.

Keep a copy of `.env` and `certs/` somewhere safe. Changing `ELASTIC_PASSWORD`
in `.env` after the first start doesn't change the password in Elasticsearch.

Filebeat runs as root with the Docker socket mounted, to look up container
names. Treat that container as having full control of the host.

Renew certificates:

    ./create-secrets.sh --renew-certs
    docker compose restart elasticsearch logstash

Stop with `docker compose down`. Adding `-v` also deletes all stored logs.

## Not included

- **Backups:** configure Elasticsearch snapshots to object storage.
- **Alerting:** nothing monitors the stack itself.

## Remove from Kubernetes

    kubectl delete -k .

This deletes the namespace, including the passwords, the certificates and the
Elasticsearch volume claims.
