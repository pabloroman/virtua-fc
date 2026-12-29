# Grafana monitoring for VirtuaFC

Production monitoring on Grafana Cloud (free tier): players, game health and
server headroom on one dashboard, plus Laravel logs, all readable by Claude
through the Grafana Cloud MCP connector.

```
Forge box (Ubuntu, native)                          Grafana Cloud (EU)
┌──────────────────────────────────────┐            ┌────────────────────────┐
│ Grafana Alloy                        │            │ Prometheus  (metrics)  │
│  ├─ node exporter    CPU/RAM/disk    │ ─metrics─► │ Loki        (logs)     │
│  ├─ postgres exporter + SQL counts   │            │ Dashboard              │
│  ├─ redis exporter   queue backlog   │ ──logs───► │ MCP ◄── Claude         │
│  └─ storage/logs/*.log               │            └────────────────────────┘
└──────────────────────────────────────┘
```

**What leaves the server.** The product metrics are aggregates: `COUNT(...)`
queries run on the box by a read-only Postgres role that can't see emails,
names, password hashes or job payloads. Grafana Cloud never connects to the
database. Laravel logs are shipped line by line with email addresses redacted.
Other personal data in a log entry (a name in an exception message, say) is
**not** redacted, so keep it out of `Log::` calls.

| File | Goes to | What it is |
|---|---|---|
| `alloy/config.alloy` | `/etc/alloy/config.alloy` | What Alloy collects and where it sends it |
| `alloy/virtuafc-queries.yaml` | `/etc/alloy/virtuafc-queries.yaml` | Product metrics as SQL (`virtuafc_*` metrics) |
| `sql/monitoring-role.sql` | run once in `psql` | Read-only, column-scoped `alloy_monitor` role |
| `dashboards/virtuafc-overview.json` | import in Grafana | The "VirtuaFC overview" dashboard |

The config was validated with Alloy v1.22.1, and the role and queries were run
against a minimal copy of the tables they use: the queries work under the role,
which is refused on `users.email`, `games.player_name` and `failed_jobs.payload`.

---

## 1. Create the Grafana Cloud stack (5 min)

1. Sign up at <https://grafana.com> (free plan). When asked for a region,
   pick **EU**: your players are in Spain.
2. In the Cloud Portal (`grafana.com/orgs/<your-org>`), open your stack and
   write down:
   - **Prometheus → Details**: the *Remote Write Endpoint* URL and the
     *Username / Instance ID*.
   - **Loki → Details**: the URL (append `/loki/api/v1/push`) and the
     *User*.
3. **Access Policies** → create a policy named `virtuafc-alloy` with scopes
   `metrics:write` and `logs:write`, then **Add token**. Copy the token: it
   is shown once.

## 2. Install Alloy on the server (5 min)

SSH in as `forge` (all commands need `sudo`):

```bash
sudo mkdir -p /etc/apt/keyrings
wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor | sudo tee /etc/apt/keyrings/grafana.gpg > /dev/null
echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" | sudo tee /etc/apt/sources.list.d/grafana.list
sudo apt-get update && sudo apt-get install -y alloy
```

Alloy uses ~100–200 MB of RAM.

## 3. Create the monitoring database role (2 min)

The files are already on the box once this branch is deployed. Below,
`SITE=/home/forge/<your-site>` (with zero-downtime deployments use
`.../<your-site>/current`), and `<db>` is `DB_DATABASE` from the site's `.env`.

```bash
SITE=/home/forge/<your-site>
sudo -u postgres psql -d <db> -v ON_ERROR_STOP=1 --single-transaction < $SITE/ops/grafana/sql/monitoring-role.sql
sudo -u postgres psql -d <db> -c '\password alloy_monitor'     # prompts for a new password
```

Check it works and is locked down (each command prompts for that password):

```bash
psql -h 127.0.0.1 -U alloy_monitor -d <db> -c "SELECT COUNT(*) FROM games"   # works
psql -h 127.0.0.1 -U alloy_monitor -d <db> -c "SELECT email FROM users"     # permission denied
```

## 4. Configure Alloy (5 min)

```bash
sudo cp $SITE/ops/grafana/alloy/config.alloy /etc/alloy/config.alloy
sudo cp $SITE/ops/grafana/alloy/virtuafc-queries.yaml /etc/alloy/virtuafc-queries.yaml
sudo nano /etc/default/alloy
```

