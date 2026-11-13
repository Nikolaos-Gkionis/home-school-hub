# Moving HomeSchool Hub to a new droplet

Runbook for redeploying to a **fresh DigitalOcean droplet** while keeping the live data from the current one. The general Kamal, DNS and secrets setup is in [`DEPLOYMENT_KAMAL.md`](DEPLOYMENT_KAMAL.md). This file covers only the move.

| | Old | New |
|---|---|---|
| Droplet IP | `161.35.185.189` | `NEW_DROPLET_IP` (fill in) |
| Hostname | `homeschool.peponi.to` | `homeschool.peponi.to` (unchanged) |
| Data | Docker volume `home_school_hub_storage` | restored from the old volume |

All user data is in that one volume. It holds `storage/production*.sqlite3` (app, cache, queue and cable databases) and Active Storage files. Moving the volume moves the app.

---

## 1. Create the droplet

- **Image:** Ubuntu 24.04 LTS (x86_64). The image is built for `amd64` (`builder.arch` in `deploy.yml`).
- **Size:** 1 GB RAM / 1 vCPU is enough for a family-sized install, since Puma and Solid Queue share one process. Choose 2 GB if more families are on it.
- **Region:** London (`lon1`) to sit near UK users.
- **Auth:** add the same SSH key Kamal uses (`~/.ssh/id_ed25519`, see `ssh.keys` in `deploy.yml`).
- **Backups:** turn on DO weekly backups, or set up the volume backup in §7.
- **Firewall:** inbound 22 (ideally only your IP), 80 and 443.

Check that you can log in:

```bash
ssh -i ~/.ssh/id_ed25519 root@NEW_DROPLET_IP 'uname -a'
```

## 2. Point Kamal at the new server and install Docker

In `config/deploy.yml`:

```yaml
servers:
  web:
    - NEW_DROPLET_IP
```

Then install Docker on the new host. This does not deploy the app yet:

```bash
bin/kamal server bootstrap
```

## 3. Take a consistent copy of the data (start of downtime)

Stop the app on the **old** droplet so SQLite isn't being written during the copy:

```bash
# From the old config (servers: 161.35.185.189), or directly over SSH:
ssh root@161.35.185.189 'docker ps --filter label=service=home_school_hub -q | xargs -r docker stop'

ssh root@161.35.185.189 \
  'docker run --rm -v home_school_hub_storage:/data -v /root:/backup alpine \
     tar czf /backup/hsh-storage.tgz -C /data .'
```

Copy it across, using your laptop as the relay so the droplets don't need keys for each other:

```bash
scp -3 root@161.35.185.189:/root/hsh-storage.tgz root@NEW_DROPLET_IP:/root/
```

Also keep a copy on your laptop:

```bash
scp root@161.35.185.189:/root/hsh-storage.tgz ~/Backups/hsh-storage-$(date +%F).tgz
```

## 4. Restore into the new volume

The container runs as uid/gid **1000** (`rails` user in the `Dockerfile`), so fix ownership after unpacking:

```bash
ssh root@NEW_DROPLET_IP '
  docker volume create home_school_hub_storage &&
  docker run --rm -v home_school_hub_storage:/data -v /root:/backup alpine \
    sh -c "tar xzf /backup/hsh-storage.tgz -C /data && chown -R 1000:1000 /data && ls -la /data"'
```

You should see `production.sqlite3`, `production_cache.sqlite3`, `production_queue.sqlite3` and `production_cable.sqlite3`.

## 5. Move DNS

In Namecheap → **Advanced DNS**, change the `homeschool` **A** record to `NEW_DROPLET_IP`. Use a low TTL. Wait until it resolves:

```bash
dig +short homeschool.peponi.to A   # must print NEW_DROPLET_IP
```

Let's Encrypt validates over HTTP against this record, so don't continue until it shows the new IP.

## 6. Deploy

```bash
bin/kamal setup            # proxy + registry login + first deploy
curl -fsS https://homeschool.peponi.to/up && echo OK
```

`bin/docker-entrypoint` runs `db:prepare`, so any pending migrations run against the restored data on boot.

Check:

- [ ] Sign in as a parent and as a learner; progress, plans and badges are all there.
- [ ] Open a lesson. Oak content loads, so `OAK_API_TOKEN` is set.
- [ ] Send an invitation. The email arrives through Brevo (`BREVO_API_KEY`, `MAILER_FROM`).
- [ ] `bin/kamal logs` shows Solid Queue running inside Puma (`SOLID_QUEUE_IN_PUMA`).

## 7. Backups on the new droplet

Run a nightly backup of the main database. It uses SQLite's online `.backup` through the `sqlite3` binary already in the app image, so the app keeps running. It keeps 14 days.

On the new droplet, create `/root/hsh-backup.sh`:

```bash
#!/bin/sh
set -eu
mkdir -p /root/backups
c=$(docker ps -q --filter label=service=home_school_hub --filter label=role=web | head -n1)
[ -n "$c" ] || { echo "app container not running" >&2; exit 1; }
f="production-$(date +%F).sqlite3"
docker exec "$c" sqlite3 /rails/storage/production.sqlite3 ".backup /tmp/$f"
docker cp "$c:/tmp/$f" "/root/backups/$f" && docker exec "$c" rm -f "/tmp/$f"
gzip -f "/root/backups/$f"
find /root/backups -name 'production-*.sqlite3.gz' -mtime +14 -delete
```

Then:

```bash
chmod +x /root/hsh-backup.sh && /root/hsh-backup.sh && ls -la /root/backups
echo '15 3 * * * root /root/hsh-backup.sh >> /var/log/hsh-backup.log 2>&1' > /etc/cron.d/hsh-backup
```

Copy `/root/backups` off the server from time to time, or turn on DO droplet backups. Test a restore once using §4.

## 8. Retire the old droplet

Leave the old droplet stopped (not destroyed) for about a week as a fallback. If you need to roll back, point DNS back to `161.35.185.189` and start its container with `docker start`. When you're happy, take a final snapshot and destroy it.

---

## Notes from the pre-deploy review (Nov 2026)

- **Oak lessons load faster on first open.** `Oak::LessonHydrator` now fetches summary, assets, quiz and transcript concurrently: about 0.55 s instead of about 2 s against the live API.
- **Background refresh for stale lessons (not wired up yet).** `Oak::HydrateLessonJob` exists and is tested, but `DashboardController#hydrate_oak_lesson!` still refreshes stale lessons inline. See step 1 of [`deploy-plan.md`](../../deploy-plan.md).
- **Most lessons aren't hydrated yet.** About 2,060 of 2,170 lessons are unsynced in dev, and production may be similar. Optionally warm them after deploy, keeping Oak's rate limits in mind:
  ```bash
  bin/kamal app exec -i "OAK_POST_IMPORT_HYDRATE_MAX=300 bin/rails curriculum:oak_sync"
  ```
