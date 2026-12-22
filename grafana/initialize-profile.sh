#!/bin/sh
# Run inside the Grafana container. Grafana's file provisioning does not
# support the default organization or the admin's display name.
set -eu
marker="$GF_PATHS_DATA/.profile-pending"
[ -f "$marker" ] || exit 0

api=http://127.0.0.1:3000/api
curl -fs --retry 45 --retry-connrefused --retry-delay 2 --max-time 5 "$api/health" >/dev/null || {
    echo "Grafana did not become ready for profile setup. Rerun deploy.sh to retry." >&2
    exit 1
}

update() {
    # The deployment generates a hex password. Feed it via stdin, not argv.
    printf 'user = "%s:%s"\n' "$GF_SECURITY_ADMIN_USER" "$(cat /run/secrets/grafana_admin)" |
        curl -fsS --config - --max-time 10 -X PUT -H 'Content-Type: application/json' \
            --data "$2" "$api/$1" >/dev/null
}

update org '{"name":"wOwww"}'
update user '{"name":"Eric","login":"admin"}'
rm "$marker"
