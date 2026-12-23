#!/bin/bash
# Creates the users, retention policy and index template. Safe to re-run.
set -euo pipefail
es() {
  local method=$1 path=$2
  shift 2
  curl -sS --fail-with-body --connect-timeout 5 --max-time 60 --cacert /certs/ca.crt -K <(printf 'user = "elastic:%s"\n' "$ELASTIC_PASSWORD") \
    -X "$method" -H 'Content-Type: application/json' "https://elasticsearch:9200$path" "$@"
  echo
}
until es GET '/_cluster/health?wait_for_status=yellow&timeout=30s'; do sleep 5; done

es POST /_security/user/kibana_system/_password -d @- <<EOF
{"password": "$KIBANA_PASSWORD"}
EOF
es PUT /_security/role/logstash_writer -d @- <<'EOF'
{
  "cluster": ["monitor"],
  "indices": [{
    "names": ["logs-docker.container-*"],
    "privileges": ["auto_configure", "create_doc"]
  }]
}
EOF
es PUT /_security/user/logstash_writer -d @- <<EOF
{"password": "$LOGSTASH_PASSWORD", "roles": ["logstash_writer"]}
EOF
# Retention: logs are deleted 30 days after rollover.
es PUT /_ilm/policy/docker-logs -d @- <<'EOF'
{
  "policy": {
    "phases": {
      "hot": {"actions": {"rollover": {"max_age": "1d", "max_primary_shard_size": "25gb"}}},
      "delete": {"min_age": "30d", "actions": {"delete": {}}}
    }
  }
}
EOF
es PUT /_index_template/docker-logs -d @- <<'EOF'
{
  "index_patterns": ["logs-docker.container-*"],
  "priority": 200,
  "data_stream": {},
  "composed_of": ["logs@mappings", "logs@settings", "ecs@mappings"],
  "template": {
    "settings": {
      "index.lifecycle.name": "docker-logs",
      "index.number_of_shards": 1,
      "index.number_of_replicas": 0
    }
  }
}
EOF
echo "setup complete"
