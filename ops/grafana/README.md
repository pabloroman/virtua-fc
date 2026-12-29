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
| `setup.sh` | run as root, e.g. from a Forge recipe | Installs and configures everything on the server |
| `sql/monitoring-role.sql` | run once by `setup.sh` | Read-only, column-scoped `alloy_monitor` role |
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

## 2. Set up the server (5 min)

Deploy first, so the files are on the box, and take a database backup. Then, in
Forge, create a **Recipe** that runs as **root** and run it on the server:

```bash
SITE=/home/forge/<your-site>      # .../<your-site>/current with zero-downtime deployments
bash $SITE/ops/grafana/setup.sh $SITE
```

(Without Forge recipes, run the same two lines over SSH in a `sudo -i` shell.)

`setup.sh` installs Alloy, creates the `alloy_monitor` database role with a
generated password, copies the config to `/etc/alloy/`, and lets the `alloy`
user read the Laravel logs. Check its output for warnings about the Redis
password and timezone.

Two safeguards keep monitoring from hurting the game: Alloy is capped at 400 MB
of memory (it normally uses ~100–200 MB), and the role's queries are cancelled
after 10 seconds.

## 3. Add the credentials and start it (3 min)

Over SSH, fill in the five `GCLOUD_` values from step 1. Don't put them in the
recipe: Forge would store the token with it.

```bash
sudo nano /etc/default/alloy
```

```bash
GCLOUD_PROM_URL="https://prometheus-prod-XX-prod-eu-west-X.grafana.net/api/prom/push"
GCLOUD_PROM_USER="123456"
GCLOUD_LOKI_URL="https://logs-prod-XXX.grafana.net/loki/api/v1/push"
GCLOUD_LOKI_USER="654321"
GCLOUD_API_TOKEN="glc_..."
```

```bash
sudo systemctl enable alloy
sudo systemctl restart alloy
sudo journalctl -u alloy -f        # watch for errors for a minute
```

Don't add Alloy as a Forge daemon: its package already runs it as a service.

Alloy has a built-in UI showing every component's health. It only listens on
localhost, so open it through an SSH tunnel from your laptop:

```bash
ssh -L 12345:localhost:12345 forge@<server-ip>
```

…then browse to <http://localhost:12345>. Everything should be green.

## 4. Import the dashboard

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

## 5. Connect Claude

1. Go to <https://claude.ai/customize/connectors>, find **Grafana Cloud**,
   connect it, and enter your stack URL (`https://<stack>.grafana.net`) when
   asked.
2. Start a **new** Claude Code session (connectors load at session start).
3. Ask things like *"how many people played VirtuaFC this week?"*, *"are
   there any stuck games?"* or *"could this run on a smaller server?"*.

---

## Day-to-day

- **Turning it off.** `sudo systemctl disable --now alloy` stops all monitoring
  and doesn't affect the game.
- **Config changes.** Deploys don't update `/etc/alloy/`. Run the recipe again,
  then `sudo systemctl restart alloy`.
- **Free tier limits.** At the time of writing the free tier includes 10k
  active metric series, 50 GB of logs and 14 days of retention
  (<https://grafana.com/pricing>). This setup should use a few thousand
  series. Check **Administration → Cost management / Usage** after a day.
- **Adding a product metric.** Add a query to `virtuafc-queries.yaml`, grant
  any new columns in `monitoring-role.sql` (and run that `GRANT` on the
  server: `setup.sh` doesn't touch an existing role), then update the config as
  above.
- **"Active" means a game with at least one match played was advanced.** It
  combines `games.updated_at` with the match milestones in `activation_events`,
  which survive when a finished tournament is deleted. It's an approximation:
  see the notes at the top of `virtuafc-queries.yaml`.
- **Stuck games.** The *Stuck games* stat counts games whose processing flag
  (`matchday_advancing_at`, `career_actions_processing_at`,
  `season_transitioning_at`) has been set for too long. Flags older than 3 days
  are treated as abandoned games and ignored. Investigate with `php artisan app:diagnose-stuck-game {game}`.
