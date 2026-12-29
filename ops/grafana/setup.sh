#!/usr/bin/env bash
# Installs and configures Grafana Alloy on the production box. Run as root,
# after deploying (see ops/grafana/README.md):
#
#   bash /home/forge/<your-site>/ops/grafana/setup.sh /home/forge/<your-site>
#
# With zero-downtime deployments, use .../<your-site>/current in both places.
# Safe to re-run: it refreshes the config files and keeps existing credentials.
# It doesn't start Alloy, because the Grafana Cloud credentials are added by hand.
set -euo pipefail

SITE=${1:?usage: setup.sh /home/forge/<your-site>}
ENV_FILE=/etc/default/alloy

# postgres can't enter root's home, and psql warns about it
cd /tmp

DB=$(grep '^DB_DATABASE=' "$SITE/.env" | cut -d= -f2- | tr -d "\"'\r")
# The real path: `storage` is a symlink with zero-downtime deployments
LOGS=$(readlink -f "$SITE/storage/logs")

echo "==> Installing Alloy"
export DEBIAN_FRONTEND=noninteractive
mkdir -p /etc/apt/keyrings
wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/grafana.gpg
echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" > /etc/apt/sources.list.d/grafana.list
apt-get update
apt-get install -y alloy acl

# If memory runs out, Alloy should be killed rather than Postgres or a worker
mkdir -p /etc/systemd/system/alloy.service.d
printf '[Service]\nMemoryMax=400M\n' > /etc/systemd/system/alloy.service.d/memory.conf
systemctl daemon-reload

echo "==> Creating the monitoring role in database $DB"
if [ -z "$(sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname = 'alloy_monitor'")" ]; then
    sudo -u postgres psql -d "$DB" -v ON_ERROR_STOP=1 --single-transaction < "$SITE/ops/grafana/sql/monitoring-role.sql"
fi

echo "==> Configuring Alloy"
cp "$SITE/ops/grafana/alloy/config.alloy" "$SITE/ops/grafana/alloy/virtuafc-queries.yaml" /etc/alloy/
# Restrict the file before any secret goes into it
chown root:alloy "$ENV_FILE"
chmod 640 "$ENV_FILE"
if ! grep -q '^VIRTUAFC_PG_DSN=' "$ENV_FILE"; then
    PASS=$(openssl rand -hex 24)
    # Through stdin, so the password never shows up in the process list
    echo "ALTER ROLE alloy_monitor PASSWORD '$PASS'" | sudo -u postgres psql -v ON_ERROR_STOP=1
    cat >> "$ENV_FILE" <<EOF

VIRTUAFC_PG_DSN="postgresql://alloy_monitor:$PASS@127.0.0.1:5432/$DB?sslmode=disable"
VIRTUAFC_LOG_GLOB="$LOGS/*.log"
GCLOUD_PROM_URL=""
GCLOUD_PROM_USER=""
GCLOUD_LOKI_URL=""
GCLOUD_LOKI_USER=""
GCLOUD_API_TOKEN=""
EOF
fi

echo "==> Letting the alloy user read the Laravel logs"
# Pass-through only (x) on the parent directories, read on the logs themselves
DIR=$(dirname "$LOGS")
while [ "$DIR" != "/" ]; do
    setfacl -m u:alloy:x "$DIR"
    DIR=$(dirname "$DIR")
done
setfacl -m u:alloy:rx "$LOGS"
setfacl -d -m u:alloy:r "$LOGS" # new daily log files
find "$LOGS" -maxdepth 1 -name '*.log' -exec setfacl -m u:alloy:r {} +

echo "==> Checks"
sudo -u alloy ls "$LOGS"
if grep '^APP_TIMEZONE=' "$SITE/.env" | grep -qv 'UTC'; then
    echo "WARNING: APP_TIMEZONE isn't UTC. Set the same zone as 'location' in /etc/alloy/config.alloy."
fi
if grep '^REDIS_PASSWORD=' "$SITE/.env" | tr -d "\"'\r" | grep -qvE '=(null)?$'; then
    echo "WARNING: REDIS_PASSWORD is set, but config.alloy connects to Redis without one. Queue panels will be empty."
fi
free -h
echo "Done. Next: fill in the GCLOUD_ values in $ENV_FILE and start Alloy."