Keep the existing lines in `/etc/default/alloy` and append:

```bash
GCLOUD_PROM_URL="https://prometheus-prod-XX-prod-eu-west-X.grafana.net/api/prom/push"
GCLOUD_PROM_USER="123456"
GCLOUD_LOKI_URL="https://logs-prod-XXX.grafana.net/loki/api/v1/push"
GCLOUD_LOKI_USER="654321"
GCLOUD_API_TOKEN="glc_..."
VIRTUAFC_PG_DSN="postgresql://alloy_monitor:<password>@127.0.0.1:5432/<db>?sslmode=disable"
VIRTUAFC_LOG_GLOB="/home/forge/<your-site>/storage/logs/*.log"
```

That file now holds secrets, so lock it down:

```bash
sudo chown root:alloy /etc/default/alloy
sudo chmod 640 /etc/default/alloy
```

**Let Alloy read the Laravel logs.** It runs as the `alloy` user, and Forge
home directories aren't readable by other users. Grant read access to just the
log directory with ACLs (the `-d` default ACL covers new daily log files):

```bash
sudo apt-get install -y acl
sudo setfacl -m u:alloy:x /home/forge /home/forge/<your-site> /home/forge/<your-site>/storage
sudo setfacl -m u:alloy:rx /home/forge/<your-site>/storage/logs
sudo setfacl -d -m u:alloy:r /home/forge/<your-site>/storage/logs
sudo setfacl -m u:alloy:r /home/forge/<your-site>/storage/logs/*.log
sudo -u alloy ls /home/forge/<your-site>/storage/logs     # should list the logs
```

(With zero-downtime deployments, `storage` is a shared directory: grant
the ACLs on the real path that `current/storage` points to.)

Log times are read as UTC. If `APP_TIMEZONE` is set to something else, change
`location` in the `stage.timestamp` block of `config.alloy` to match.

## 5. Start it

```bash
sudo systemctl enable --now alloy
sudo systemctl restart alloy
sudo journalctl -u alloy -f        # watch for errors for a minute
```

Alloy has a built-in UI showing every component's health. It only listens on
localhost, so open it through an SSH tunnel from your laptop:

```bash
ssh -L 12345:localhost:12345 forge@<server-ip>
```

…then browse to <http://localhost:12345>. Everything should be green.

## 6. Import the dashboard

In Grafana: **Dashboards → New → Import → Upload JSON file** →
`dashboards/virtuafc-overview.json`. Pick your `grafanacloud-…-prom` and
`grafanacloud-…-logs` data sources in the dropdowns at the top if they aren't
preselected.

The product numbers appear within ~5 minutes (the queries are cached for 5
minutes). Trend lines build up from now on: there's no history from before
Alloy was installed.

Optional: **Connections → Linux Server → Install dashboards** gives you
Grafana's prebuilt node dashboards too; the config already uses the job
names they expect.

## 7. Connect Claude

1. Go to <https://claude.ai/customize/connectors>, find **Grafana Cloud**,
   connect it, and enter your stack URL (`https://<stack>.grafana.net`) when
   asked.
2. Start a **new** Claude Code session (connectors load at session start).
3. Ask things like *"how many people played VirtuaFC this week?"*, *"are
   there any stuck games?"* or *"could this run on a smaller server?"*.

---

## Day-to-day

- **Free tier limits.** At the time of writing the free tier includes 10k
  active metric series, 50 GB of logs and 14 days of retention
  (<https://grafana.com/pricing>). This setup should use a few thousand
  series. Check **Administration → Cost management / Usage** after a day.
- **Adding a product metric.** Add a query to `virtuafc-queries.yaml`, grant
  any new columns in `monitoring-role.sql` (and run that `GRANT` on the
  server), copy the YAML to `/etc/alloy/` and `sudo systemctl restart alloy`.
- **"Active" means a game with at least one match played was advanced.** It
  combines `games.updated_at` with the match milestones in `activation_events`,
  which survive when a finished tournament is deleted. It's an approximation:
  see the notes at the top of `virtuafc-queries.yaml`.
- **Stuck games.** The *Stuck games* stat counts games whose processing flag
  (`matchday_advancing_at`, `career_actions_processing_at`,
  `season_transitioning_at`) has been set for too long. Flags older than 3 days
  are treated as abandoned games and ignored. Investigate with `php artisan app:diagnose-stuck-game {game}`.
