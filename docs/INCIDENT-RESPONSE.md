# OpenProject Incident Response Runbook

This runbook documents the failure modes that have hit the Live Solutions
OpenProject Docker Compose deployment, the automatic recovery that the
2026-10 hardening added, and the manual recovery ladder for when the
automation does not fire.

It is stored in `docs/` (not the upstream `README.md`) so it survives
`git pull origin stable/17`.

---

## 1. The 2026-10-08 incident — what we lost 4 days of uptime to

### 1.1 Timeline (UTC)

| Time | Event |
|---|---|
| 20:32 → 21:00 | Postgres `db` container repeatedly failed to fork the autovacuum worker: `could not fork "autovacuum worker" process: Resource temporarily unavailable` (12+ times over ~75 minutes). This is cgroup PIDs.max exhaustion under heavy GoodJob scheduling, **not** OOM. |
| 21:49:32 | `db` received `received fast shutdown request` and shut down cleanly (exit 0). |
| 21:49:32-33 | `proxy` exited 0; `hocuspocus` exited 143 (SIGTERM). All part of the `docker stop` cascade. |
| 21:49:42 | `web`, `worker`, `cron`, `relay` were SIGKILL'd (exit 137). They were stuck in GoodJob scheduler threads and Postgres connection retries and could not release within Docker's 10-second default stop grace period. |
| Oct 9 → Oct 13 | Stack stayed down. `restart: unless-stopped` did not bring it back because the whole stack had been brought down with `docker compose down`/equivalent. No boot-time supervisor was wired up to revive it. |

### 1.2 What the hardening now prevents

| Failure category | Before | After |
|---|---|---|
| (a) WSL/Docker daemon restart | Stack stays down indefinitely (no boot orchestrator) | `openproject-watchdog` recovers within 5 min of the daemon coming back |
| (b) Single-container crash | `restart: unless-stopped` revives it within ~10s | Same, but healthcheck is now correct (no more autoheal restart loop on a misconfigured probe) |
| (c) Whole-stack down (`docker compose down` or full power loss) | Stack stays down indefinitely | Watchdog detects the missing services and runs `docker compose up -d` within 5 min |
| (d) Postgres PID/OOM cascade | 10s stop grace → SIGKILL cascade, cgroup PIDs.max hits | `stop_grace_period: 60s` drains cleanly, `pids_limit: 8192` raises the cap above the observed peak, `depends_on: service_healthy` prevents web from starting before db is ready |

---

## 2. Automatic recovery layers (in order of priority)

### 2.1 Docker restart policy

Every service in `docker-compose.override.yml` has `restart: unless-stopped`.
A container that crashes is restarted by Docker within ~10 seconds. This
handles individual service failures (e.g. web OOM, worker segfault).

**Limitation:** does NOT bring back a container that was deliberately stopped
with `docker stop` or `docker compose down`. The watchdog (2.4) covers that.

### 2.2 Healthchecks

Every service in the override now has a real healthcheck:

