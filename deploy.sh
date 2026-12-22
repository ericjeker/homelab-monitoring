#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

target=eric@dev-wowww-local.taila03665.ts.net
dest=/opt/homelab-monitoring
docker compose config --quiet
ssh "$target" "test -d '$dest' || sudo install -d -o eric -g eric -m 0750 '$dest'"
rsync -a compose.yml runtime.cfg grafana victoria-metrics tests "$target:$dest/"

ssh "$target" bash -se <<'REMOTE'
cd /opt/homelab-monitoring
docker network inspect reverse-proxy-docker-traefik_routing >/dev/null
install -d -m 0700 secrets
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
