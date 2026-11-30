# HomeSchoolHub — moving from the droplet to the home mini PC

Run the app on the **Intel Bosgame mini PC** at home instead of the DigitalOcean droplet, keep deploying with Kamal from the laptop, and keep `homeschool.peponi.to` working.

Nothing in the app changes. The SQLite databases still live in the `home_school_hub_storage` Docker volume, and Kamal still builds, pushes to GHCR and deploys. Only **where** it deploys changes.

```mermaid
flowchart LR
  user[Browser] --> dns[Namecheap DNS<br/>homeschool.peponi.to]
  dns --> router[Home router<br/>ports 80 + 443]
  router --> pc[Mini PC]
  pc --> proxy[kamal-proxy<br/>Let's Encrypt]
  proxy --> app[Rails container]
  app --> vol[(home_school_hub_storage<br/>SQLite)]
```

Placeholders used below. Replace them with your real values:

| Placeholder | Meaning | Example |
|---|---|---|
| `MINI_PC_IP` | The mini PC's fixed address on the home network | `192.168.1.50` |
| `DROPLET_IP` | Current droplet | `134.209.26.194` |
| `deploy` | Linux user Kamal logs in as on the mini PC | `deploy` |

---

## Step 0 — Check that your connection can host (5 minutes, do this first)

Some internet providers share one public IP between many homes (**CGNAT**). If yours does, port forwarding (Path A) can't work and you go straight to **Path B (Cloudflare Tunnel)** in Step 6.

1. Log in to your router and find its **WAN / Internet IP address**.
2. On any computer at home, run: `curl -4 ifconfig.me`
3. Compare:
   - **Same address** → you have a real public IP. Use **Path A**.
   - **Different**, or the router's WAN IP starts with `100.64.`–`100.127.`, `10.`, `172.16.`–`172.31.` or `192.168.` → CGNAT. Use **Path B**, or ask your provider for a public IP (some give it free on request).

---

## Step 1 — Prepare the mini PC

1. **BIOS settings** (press `Del` or `F7` at boot on most Bosgame boxes):
   - **Restore on AC power loss → Power On**, so it comes back by itself after a power cut.
   - Disable any "ErP / deep sleep" option if it blocks the above.
2. **Install the latest Ubuntu Server LTS** from a USB stick (wipe the disk).
   - Set the hostname to something like `homeschool`.
   - Create your normal user and tick **Install OpenSSH server**.
   - No desktop needed.
3. **Give it a fixed address:** in the router, add a **DHCP reservation** that ties the mini PC's MAC address to `MINI_PC_IP`. Reboot it and confirm with `ip -4 addr`.
4. **Update and turn off sleep:**

   ```bash
   sudo apt update && sudo apt full-upgrade -y
   sudo apt install -y sqlite3 unattended-upgrades
   sudo dpkg-reconfigure -plow unattended-upgrades   # choose Yes
   sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
   ```

5. **Install Docker** and make sure it starts on boot:

   ```bash
   curl -fsSL https://get.docker.com | sudo sh
   sudo systemctl enable --now docker
   ```

6. **Create the deploy user** that Kamal will use:

   ```bash
   sudo adduser --disabled-password --gecos "" deploy
   sudo usermod -aG docker deploy
   sudo mkdir -p /home/deploy/.ssh
   sudo chmod 700 /home/deploy/.ssh
   ```

7. **From the laptop**, copy your SSH key across and test the login:

   ```bash
   cat ~/.ssh/id_ed25519.pub | ssh YOUR_USER@MINI_PC_IP "sudo tee -a /home/deploy/.ssh/authorized_keys && sudo chown -R deploy:deploy /home/deploy/.ssh && sudo chmod 600 /home/deploy/.ssh/authorized_keys"
   ssh deploy@MINI_PC_IP docker ps    # must work with no password and no sudo
   ```

