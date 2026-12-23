# Homelab monitoring

Grafana and single-node VictoriaMetrics on `dev.lab.wowww.ch`. The default
dashboard shows the Debian VM, not the underlying Proxmox host. VictoriaMetrics
scrapes every 30 seconds and retains samples for 30 days.

The **wOwww** organization has three provisioned dashboards in **Homelab**:

- [Infrastructure overview](https://monitoring.lab.wowww.ch/d/homelab-overview):
  CPU, memory, storage, network and per-project resource totals.
- [Docker services](https://monitoring.lab.wowww.ch/d/homelab-docker):
  filter by environment, host, Compose project and service. Replicas are summed
  within a project. Container presence does not imply application health.
- [Monitoring health](https://monitoring.lab.wowww.ch/d/homelab-monitoring):
  scrape status, monitoring memory usage and limits, ingestion and storage.

### CoinUp dashboards

The [CoinUp folder](https://monitoring.lab.wowww.ch/dashboards/f/coinup/coinup)
contains five dashboards imported from the CoinUp workspace's
`ansible/roles/docker/files/monitoring/grafana/dashboards` directory:

- [CoinUp operations](https://monitoring.lab.wowww.ch/d/coinup-operations-overview)
- [API availability](https://monitoring.lab.wowww.ch/d/coinup-api-availability)
- [Docker services](https://monitoring.lab.wowww.ch/d/coinup-docker-services)
- [Host overview](https://monitoring.lab.wowww.ch/d/coinup-host-overview)
- [Process top](https://monitoring.lab.wowww.ch/d/coinup-process-top)

`grafana/coinup/` is provisioned separately from `grafana/dashboards/`.
The import includes dashboard definitions only. All CoinUp queries require
`environment="coinup-production"` in VictoriaMetrics so the local VM cannot
appear as the production server. Expect **No data** until a private metrics
feed supplies CoinUp's node, cAdvisor, process and API probe samples with
that label. Keep the original container `name` and `job="api-blackbox"` labels.

## Private access from a Tailscale client

1. Connect to the tailnet. `tailscale ping dev-wowww-local.taila03665.ts.net`
   should reach `100.110.24.87`. Use this Tailscale address even on the LAN.
2. Add the following entry to the **client's** hosts file (`/etc/hosts` on
   Linux/macOS, `C:\Windows\System32\drivers\etc\hosts` on Windows):

   ```text
   100.110.24.87 monitoring.lab.wowww.ch
   ```

   On Linux, `getent ahostsv4 monitoring.lab.wowww.ch` should return that address.
   The URL must use the hostname so both TLS and Traefik select the right site.
3. Visit <https://monitoring.lab.wowww.ch> and sign in as `admin`. Retrieve
   the initial password privately:

   ```sh
   ssh eric@dev-wowww-local.taila03665.ts.net 'cat /opt/homelab-monitoring/secrets/grafana_admin'
   ```

The password is generated on the server only. After changing it in Grafana,
the database holds the current password; the file is for initial setup only.

On a fresh Grafana database, `bash deploy.sh` runs `grafana/initialize-profile.sh`
inside Grafana to name the default organization `wOwww` and set the `admin`
user's display name to `Eric`. Subsequent deployments preserve the profile
and password. If setup is interrupted, rerun the deployment before changing
the initial password. The dashboard folder is managed separately by Grafana's
file provisioning and keeps its existing UID across deployments.

### DNS for multiple clients

MagicDNS supplies the VM's `ts.net` name, not custom application aliases. For
central management, have a private resolver reachable over Tailscale answer
`monitoring.lab.wowww.ch A 100.110.24.87`. In the Tailscale DNS panel, add its
Tailscale IP as a nameserver **restricted to `lab.wowww.ch`**. Clients must
accept Tailscale DNS. Remove the temporary hosts entry once split DNS works.

The `homelab-ansible` reverse proxy role obtains `*.lab.wowww.ch` from
Let's Encrypt through Cloudflare DNS-01. The wildcard is public in certificate
transparency logs. Keep the application address private; no public A/AAAA or
CNAME record, Funnel, custom root CA or inbound validation port is needed.
Grafana uses the shared certificate without requesting one for its own name.
`dev.lab.wowww.ch` is the inventory name and metrics label. Deployments
connect to the VM through its Tailscale hostname.

### Verify trusted HTTPS before setting up DNS

```sh
curl -fsS --resolve monitoring.lab.wowww.ch:443:100.110.24.87 \
  https://monitoring.lab.wowww.ch/api/health
```

Expect `"database": "ok"`. `/` redirects to login. The HTTPS Traefik router
matches the hostname and the direct peer's Tailscale address range, ignoring
forwarded headers. On this VM Tailscale filters spoofed tailnet sources;
keep its normal packet filtering enabled. A request to the LAN address with
that hostname should return Traefik's 404, even with `X-Forwarded-For` set.
No monitoring service publishes a host port. Only Grafana joins the existing
Traefik routing network; other containers on that network are inside the
trust boundary and Grafana still requires authentication.

## Deploy

The target uses Docker 29 with containerd snapshot storage, Compose,
Tailscale SSH, rsync, OpenSSL and the Ansible-managed Traefik network
`reverse-proxy-docker-traefik_routing`. Run from this checkout:

```sh
bash deploy.sh
```

This syncs the configuration to `/opt/homelab-monitoring`, validates it and
runs Compose. The sync does not delete remote files. Remove retired dashboard
files from the remote directory when deleting or renaming them in Git.
Dashboard JSON reloads automatically. For changes to bind-mounted startup
configuration (scrapes, data sources or proxy rules), recreate affected
services on the VM after deployment:

```sh
cd /opt/homelab-monitoring
docker compose up -d --force-recreate
```

Named volumes store Grafana's SQLite database and VictoriaMetrics history.
Avoid `docker compose down -v` on the VM. The 5 GiB free-space threshold
pauses ingestion when disk space is low; it is not a storage quota.

Node Exporter reads VM statistics through read-only host mounts. cAdvisor
uses host procfs for network counters and a socket-only HAProxy allowlist
for Docker and containerd metadata. The raw runtime sockets are mounted only
in the proxy, which has no network. No per-project container changes are
needed: Compose labels become `project` and `service`. `environment` and
`host` come from local scrape configuration. Future remote collectors should
set their own host and environment labels before forwarding samples.

## Checks

After at least two minutes of samples, run on the VM:

```sh
cd /opt/homelab-monitoring
python3 tests/check_metrics.py
docker compose stats --no-stream
```

For a multi-project test on a **separate local Linux Docker host**, use two
isolated fixtures with CoinUp's `api` and `dashboard` service names.
They run only `sleep`; no CoinUp checkout, credentials or endpoints are used.
The smoke stack also observes other Compose containers on the test host.

```sh
export COMPOSE_PROJECT_NAME=monitoring-smoke
export ROUTING_NETWORK=homelab-monitoring-test-edge
export MONITORED_HOST=local-test
docker network create --internal "$ROUTING_NETWORK"
mkdir -m 700 secrets
openssl rand -hex 24 > secrets/grafana_admin
chmod 444 secrets/grafana_admin
docker compose -p coinup-fixture -f tests/coinup-fixture.yml up -d
docker compose -p second-fixture -f tests/coinup-fixture.yml up -d
docker compose up -d
# Allow two minutes for discovery and rate samples.
python3 tests/check_metrics.py --fixtures
docker compose -p coinup-fixture -f tests/coinup-fixture.yml down
docker compose -p second-fixture -f tests/coinup-fixture.yml down
docker compose -p monitoring-smoke down -v
docker network rm "$ROUTING_NETWORK"
rm secrets/grafana_admin
rmdir secrets
unset COMPOSE_PROJECT_NAME ROUTING_NETWORK MONITORED_HOST
```
