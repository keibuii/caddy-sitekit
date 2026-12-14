# caddy-sitekit

[![CI](https://github.com/KeiBuii/caddy-sitekit/actions/workflows/ci.yml/badge.svg)](https://github.com/KeiBuii/caddy-sitekit/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A ready-to-use **Caddy + Docker** reverse proxy for a single VM. Every subdomain gets automatic HTTPS and is routed to the right app container over a shared `proxy` network. Adding or removing a site takes **one command**.

```
Internet ──80/443──> caddy ──(network "proxy")──> blog:2368, api:8080, ...
```

## Features

- **Automatic HTTPS** per subdomain (Let's Encrypt, falls back to ZeroSSL when needed), HTTP/3.
- **Interactive menu**: just type `csk` and pick with the arrow keys; apps, ports, sites and networks are picked from lists, not typed.
- **`csk` command, from any folder, with tab-completion**: `csk add-site blog ghost:2368` creates the site, validates, reloads with zero downtime and probes it; rolls back on error.
- **Isolate apps on their own networks** (optional): `csk add-site api api:8080 --network app-a` joins Caddy to `app-a` without a restart, so apps can't reach each other.
- **Sites live only on the server**: they are created with `add-site.sh` and never committed or packaged.
- **Versioned releases**: a `v*` tag produces a GitHub Release with a tarball + `.sha256`.
- **Safe updates** with `sync.sh`: checksum verification, validation before applying, backups, rollback by tag, zero-downtime reload.
- **One-command domain switch** (`update-domain.sh`): validates first, restores automatically on failure.
- **No Docker socket**: the internet-facing container cannot control Docker.
- **Hardened container**: read-only root filesystem, only the capabilities it needs, `no-new-privileges`.
- **Verified updates**: each release carries GitHub's build attestation; `sync` refuses a tarball that wasn't built by this repo's release workflow (when `gh` is available, see [Security](#security)).
- Official Caddy image **pinned**, with Dependabot PRs for upgrades; container logs are size-capped.
- Notes for **Rocky Linux / SELinux / Oracle Cloud arm64** included.

## Quick start

**1. Network and DNS**
- Open TCP 80, 443 (and UDP 443 for HTTP/3) in your cloud provider's firewall (e.g. Oracle: VCN → Security List) **and** on the VM (e.g. `firewalld`).
- DNS: `A @` and `A *` records pointing to the server's public IP. No domain? A free [DuckDNS](https://www.duckdns.org) name works too: point `name.duckdns.org` at the server and every `*.name.duckdns.org` follows (use `name.duckdns.org` as the domain in `init.sh`).

**2. Server requirements**
- Docker CE + `docker-compose-plugin`, user in the `docker` group
- `curl`, `python3` (preinstalled on Rocky/RHEL since `dnf` depends on it)
- Optional: `bash-completion` (`sudo dnf -y install bash-completion`) for Tab completion of `csk`

**3. Download a release and start**
```bash
V=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/KeiBuii/caddy-sitekit/releases/latest | sed 's#.*/##')   # latest tag
curl -fsSL --remote-name-all \
  https://github.com/KeiBuii/caddy-sitekit/releases/download/$V/caddy-sitekit-$V.tar.gz{,.sha256}
sha256sum -c caddy-sitekit-$V.tar.gz.sha256
tar -xzf caddy-sitekit-$V.tar.gz && cd caddy-sitekit
./scripts/init.sh example.com you@example.com   # creates .env, starts Caddy, installs `csk`
```
Run `./scripts/init.sh` without arguments to be prompted for the domain and email instead.

`init.sh` also installs the **`csk`** command (a symlink in `~/.local/bin`) with tab-completion. Open a new shell, and from then on `csk <command>` works from any folder.

**4. Put your app on the `proxy` network** (in the app's `docker-compose.yml`, **without** `ports`):
```yaml
services:
  ghost:
    image: ghost:5
    container_name: ghost
    restart: unless-stopped
    networks: [proxy]
    logging:
      driver: json-file
      options: { max-size: "10m", max-file: "3" }

networks:
  proxy:
    external: true
```

**5. Add a site**
```bash
csk add-site blog ghost:2368     # → https://blog.example.com
```

## Commands

`csk <command> [args]` runs `scripts/<command>.sh` from any folder; `csk help` lists the commands and Tab completes them (and site names for `remove-site`). Calling the scripts directly still works: `csk add-site ...` is the same as `./scripts/add-site.sh ...` inside the package folder. From your machine: `ssh <server> '~/.local/bin/csk add-site blog ghost:2368'` (the full path works even where non-interactive ssh shells don't put `~/.local/bin` on PATH, e.g. Ubuntu).

**Don't want to remember commands?** Type `csk` alone in a terminal: an arrow-key menu covers everything below. "Add site" lists the running containers, takes the port from the image, offers to join Caddy to the app's network when needed, and suggests the container name as the subdomain, so often you only press Enter. Keys: ↑/↓ (or j/k) and Enter, a digit picks an item, Esc/q goes back; in a text prompt, an empty line goes back. Without a terminal (scripts, `ssh host csk`), bare `csk` prints the help as before.

| Command | What it does |
|---|---|
| `./scripts/init.sh [domain] [email]` | First-time setup: create `.env` (prompts if no arguments), validate, start, install `csk`. Refuses to overwrite an existing `.env` |
| `csk add-site <sub\|domain> <port\|container:port> [--network <name>]` | Add a site: create, validate, reload, probe (removes the file on error). `--network`: Caddy also joins that network |
| `csk remove-site <sub\|domain>` | Remove a site and reload (restores the file on error) |
| `csk network list` / `add <name>` / `remove <name>` | Extra networks Caddy joins (see [Separate networks per app](#separate-networks-per-app)) |
| `csk status` | Version, container status, networks, list of sites |
| `csk logs [n]` | Follow Caddy logs, starting from the last `n` lines (default 100); Ctrl+C to quit |
| `csk start` / `csk stop` | Start (creates the `proxy` network if missing) / stop (keeps certificates) |
| `csk restart` | Recreate the container, re-read `.env` (a few seconds of downtime) |
| `csk reload` | Validate + reload `caddy/`, zero downtime |
| `csk update-domain <domain> [email]` | Change the base domain / ACME email: validates first, restores on failure |
| `csk sync [tag\|file.tar.gz]` | Update to the latest release / a specific tag / a local file |
| `csk backup` / `csk restore <file>` | Back up / restore certificates (for VM migrations) |
| `csk` / `csk menu` | Interactive menu (needs a terminal) |
| `csk help` / `csk install` | List commands / (re)install `csk` and its tab-completion |

`add-site`:
```bash
csk add-site blog ghost:2368         # blog.<DOMAIN> → container ghost, port 2368
csk add-site blog 2368               # port only → container named like the subdomain (blog:2368)
csk add-site api.other.com api:8080  # contains a dot → full domain, DOMAIN is not appended
csk add-site example.com web:80      # the bare (apex) domain itself
```
It warns when the container doesn't exist or shares no network with Caddy (the most common cause of 502s).

### Separate networks per app

By default every app joins `proxy`, so apps can also reach each other. To isolate them, give each app its own external network; Caddy joins all of them, the apps see only themselves:

```yaml
# the app's docker-compose.yml (no ports)
services:
  web:
    container_name: app-a-web
    networks: [app-a, internal]
  db:
    networks: [internal]   # Caddy can't reach the database
networks:
  app-a: { external: true }
  internal: {}
```
```bash
csk add-site api app-a-web:3000 --network app-a   # creates app-a if missing, Caddy joins it (no restart)
csk network list                                  # networks, whether Caddy joined them, containers on them
csk network remove app-a                          # Caddy leaves app-a (refused while a site still uses it)
```
The list is stored in `docker-compose.override.yml`, which docker compose merges in by itself, so Caddy rejoins the networks whenever it is recreated. The file is server-only, written only by `csk network` (it refuses to change a hand-written one) and kept by `sync`. Use a dedicated network created with `docker network create` (or by `csk network add`), not an app's `<project>_default` network: that one is deleted with `docker compose down`, and Caddy would recreate it without compose's labels. Container names must be unique across all apps.

## Updating

```bash
csk sync            # latest release
csk sync v1.2.0     # a specific tag — also how you roll back
```
`sync.sh` verifies the `.sha256` checksum, validates the new config **together with your server files** (if validation fails, nothing changes), backs up the current version to `.backup/` (keeps 5), preserves `.env`, `.sync.env`, `docker-compose.override.yml` and **everything you created under `caddy/`** (sites, `caddy/local/`, your own snippets), and removes files the new version dropped. If a step fails after the new files are in place (e.g. `docker compose up`), roll back with `csk sync <previous tag>`.

Installed before `csk` existed (v0.1.x)? Update once with `./scripts/sync.sh`, then run `./scripts/csk.sh install`.

For a **private** repo you need a token: create a fine-grained PAT (this repo only, `Contents: Read-only`), then
`printf 'GH_TOKEN=github_pat_xxx\n' > .sync.env && chmod 600 .sync.env`.
Or download on your machine with `gh release download <tag> -p 'caddy-sitekit-*'`, `scp` it over and run `csk sync <file.tar.gz>`.

## Security

What the kit does for you:
- **The Caddy container** has no Docker socket, a read-only root filesystem, `no-new-privileges`, and only two capabilities: `NET_BIND_SERVICE` (ports 80/443) and `DAC_READ_SEARCH` (read, not write, the files you put in `caddy/`). The image is pinned by digest, the GitHub Actions by commit SHA (`tools/check-pins.sh` enforces both in CI).
- **Updates are checked twice.** The `.sha256` catches a corrupt download. The **build attestation** proves the tarball was built by this repo's release workflow from that tag, so someone who can only replace release files (e.g. with a leaked token) can't get code onto your server. Checking it needs the GitHub CLI on the server, logged in or with `GH_TOKEN` in `.sync.env`:
  ```bash
  sudo dnf -y install 'dnf-command(config-manager)'
  sudo dnf config-manager --add-repo https://cli.github.com/packages/rpm/gh-cli.repo
  sudo dnf -y install gh && gh auth login
  ```
  Without `gh`, `sync` says the check was skipped. Releases made before attestations: `CSK_NO_PROVENANCE=1 csk sync <tag>`. Check a file by hand: `gh attestation verify caddy-sitekit-<tag>.tar.gz --repo <owner>/caddy-sitekit`.
- **`add-site` warns when an app publishes ports.** Docker opens published ports past `firewalld`, so only the cloud firewall would protect them. Apps shouldn't publish ports at all: Caddy reaches them over the network.
- **`sync` refuses a `.sync.env` others can read** (it may hold a token), and keeps `.backup/` private.

What you should do:
- On GitHub (for the repo you release from): turn on **two-factor authentication**, and **Settings → General → Releases → Immutable releases**, so a published release's files and tag can't be changed.
- **Isolate apps that hold data**: by default every app on `proxy` can reach the others. Give such apps their own network (`csk add-site ... --network <app>`, see [Separate networks per app](#separate-networks-per-app)) and keep their database on an internal network.
- **Keep secrets out of URLs**: Caddy's access log (`csk logs`) records each request's path and query string. It already hides `Authorization` and `Cookie` headers.
- `caddy/local/` (e.g. basic-auth hashes) can be `chmod 700`: Caddy still reads it.

## Your own build

Want to customize the shared config (`caddy/Caddyfile`, `caddy/snippets/`, the image)? Fork the repo and tag your own releases (`git tag v1.0.0 && git push origin v1.0.0`). The package records the repo it was built from (the `REPO` file), so `sync.sh` on your server follows your fork.

## CI/CD

- Push/PR to `main` → **CI**: `bash -n`, ShellCheck, Caddyfile + compose validation, packaging, then a smoke test of the real package: `init` → `csk` from another folder + tab-completion → HTTPS → menu (driven through a pseudo-terminal: status, add and remove a site) → `add-site` → `remove-site` → `add-site --network` → `sync` → restart → backup → wipe volumes → restore → same certificate check → stop.
- Push a `v*` tag (semver, commit must be on `main`) → **Release**: runs CI, attests the tarball's build provenance, then creates a GitHub Release with `caddy-sitekit-<tag>.tar.gz` + `.sha256`.
- **Dependabot** opens weekly PRs for new Caddy and GitHub Action versions.
- Deploying to the server is manual (`csk sync`).

The package contains `docker-compose.yml`, `.env.example`, `caddy/` (no sites or local config), `scripts/`, `README.md`, `LICENSE`, `VERSION`, `.MANIFEST`, and `REPO` (written by CI builds; for a local build set `GH_REPO` in `.sync.env`). Build one locally with `tools/package.sh`.

Recommended GitHub settings (one-time, manual):
1. **Branch ruleset** for `main`: require a pull request, require status checks (`lint`, `package`), block force pushes.
2. **Tag ruleset** for `v*`: restrict creations / updates / deletions.
3. **Dependabot version updates** (Settings → Code security).

## Compared with alternatives

| | caddy-sitekit | [caddy-docker-proxy](https://github.com/lucaslorentz/caddy-docker-proxy) | Traefik / nginx-proxy |
|---|---|---|---|
| Site config | Caddyfile per site, one `csk add-site` command | Labels in each app's compose | Labels / environment variables |
| Docker socket in the public container | **No** | Required | Required when using labels |
| Validation + rollback on config changes | Yes | Skips invalid sites | Varies |
| Versioned releases | Tarball + checksum | — | — |
| Add apps without touching the proxy | No (one command on the server) | **Yes** | **Yes** |

Pick caddy-sitekit if you want an explicit, safer proxy (no exposed Docker socket) and add apps occasionally. Pick a label-based tool if you want each app to declare its own routes.

## Long-term operation

**Certificate backups (optional).** If the `caddy_data` volume is lost, Caddy simply re-issues certificates (well below Let's Encrypt's 50 certificates/week/domain limit), so scheduled backups aren't needed. When **moving to a new VM**: run `csk backup` on the old VM → copy the file → run `csk restore <file>` on the new VM **before** switching DNS. Backups contain private keys: keep them at mode 600 and never commit them.

**Sites and `.env` exist only on the server**, so enable backups for the whole VM (e.g. Oracle: Boot Volume → Backup Policy; Always Free includes 5 backups). Each `csk sync` run also saves `caddy/` (including sites) to `.backup/`.

**Upgrading Caddy.** The image is pinned in `docker-compose.yml` (e.g. `caddy:2.11.9`). Flow: Dependabot PR → CI → merge → tag a release → `csk sync`. A new image means the container is recreated, with a few seconds of downtime.

**Monitoring.** Use a service outside the VM (UptimeRobot, Uptime Kuma on another machine): an HTTP(S) monitor per site and an **SSL certificate expiry** alert (e.g. 14 days before; Caddy renews ~30 days ahead, so the alert firing means renewal is failing).

## Rocky Linux / Oracle Cloud notes

- Both firewall layers must allow 80/443: the VCN Security List/NSG **and** `firewalld` on the VM.
- SELinux enforcing: bind mounts need the `z` option (`./caddy:/etc/caddy:ro,z`, already set). Your apps need it too if they bind-mount host folders.
- Ampere A1 (Always Free) is **arm64**: app images must have arm64 variants.

## Local development and testing

```bash
./scripts/init.sh localhost you@example.com
docker compose -f examples/whoami/docker-compose.yml up -d
./scripts/add-site.sh whoami 80
curl -k https://whoami.localhost
```
`init.sh` also points `~/.local/bin/csk` at this checkout. To keep an existing `csk` untouched, run it with `CSK_BIN_DIR` set to another folder.

## Layout

- `caddy/Caddyfile`: global config, imports `snippets/` then `sites/`
- `caddy/snippets/`: reusable config shipped with the package (`common`: compression, security headers, logs)
- `caddy/local/`: your server-only config, e.g. basic-auth credentials (gitignored, never packaged, kept by `sync.sh`)
- `caddy/sites/`: one `*.caddy` file per site, **server only** (gitignored, never packaged)
- `scripts/`: operational scripts (shipped in the package); `scripts/csk.sh` is the `csk` command
- `examples/whoami/`: demo app + sample site file for testing
- `tools/package.sh`: packaging; `.github/`: CI, Release, Dependabot

## Notes

- `docker compose down -v` deletes the certificate volume. Wiping it repeatedly within a week can hit the 5 duplicate certificates/week limit.
- Container logs are capped at 5 × 10 MB.
- Password-protect a site: create a hash with `docker exec -it caddy caddy hash-password`, then put it in a server-only snippet (kept across `sync.sh`):
  ```bash
  mkdir -p caddy/local && cat > caddy/local/auth.caddy <<'EOF'
  (admin_auth) {
  	basic_auth {
  		admin <paste-the-hash-here>
  	}
  }
  EOF
  ```
  Add `import admin_auth` to the site file in `caddy/sites/`, then `csk reload`.

## License

[MIT](LICENSE) © 2026 Kei Bui