8. **Lock down SSH** (key-only, no root). On the mini PC, edit `/etc/ssh/sshd_config` (or add a file in `/etc/ssh/sshd_config.d/`):

   ```
   PasswordAuthentication no
   PermitRootLogin no
   ```

   Then `sudo systemctl restart ssh`, and test `ssh deploy@MINI_PC_IP` again **from a new terminal** before closing the old one.

9. **Firewall:** SSH only from the home network; web open to everyone.

   ```bash
   sudo ufw allow from 192.168.0.0/16 to any port 22 proto tcp
   sudo ufw allow 80/tcp
   sudo ufw allow 443/tcp
   sudo ufw enable
   ```

   (Adjust `192.168.0.0/16` if your network uses another range. Never forward port 22 on the router.)

---

## Step 2 — Rehearse: deploy to the mini PC with no real data

This checks the whole setup while the droplet keeps serving users.

1. In `config/deploy.yml` on the laptop, point at the mini PC and the new user:

   ```yaml
   servers:
     web:
       - MINI_PC_IP

   ssh:
     user: deploy
     keys:
       - ~/.ssh/id_ed25519
   ```

   Keep `builder: arch: amd64`. The Bosgame is Intel, so no change there.

2. Run the first setup from the laptop (must be on the home network):

   ```bash
   mise exec -- bin/kamal setup
   ```

   Kamal builds the image, pushes it to GHCR, starts `kamal-proxy` and the app on the mini PC, and runs migrations into an **empty** database. It only finishes if the app passes its health check, so a successful run means the box is ready.

   The HTTPS certificate is **not** issued yet, because DNS still points at the droplet. That is expected.

3. Check it is running: `mise exec -- bin/kamal app details` and `mise exec -- bin/kamal logs`.

4. Point `config/deploy.yml` back at the droplet (`DROPLET_IP`, `user: root`) for Step 3.

---

## Step 3 — Move the data (short downtime, ~10 minutes)

Do this at a quiet time. From here until Step 5 the site is down.

1. **Stop the app on the droplet** so nobody writes to the database mid-copy (`deploy.yml` pointing at the droplet):

   ```bash
   mise exec -- bin/kamal app stop
   ```

2. **Pack the storage volume on the droplet:**

   ```bash
   ssh root@DROPLET_IP 'docker run --rm -v home_school_hub_storage:/data -v /root:/backup alpine tar czf /backup/storage.tgz -C /data .'
   ```

3. **Copy it via the laptop to the mini PC:**

   ```bash
   scp root@DROPLET_IP:/root/storage.tgz .
   scp storage.tgz deploy@MINI_PC_IP:~/
   ```

4. **Replace the rehearsal data on the mini PC with the real data** (`deploy.yml` pointing at the mini PC again):

   ```bash
   mise exec -- bin/kamal app stop
   ssh deploy@MINI_PC_IP 'docker run --rm -v home_school_hub_storage:/data -v $HOME:/backup alpine sh -c "rm -rf /data/* /data/.[!.]* 2>/dev/null; tar xzf /backup/storage.tgz -C /data && chown -R 1000:1000 /data"'
   mise exec -- bin/kamal app boot
   ```

   (`1000:1000` is the `rails` user inside the container. See the `Dockerfile`.)

5. **Check that the data is there:**

   ```bash
   mise exec -- bin/kamal console
   # then: User.count
   ```

   It should match the droplet. Keep `storage.tgz` on the laptop as a safety copy until everything has run fine for a week.

---

## Step 4 — Router: forward ports (Path A)

In the router's **Port forwarding / Virtual server / NAT** page, add:

| External port | Internal IP | Internal port | Protocol |
|---|---|---|---|
| 80 | `MINI_PC_IP` | 80 | TCP |
| 443 | `MINI_PC_IP` | 443 | TCP |

Nothing else. In particular, **not** 22.

Port 80 must stay open: Let's Encrypt uses it to issue and renew the certificate.

---

## Step 5 — Point the domain at home (Path A)

Home IPs can change, so use **Namecheap's built-in Dynamic DNS**. It updates the record by itself and needs no extra service.