- **db**: `pg_isready` against the configured `POSTGRES_USER`/`POSTGRES_DB`, 10s interval, 5 retries, 30s start_period.
- **cache**: bash `/dev/tcp` to 11211, sends `version`, greps for `VERSION` in the response.
- **proxy**: `wget http://127.0.0.1/healthz` (Caddy's own endpoint, no backend dependency).
- **web**: `curl http://127.0.0.1:8080/health_checks/default` **with `Host: projects.livesolutionsnow.com` and `X-Forwarded-Proto: https` headers**. Without those headers, Rails returns 301/400 because `OPENPROJECT_HOST__NAME` validation rejects the request — see `scripts/env.sh:14-19`. The previous healthcheck was therefore always failing, which made autoheal think web was sick and restart-loop it.
- **hocuspocus**: TCP connect to 1234 (unchanged).
- **relay**: TCP connect to 587 (unchanged).

### 2.3 Depends-on healthy

`web`, `worker`, `cron`, and `proxy` now use:

```yaml
depends_on:
  db:
    condition: service_healthy
  cache:
    condition: service_healthy
  seeder:
    condition: service_completed_successfully
```

Combined with the corrected healthchecks, this means: web does not start
until db is *ready to accept queries*, not just until the container exists.

### 2.4 Watchdog (the safety net)

`openproject-watchdog` is a one-off container running on the `docker:29-cli`
image. Every `WATCHDOG_INTERVAL_SECONDS` (default 300) it:

1. Runs `docker compose ps --services --filter status=running` against
   the `openproject` project.
2. Compares the result against `WATCHDOG_REQUIRED_SERVICES` (default
   `db cache proxy web worker cron relay hocuspocus`).
3. For any missing service, first runs `docker compose start <svc>` (to
   bring back containers that are `Exited` after a SIGKILL or stop), then
   runs `docker compose up -d --remove-orphans` to create containers
   that were never created (e.g. after `docker compose down` wiped the
   whole project) and to clean up any orphans.

The watchdog lives in a **separate compose project** (`openproject-watchdog`,
defined in `docker-compose.watchdog.yml`) so that `docker compose down` of
the main `openproject` project does NOT take the watchdog down with it.
This is essential — otherwise a `down` would defeat the entire purpose of
having a watchdog.

Manage the watchdog via `scripts/watchdog-up.sh` (idempotent bring-up).
The script tails the logs and exits after a few seconds, leaving the
watchdog running in the background.

### 2.5 Autoheal

`autoheal` is now throttled: `AUTOHEAL_INTERVAL=60` (was 30) and
`AUTOHEAL_START_PERIOD=600` (10 min). This prevents autoheal from
re-checking web inside its 60s start_period and thrashing during a normal
restart loop.

---

## 3. First-thing checks (when the site is reported down)

Run these in order. Most incidents are caught by the watchdog and recover
on their own within 5 minutes.

```bash
# 1. Is systemd running on this WSL host at all?
systemctl is-system-running   # expect: running or degraded

# 2. Is the compose project visible?
cd /home/anthonyturgman/openproject
docker compose ps              # expect: 9 services (incl. openproject-watchdog)
docker compose ps -a           # add -a to see Exited containers

# 3. What does the watchdog think?
docker logs --tail 50 openproject-watchdog
#   "all 8 required services running (8/8)"   → watchdog is healthy
#   "only N/8 required services running"      → watchdog is recovering
#   empty / container not running             → watchdog itself died, restart it:
docker compose up -d openproject-watchdog

# 4. Run the full health check.
./scripts/health-check.sh
#   Exit 0 → all green.
#   Non-zero → see the WARN/FAIL line; cross-reference with §4.

# 5. If a service is stuck "unhealthy", what is it actually saying?
docker inspect <svc> --format '{{json .State.Health}}' | python3 -m json.tool
docker logs --tail 200 <svc>
```

---

## 4. Manual recovery ladder

Work top-down. Stop and re-evaluate after each step.

### 4.1 Single service down

```bash
docker compose up -d <svc>          # preferred — idempotent, restarts deps
# or
docker compose restart <svc>        # if you just want a clean restart
```

If the service keeps exiting immediately, check `docker logs --tail 200 <svc>`
for the actual error. The most common reasons post-2026-10 are:

- **db**: cgroup PIDs.max still hit (verify `pids_limit: 8192` in the
  override; if the cap is being raised and the cap is still being hit,
  see §4.5 below).
- **web/worker/cron**: GoodJob database error. Verify db is healthy first
  (`docker compose ps db`).
- **proxy**: Caddyfile syntax error. `docker logs <proxy>` and
  `docker exec <proxy> caddy validate --config /etc/caddy/Caddyfile`.

### 4.2 Multiple services down

```bash
docker compose up -d                # idempotent; only restarts the down ones
```

### 4.3 Whole stack down

This is exactly the 2026-10-08 failure mode. The watchdog should
self-recover within 5 minutes. If it does not:

```bash
docker compose up -d                # bring it up manually
docker logs --tail 50 openproject-watchdog   # confirm watchdog is alive
./scripts/health-check.sh
```

If `openproject-watchdog` itself is not running, bring it up via its
own separate compose project:

```bash
./scripts/watchdog-up.sh
```

(The watchdog is intentionally in a separate compose project so this
script works even when the main `docker compose` operations fail.)

### 4.4 Stuck "unhealthy" container

The Docker healthcheck may pass once you restart the container but
Compose still calls it unhealthy if the previous streak failed. Bounce it:

```bash
docker compose restart <svc>
sleep 30
docker compose ps <svc>             # expect: (healthy) within 30-90s
```

If it still shows unhealthy, check the actual health log:

```bash
docker inspect <svc> --format '{{json .State.Health}}' | python3 -m json.tool
```

The `.Log` array has the most recent 5 healthcheck attempts with
exit code and output. Cross-reference with the healthcheck definition in
`docker-compose.override.yml`.

### 4.5 DB-specific — PID storm

If `db` is failing `pg_isready` and the logs show
`could not fork "autovacuum worker" process: Resource temporarily unavailable`:

```bash
# 1. Verify the cgroup PID limit is in effect.
docker inspect openproject-db-1 --format '{{.HostConfig.PidsLimit}}'
#   expect: 8192

# 2. Check the current PID count.
docker exec openproject-db-1 sh -c 'cat /proc/sys/kernel/pid_max; \
  ls /proc | grep -c "^[0-9]"'   # 2nd number is in-use PIDs

# 3. Find the long-running queries that are holding connections.
docker exec openproject-db-1 psql -U postgres -d openproject -c "
  SELECT pid, state, query_start, LEFT(query, 80) AS query
  FROM pg_stat_activity
  WHERE state != 'idle' AND pid != pg_backend_pid()
  ORDER BY query_start;"

# 4. If there are clearly stuck queries, terminate them.
docker exec openproject-db-1 psql -U postgres -d openproject -c "
  SELECT pg_terminate_backend(pid) FROM pg_stat_activity
  WHERE state IN ('idle in transaction', 'disabled')
    AND query_start < NOW() - INTERVAL '5 minutes';"
```

If PID pressure is chronic (a regular occurrence), consider:

- Raising `RAILS_MAX_THREADS` downward (currently 16, set in
  `docker-compose.yml:27`).
- Raising `pids_limit` further (e.g. 16384).
- Investigating which worker is producing the long-running queries.

### 4.6 Lost data / database corruption

If the database is corrupt or data is missing:

```bash
# 1. Identify the most recent backup.
ls -1 backups/ | grep manifest

# 2. Restore (uses the control-plane compose file).
RESTORE_TIMESTAMP=<ts> \
  docker compose -f docker-compose.yml -f docker-compose.control.yml run --rm restore

# 3. Start the stack.
docker compose up -d

# 4. Validate.
./scripts/health-check.sh
```

See `docs/UPGRADE_HARDENING.md` §9 for the full disaster-recovery checklist.

---

## 5. Reading the watchdog's logs

```bash
docker logs openproject-watchdog
```

Successful cycles look like:

```
[2026-10-23T21:14:13Z] [openproject-watchdog] all 8 required services running
```

There is no `(8/8)` suffix in that message — the earlier version of this
document showed one, and it was wrong. The required-service list is printed
once at startup instead:

```
[2026-10-13T20:24:03Z] [openproject-watchdog] starting; interval=300s required=db cache proxy web worker cron relay hocuspocus
[2026-10-13T20:24:03Z] [openproject-watchdog] work_dir=/home/anthonyturgman/openproject
```

Recovery cycles look like:

```
[2026-10-14T00:36:08Z] [openproject-watchdog] missing services: proxy web worker cron
[2026-10-14T00:36:08Z] [openproject-watchdog] starting service: proxy
[2026-10-14T00:36:08Z] [openproject-watchdog] compose(start):  Container openproject-proxy-1 Started
[2026-10-14T00:36:08Z] [openproject-watchdog] running 'docker compose up -d --remove-orphans' to ensure full stack
[2026-10-14T00:36:08Z] [openproject-watchdog] compose(up):  Container openproject-web-1 Healthy
[2026-10-14T00:36:08Z] [openproject-watchdog] recovery complete
```

The two recovery phases are logged differently: `compose(start):` lines come
from phase 1 (`docker compose start <svc>`, which brings back a container
that exists but has Exited) and `compose(up):` lines come from phase 2
(`docker compose up -d --remove-orphans`, which creates never-created
containers and clears orphans). The older examples in this document used a
`compose:` prefix for both and a `docker compose up -d succeeded` line that
the script never emits.

If you see `recovery partial (start_rc=N up_rc=N); will retry next cycle`:
one of the two recovery phases returned a non-zero exit — `start` failed for
one or more services, or the `up -d --remove-orphans` call failed. The most
common causes are a port conflict or a stale container. The watchdog will
retry every interval; if it never succeeds, follow §4.3.

---

## 6. Autoheal vs watchdog — when each fires

| Tool | What it does | When it fires |
|---|---|---|
| Docker `restart: unless-stopped` | Restarts a single crashed container | Immediately on crash, ~10s |
| `autoheal` (willfarrell/autoheal) | Restarts a container whose healthcheck is failing | Every `AUTOHEAL_INTERVAL` (60s), after `AUTOHEAL_START_PERIOD` (10 min) |
| `openproject-watchdog` (this stack) | Runs `docker compose up -d` if any required service is missing | Every `WATCHDOG_INTERVAL_SECONDS` (300s) |

In practice:

- A single web process crash → `restart: unless-stopped` handles it.
- A web process that boots but is sick (e.g. deadlocked) → `autoheal` notices
  the failed healthcheck and restarts it.
- The whole stack being down (the 2026-10-08 case) → only the watchdog can
  recover it.

---

## 7. Configuration reference

All hardening lives in `docker-compose.override.yml` (read by compose on
top of the upstream `docker-compose.yml`). Key entries:

| Service | Setting | Value | Why |
|---|---|---|---|
| `db` | `deploy.resources.limits.pids` | `8192` | Raises cgroup PIDs.max above the observed PID storm peak. |
| `db` | `stop_grace_period` | `60s` | Gives Postgres time to drain backends + checkpoint on shutdown. |
| `cache` | healthcheck | `version` over `/dev/tcp/11211` | Proves memcached is responding, not just that the port is open. |
| `proxy` | `stop_grace_period` | `30s` | Caddy drains in-flight HTTP requests before SIGKILL. |
| `web`/`worker`/`cron` | `stop_grace_period` | `60s` | GoodJob scheduler threads and DB connection pool need time to release. |
| `web` | healthcheck | adds `Host:` + `X-Forwarded-Proto:` | Without these, Rails rejects the request and the healthcheck always fails. |
| `web`/`worker`/`cron`/`proxy` | `depends_on: condition: service_healthy` | — | Don't start until dependencies are actually ready. |
| `autoheal` | `AUTOHEAL_INTERVAL` | `60` | Don't re-check web inside its 60s start_period. |
| `openproject-watchdog` | new service | `docker:29-cli` + `scripts/watchdog-loop.sh` | The safety net for full-stack failures. **The image tag is load-bearing** — keep it in sync with the host Docker engine (29.9.2 as of 2026-10-23). Pinning `docker:27-cli` against a 29.x engine makes every `docker compose` call inside the watchdog fail with "container X is not running" because of an API version mismatch, and the watchdog itself gets SIGKILL'd. This is not a cosmetic pin: it is the exact configuration that disabled this watchdog once already. |

### 7.1 Other stacks are supervised elsewhere

This document covers the `openproject` project only. The `cad-hub`,
`open-cad`, `freecad` and `buzz-prod` projects were stopped simultaneously on
2026-10-08 and stayed down for two weeks; they are now supervised by a
separate multi-project supervisor.

| What | Where |
|---|---|
| Supervisor source | `~/ai-stack/stack-supervisor/` |
| Supervisor container | `stack-supervisor` (compose project `stack-supervisor`) |
| Layer-2 watchdog-of-watchdog | `stack-supervisor-ensure.{service,timer}` (user systemd) |
| Public aggregate status | `https://status.livesolutionsnow.com/` and `/status.json` |
| Session notes | `~/ai-stack-logs/PROGRESS-20261023-stack-supervisor.md` |

The supervisor probes those projects from **inside** the tunnel network
(`ai-stack_ai-net`), which is the only vantage point that can see them
truthfully: `cad.livesolutionsnow.com` is behind Cloudflare Access, so an
unauthenticated public check receives the login page and always looks healthy.

---

## 8. Deferred work (not yet implemented)

The following were identified during the 2026-10-08 hardening but require
`sudo` to install systemd units, which has been deferred pending approval:

- **`openproject-boot.service`** — a systemd `oneshot` unit that runs
  `docker compose up -d` for this stack on every WSL boot. Mirrors the
  existing `/etc/systemd/system/ai-stack-boot.service` for the ai-stack
  project. Would make the watchdog's recovery instant after a host reboot
  instead of waiting up to 5 minutes for the watchdog's next cycle.

- **`openproject-vacuum.{service,timer}`** — a weekly
  `VACUUM (ANALYZE) ; SELECT pg_stat_reset();` against the openproject
  database, scheduled Sunday 03:00 local time. Reduces autovacuum
  pressure (the kind that produced the 2026-10-08 PID storm in the
  first place) by keeping bloat low.

When these are installed, this section should be removed.

---

## 9. File map

| File | Purpose |
|---|---|
| `docker-compose.override.yml` | All hardening (healthchecks, stop_grace_periods, depends_on, pids_limit, watchdog service). |
| `scripts/watchdog-loop.sh` | The watchdog's loop. POSIX sh. Runs inside the `openproject-watchdog` container. |
| `scripts/health-check.sh` | The 17-step validation. Used manually and by the watchdog indirectly. |
| `docs/INCIDENT-RESPONSE.md` | This file. |
| `docs/UPGRADE_HARDENING.md` | Backup/restore/upgrade procedures. Independent of reliability. |
| `Dockerfile` | Custom OpenProject image build (unchanged by this hardening). |
| `proxy/Caddyfile` | Caddy config; `/healthz` endpoint is used by the proxy healthcheck. |

---

## 10. References

- Docker healthcheck spec: <https://docs.docker.com/reference/compose-file/services/#healthcheck>
- Docker `pids_limit`: <https://docs.docker.com/reference/compose-file/services/#pids_limit>
- Docker `stop_grace_period`: <https://docs.docker.com/reference/compose-file/services/#stop_grace_period>
- OpenProject Docker upgrade docs: <https://www.openproject.org/docs/installation-and-operations/installation/docker/>
- Upstream compose repo: <https://github.com/opf/openproject-docker-compose>
