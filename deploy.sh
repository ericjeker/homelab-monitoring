#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

target=eric@dev-wowww-local.taila03665.ts.net
dest=/opt/homelab-monitoring
docker compose --profile ingest config --quiet
# shellcheck disable=SC2029  # dest is a fixed path defined on the control machine.
ssh "$target" "test -d '$dest' || sudo install -d -o eric -g eric -m 0750 '$dest'"
rsync -a compose.yml runtime.cfg ingest.cfg ingest-writers grafana victoria-metrics tests "$target:$dest/"

ssh "$target" bash -se <<'REMOTE'
cd /opt/homelab-monitoring
set -uo pipefail
export COMPOSE_PROFILES=ingest
docker network inspect reverse-proxy-docker-traefik_routing >/dev/null
install -d -m 0700 secrets ingest
# One private credential per writer. Only digests and fixed labels reach HAProxy.
(
    umask 077
    declare -A seen=()
    while read -r writer environment host extra; do
        [[ $writer =~ ^[a-z0-9_-]+$ && $environment =~ ^[a-z0-9_-]+$ &&
           $host =~ ^[a-z0-9_.-]+$ && -z $extra && ! ${seen[$writer]+x} ]] ||
            { echo "Invalid or duplicate ingest writer" >&2; exit 1; }
        seen[$writer]=1
        key="secrets/${writer}_auth"
        if [[ ! -e $key ]]; then
            token=$(openssl rand -hex 32)
            (set -C; printf 'Bearer %s\n' "$token" > "$key")
        fi
        grep -Eq '^Bearer [0-9a-f]{64}$' "$key"
        digest=$(tr -d '\n' < "$key" | sha256sum | cut -d' ' -f1 | tr a-f A-F)
        printf '%s extra_label=environment=%s&extra_label=host=%s\n' "$digest" "$environment" "$host"
    done < ingest-writers > ingest/writers.map.new
    test -s ingest/writers.map.new
    mv ingest/writers.map.new ingest/writers.map
)
INGEST_REVISION=$(sha256sum ingest.cfg ingest/writers.map | sha256sum | cut -d' ' -f1)
export INGEST_REVISION
if [[ ! -e secrets/grafana_admin ]]; then
    # Compose file secrets are bind mounts. Allow the container's Grafana
    # user to read the file, but keep the host directory private.
    openssl rand -hex 24 > secrets/grafana_admin
    chmod 0444 secrets/grafana_admin
fi
test -s secrets/grafana_admin
docker compose config --quiet
docker compose run -T --rm --no-deps victoria-metrics \
    -promscrape.config=/etc/victoria-metrics/scrape.yml -promscrape.config.dryRun </dev/null
docker compose run -T --rm --no-deps runtime-proxy haproxy -c -f /usr/local/etc/haproxy/haproxy.cfg </dev/null
docker compose run -T --rm --no-deps metrics-ingest -c -f /usr/local/etc/haproxy/haproxy.cfg </dev/null
# Only a fresh database uses the bootstrap password. Keep the marker until
# both API updates succeed so an interrupted first deployment can be retried.
docker compose run -T --rm --no-deps -l traefik.enable=false --entrypoint sh grafana -ec '
    if [ ! -s "$GF_PATHS_DATA/grafana.db" ]; then
        touch "$GF_PATHS_DATA/.profile-pending"
    fi
' </dev/null
docker compose up -d </dev/null
docker compose exec -T grafana sh < grafana/initialize-profile.sh
docker compose ps
REMOTE