1. Namecheap → **Domain List** → `peponi.to` → **Advanced DNS**.
2. Scroll to **Dynamic DNS** → turn it **on** → copy the **Dynamic DNS Password**.
3. In **Host Records**, delete the existing `A` record for `homeschool` (the droplet) and add an **A + Dynamic DNS Record**: host `homeschool`, value = your current public IP (`curl -4 ifconfig.me`).
4. **Keep it updated from the mini PC.** Create `/etc/namecheap-ddns.env` (readable only by root):

   ```bash
   sudo install -m 600 /dev/null /etc/namecheap-ddns.env
   echo 'DDNS_PASSWORD=paste-the-dynamic-dns-password-here' | sudo tee /etc/namecheap-ddns.env
   ```

   Then create `/etc/systemd/system/namecheap-ddns.service`:

   ```ini
   [Unit]
   Description=Update homeschool.peponi.to with the current home IP
   Wants=network-online.target
   After=network-online.target

   [Service]
   Type=oneshot
   EnvironmentFile=/etc/namecheap-ddns.env
   ExecStart=/bin/sh -c 'curl -fsS "https://dynamicdns.park-your-domain.com/update?host=homeschool&domain=peponi.to&password=$DDNS_PASSWORD" | grep -q "<ErrCount>0</ErrCount>"'
   ```

   And `/etc/systemd/system/namecheap-ddns.timer`:

   ```ini
   [Unit]
   Description=Run the Namecheap DNS update every 10 minutes

   [Timer]
   OnBootSec=1min
   OnUnitActiveSec=10min

   [Install]
   WantedBy=timers.target
   ```

   Enable and test:

   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now namecheap-ddns.timer
   sudo systemctl start namecheap-ddns.service && echo OK
   ```

5. **Wait for DNS** (usually a few minutes), then from the laptop:

   ```bash
   dig +short homeschool.peponi.to A     # must show your home IP
   ```

6. **Get the certificate:** open `https://homeschool.peponi.to` **from your phone on mobile data** (Wi-Fi off). The first request makes `kamal-proxy` fetch the Let's Encrypt certificate, so it may take a few seconds. Log in and check your data.

   > If the site works on mobile data but **not from home Wi-Fi**, your router doesn't support "NAT loopback". Look for **NAT loopback / hairpin NAT** in its settings, or add `MINI_PC_IP homeschool.peponi.to` to `/etc/hosts` on home computers.

7. **Test email:** trigger something that sends a mail (e.g. a password reset) to make sure Brevo still works from home.

From now on `config/deploy.yml` stays pointed at the mini PC, and `bin/kamal deploy` works as before **while you're on the home network**.

---

## Step 6 — Path B: Cloudflare Tunnel (only if Step 0 found CGNAT, or ports can't be opened)

Skip Steps 4 and 5. The mini PC opens an outgoing connection to Cloudflare, so no router ports are opened and a changing IP doesn't matter.

**Heads-up:** this moves DNS for the **whole** `peponi.to` domain from Namecheap to Cloudflare. Before switching, write down every existing record (especially any email `MX`/`TXT` records) so they're all copied over.

1. Create a free Cloudflare account → **Add a domain** → `peponi.to`. Check that all imported records match Namecheap, then remove the old `homeschool` record.
2. In Namecheap → **Nameservers → Custom DNS**, enter the two nameservers Cloudflare gives you. Wait until Cloudflare says the domain is **Active**.
3. Cloudflare → **Zero Trust → Networks → Tunnels → Create tunnel** (type *Cloudflared*), name it `homeschool`. Copy the install command it shows for Debian/Ubuntu and run it on the mini PC. It installs `cloudflared` as a service that starts on boot.
4. In the tunnel, add a **Public hostname**: `homeschool.peponi.to` → service `HTTP` → `localhost:80`.
5. Cloudflare now handles HTTPS, so in `config/deploy.yml` change:

   ```yaml
   proxy:
     ssl: false
     host: homeschool.peponi.to
   ```

   and run `mise exec -- bin/kamal deploy`. The Rails settings `assume_ssl` / `force_ssl` stay as they are.

