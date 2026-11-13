# Deploy plan: move HomeSchool Hub to the new droplet

Checklist for deploy day. The detailed commands for each step are in [`docs/plan/NEW_DROPLET.md`](docs/plan/NEW_DROPLET.md) (§ numbers below). Downtime runs from step 5 to step 8, roughly 15–30 minutes, and most of that is waiting for DNS.

Prepared work is on branch **`deploy-prep`**.

---

## Before you start (laptop, ~20 min)

- [ ] **1. Decide on the background Oak refresh.** `Oak::HydrateLessonJob` is committed but not called yet. To use it, change `hydrate_oak_lesson!` in `app/controllers/dashboard_controller.rb` so lessons that already have content render immediately and refresh in the background:

  ```ruby
  needs_fill = !(@lesson.summary_json.is_a?(Hash) && @lesson.summary_json["lessonTitle"].present?)

  # Cached content is good enough to show now; refresh it in the background.
  unless needs_fill
    Oak::HydrateLessonJob.perform_later(@lesson.id) if Oak::LessonHydrator.stale?(@lesson)
    return
  end

  result = Oak::LessonHydrator.call(@lesson)
  ```

  If you skip this, everything still works; stale lessons just refresh inline as they do today. You can also delete `app/jobs/oak/` and `test/jobs/oak/`.

- [ ] **2. Run the full checks.**

  ```bash
  cd ~/Documents/home-school-hub
  git switch deploy-prep
  bin/rails tailwindcss:build
  bin/ci                 # rubocop, bundler-audit, importmap audit, brakeman
  bin/rails test:all     # includes the headless-Chrome accessibility tests
  ```

- [ ] **3. Merge and push.**

  ```bash
  git switch main && git merge --ff-only deploy-prep && git push origin main
  ```

  Wait for GitHub Actions CI to go green.

- [ ] **4. Check the secrets are to hand.** You need `config/master.key` and `.env` with `OAK_API_TOKEN`, `BREVO_API_KEY` and `MAILER_FROM`. `.kamal/secrets` reads from both. You also need a GitHub PAT with `write:packages` in `KAMAL_REGISTRY_PASSWORD`, and Docker running locally for the image build.

## Server move (~45 min)

- [ ] **5. Create the droplet** (§1): Ubuntu 24.04 x86_64, London, 1–2 GB, your `id_ed25519` key, firewall 22/80/443. Confirm `ssh root@NEW_DROPLET_IP` works.
- [ ] **6. Put the new IP in the repo.** Replace `161.35.185.189` with the new IP in `config/deploy.yml` (`servers.web`, and the SSH comment), and replace `NEW_DROPLET_IP` in `docs/plan/NEW_DROPLET.md`. Commit.
- [ ] **7. Install Docker on the new host** (§2): `bin/kamal server bootstrap`.
- [ ] **8. Stop the old app and copy the data** (§3). Downtime starts here. Keep the laptop copy of `hsh-storage.tgz`.
- [ ] **9. Restore into the new volume** (§4). Check that all four `production*.sqlite3` files are listed and owned by 1000.
- [ ] **10. Switch DNS** (§5): Namecheap A record `homeschool` → new IP. Wait until `dig +short homeschool.peponi.to A` returns it.
- [ ] **11. Deploy** (§6): `bin/kamal setup`, then `curl -fsS https://homeschool.peponi.to/up`. Downtime ends here.

## After deploy (~20 min)

- [ ] **12. Smoke test** (§6 checklist): parent and learner logins, existing progress and plans present, a lesson opens with Oak content, an invite email arrives, and `bin/kamal logs` is clean.
- [ ] **13. Set up nightly backups** (§7). Run the script once by hand and check that `/root/backups` has a file.
- [ ] **14. Optional: warm Oak lessons** so first opens are fast:
  `bin/kamal app exec -i "OAK_POST_IMPORT_HYDRATE_MAX=300 bin/rails curriculum:oak_sync"`.
  Watch the logs for 429s; it backs off on its own.
- [ ] **15. Leave the old droplet stopped, not destroyed, for about a week** (§8). Snapshot it, then destroy it.

## If it goes wrong

- **Certificate errors on `kamal setup`:** DNS isn't pointing at the new IP yet, or port 80 is blocked. Fix it and re-run `bin/kamal setup`.
- **App boots with an empty database:** the volume restore didn't land. Run `bin/kamal app stop`, redo step 9, then `bin/kamal app boot`.
- **Anything else:** point the DNS A record back to `161.35.185.189` and start the old container (`ssh root@161.35.185.189 'docker ps -a'`, then `docker start <id>`). The old data hasn't changed since step 8.