6. On the mini PC, ports 80/443 no longer need to be reachable from outside: `sudo ufw delete allow 80/tcp && sudo ufw delete allow 443/tcp`.
7. Test as in Step 5.6–5.7.

---

## Step 7 — Nightly backups

There's no hosting company keeping copies anymore. This takes a safe copy of every database each night while the app keeps running (SQLite's `.backup` is safe on a live database), and keeps 14 days.

1. On the mini PC, create `/usr/local/bin/homeschool-backup`:

   ```bash
   #!/bin/sh
   set -eu
   SRC=/var/lib/docker/volumes/home_school_hub_storage/_data
   DEST=/var/backups/homeschool/$(date +%F)
   mkdir -p "$DEST"
   for db in "$SRC"/*.sqlite3; do
     sqlite3 "$db" ".backup '$DEST/$(basename "$db")'"
   done
   # Uploaded files (Active Storage), if any
   [ -d "$SRC/storage" ] && cp -a "$SRC/storage" "$DEST/" || true
   find /var/backups/homeschool -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -rf {} +
   ```

   ```bash
   sudo chmod +x /usr/local/bin/homeschool-backup
   sudo /usr/local/bin/homeschool-backup && ls /var/backups/homeschool/*
   ```

2. Run it every night at 02:30 with `sudo crontab -e`:

   ```
   30 2 * * * /usr/local/bin/homeschool-backup
   ```

3. **Get copies off the box.** A backup on the same disk doesn't survive a dead disk. Pick at least one:
   - A USB drive left plugged into the mini PC: add `rsync -a --delete /var/backups/homeschool/ /mnt/usb/homeschool/` at the end of the script.
   - Pull to the laptop when it's on: `rsync -a deploy@MINI_PC_IP:/var/backups/homeschool/ ~/Backups/homeschool/` (give `deploy` read access with `sudo chown -R deploy /var/backups/homeschool` in the script).

4. **Try a restore once** so you know it works: copy one day's files into the volume the same way as Step 3.4, with the app stopped.

---

## Step 8 — Retire the droplet

After a week of the mini PC running without problems:

1. Make one last copy of the droplet volume (Step 3.2) and keep it.
2. Destroy the droplet in DigitalOcean (and its firewall, if it had its own).
3. Update `docs/plan/DEPLOYMENT_KAMAL.md` or point it to this file.

---

## Day-to-day

| Task | Command (from the laptop, on home Wi-Fi) |
|---|---|
| Deploy a change | `mise exec -- bin/kamal deploy` |
| Logs | `mise exec -- bin/kamal logs` |
| Rails console | `mise exec -- bin/kamal console` |
| Restart the app | `mise exec -- bin/kamal app boot` |
| Is the box up? | `ssh deploy@MINI_PC_IP uptime` |
| Did DNS update? | `ssh deploy@MINI_PC_IP systemctl status namecheap-ddns` |

**After a power cut** the mini PC powers on by itself (BIOS step), Docker starts, and Kamal's containers restart on their own. Nothing to do. For short cuts, a small UPS keeps it from going down at all.

**Deploying from outside the house** won't work, because SSH is only open on the home network. If you need that later, the easy add-on is Tailscale on the laptop and the mini PC, then use the mini PC's Tailscale IP in `deploy.yml`.

---

## Checklist

- [ ] Step 0 — public IP or CGNAT checked
- [ ] Step 1 — Ubuntu, fixed IP, Docker, `deploy` user, SSH keys, firewall
- [ ] Step 2 — `kamal setup` succeeded on the mini PC
- [ ] Step 3 — data moved, `User.count` matches
- [ ] Step 4/5 (Path A) or Step 6 (Path B) — site loads on mobile data with HTTPS
- [ ] Email tested
- [ ] Step 7 — nightly backup running, copied off the box, restore tested
- [ ] Step 8 — droplet retired
