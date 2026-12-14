# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A Caddy reverse proxy for a single Oracle Cloud VM, run with Docker Compose. It gives each subdomain automatic HTTPS and routes it to app containers. **The apps themselves live in other repos/compose projects.** This repo holds only the proxy and is a **ready-to-use tool** (users download a release and run it; it is not a GitHub template). Site files (`caddy/sites/`) are gitignored, never packaged, and exist only on the server, managed with `add-site.sh`/`remove-site.sh`. Everything (README, code comments, script messages) is in English.

## Architecture

- **Shared external Docker network `proxy`.** Caddy (`docker-compose.yml`) and every app container join it. Caddy reaches an app by its `container_name:port`. Apps must not publish `ports`, because only Caddy exposes 80/443/443-udp. The network is created outside compose (`docker network create proxy`, also done by `scripts/start.sh`), so `docker compose up` fails if it doesn't exist.
- **Extra networks (optional).** `scripts/network.sh` (`csk network list|add|remove`, and `add-site --network <name>`) makes Caddy join more external networks, e.g. one per app for isolation. The list lives in a server-only, gitignored `docker-compose.override.yml` that compose merges automatically (so every script must call `docker compose` **without** `-f`). Only `_lib.sh:write_override` writes it (first line is a marker; it refuses a hand-written file). Joining/leaving uses `docker network connect/disconnect` (no restart); Docker's built-in `bridge`/`host`/`none` are refused (compose can't attach to them, so a later recreate would fail); `ensure_network` creates every listed network before `compose up`. `sync.sh` keeps the file (not in `.MANIFEST`) and backs it up.
- **Caddyfile composition.** `caddy/Caddyfile` holds the global options, then `import snippets/*.caddy`, then `import sites/*.caddy`. Snippets must be imported before sites. Each subdomain is one file in `caddy/sites/<name>.caddy` (gitignored and server-only; the `whoami` demo lives in `examples/whoami/`), in the form `<name>.{$DOMAIN} { import common; reverse_proxy <container>:<port> }`.
- **Env substitution.** `{$DOMAIN}` and `{$ACME_EMAIL}` come from `.env` (via `env_file`) and are substituted when the Caddyfile is parsed. Changing `.env` needs `docker compose up -d` (container recreate), not just a reload.
- **Snippets and local config.** `(common)` (compression, security headers, stdout logs) ships in `caddy/snippets/`. Server-only config such as basic-auth credentials goes in `caddy/local/*.caddy`, imported after snippets and before sites. Like `caddy/sites/`, it is gitignored, never packaged and kept by `sync.sh`, which carries every server-only file under `caddy/` into validation.
- **TLS.** By default each subdomain gets its own certificate via HTTP-01. Wildcard certs would need a custom `caddy/Dockerfile` built with `xcaddy` plus a DNS plugin (cloudflare/duckdns). That is not implemented yet. With `DOMAIN=localhost`, Caddy uses its internal self-signed CA (local testing).
- **Compose project name** is pinned (`name: caddy-sitekit`), so volume names (`caddy-sitekit_caddy_data`) don't depend on the install folder name. Don't change it on a live server, because that would orphan the cert volume.
- **State.** The `caddy_data` volume holds the issued certs and ACME keys. Losing it is recoverable: Caddy reissues on start, which is well under Let's Encrypt limits at this scale (50 new certs/week/domain), and it falls back to ZeroSSL. Only repeated wipes in a week risk the 5-duplicate-certs/week limit. Scheduled backups are deliberately not set up. `backup.sh`/`restore.sh` exist for VM migrations, and OCI boot-volume backups are the whole-VM safety net.
- `caddy/` is mounted read-only at `/etc/caddy`. Edits on the host take effect after a reload.
- **Packaging / CI.** `tools/package.sh [version]` builds `dist/caddy-sitekit-<version>.tar.gz` from compose, `.env.example`, README, `caddy/` and `scripts/*.sh` minus its `EXCLUDE` list (a safeguard: the server setup script is kept outside git in the gitignored `local/` and must never ship). It also writes `VERSION`, `REPO` (from `GITHUB_REPOSITORY`) and `.MANIFEST`. `.github/workflows/ci.yml` lints, validates and smoke-tests the package. `release.yml` (tag `v*`) reuses it and attaches the tarball to a GitHub Release. Deploys are manual: `scripts/sync.sh` on the server.
- **Hardened container.** `read_only` + tmpfs `/tmp`, `cap_drop: ALL` + `NET_BIND_SERVICE` + `DAC_READ_SEARCH` (root in the container has no `DAC_OVERRIDE`: without `DAC_READ_SEARCH` it couldn't read mode-600 files your user owns in `caddy/` — Colima maps owners to root, so only Linux/CI shows this), `no-new-privileges`, global `skip_install_trust`.
- **Provenance.** `release.yml` attests the tarball (`actions/attest-build-provenance`); `sync.sh` runs `_lib.sh:verify_provenance` (gh attestation verify, signer = `.github/workflows/release.yml`, source ref = the tag) on GitHub downloads and stops on failure unless `CSK_NO_PROVENANCE=1`; skipped when `gh` is missing or logged out; only reported for local files.
- **Pinned Caddy image.** `docker-compose.yml` is the single source of truth for the Caddy image tag and digest (Dependabot bumps it; `tools/check-pins.sh` in CI also requires actions pinned by commit SHA). `_lib.sh:caddy_image`, `sync.sh` validation, `backup.sh`/`restore.sh` and the CI validate step all parse it from there, so never hardcode `caddy:2` elsewhere.
- **Cert backups.** `backup.sh` streams `tar` of `/data` and `/config` out of the container (via `--volumes-from caddy`) to `cert-backups/` as user-owned 600 files. `restore.sh` runs `compose create`, stops Caddy, wipes the volumes and extracts. CI checks that a restore reproduces the same cert fingerprint.
- **`csk` CLI.** `scripts/csk.sh` dispatches `csk <cmd> [args]` to `scripts/<cmd>.sh` (names must match `^[a-z][a-z-]*$`, so no `_lib`/paths). `init.sh` runs `csk.sh install`: a symlink `${CSK_BIN_DIR:-~/.local/bin}/csk` → `scripts/csk.sh` plus a bash-completion stub in `~/.local/share/bash-completion/completions/` that evals `csk completion` (so completion follows package updates too; keep the completion script bash 3.2-compatible, no `mapfile`). It resolves its own symlink by hand to find `scripts/`, and must **not** source `_lib.sh` or `cd` before `exec`, because `sync.sh`/`restore.sh` resolve relative file arguments against the caller's folder. Because it is a symlink into the package, `sync.sh` updates it for free. csk exports `CSK_VIA=1`; `_lib.sh` then makes `$ME` (usage lines) and `cmd_name <cmd>` (hints) print `csk <cmd>` instead of `./scripts/<cmd>.sh`. New `scripts/*.sh` become `csk` commands automatically; line 2 of each script is its `csk help` description. Beware `cmd | grep -q` under `pipefail` (SIGPIPE → exit 141).
- **Menu.** Bare `csk` on a TTY (stdin and stdout) execs `scripts/menu.sh`; without a TTY it prints help. `menu.sh` only gathers arguments and confirms, then runs the other scripts (never duplicate their logic). Widgets live in `scripts/_ui.sh` (sourced; draw on stderr, results in `UI_CHOICE`/`UI_VALUE`, return 1 = back). Main-menu item order is relied on by CI key sequences. Like `sync.sh`, `menu.sh` ends with `main "$@"; exit` (sync overwrites it while it runs) and re-execs itself after a successful sync. Typeahead: `ui_pause` drains pending keys and one-key answers (digit pick, y/N) swallow a following Enter; don't drain at the start of `ui_pick` (it drops keys typed while a list loads). In pty tests, put `"@go back"` before the Enter that leaves a result screen. `tools/menu-test.py <keys> -- <cmd>` drives a command through a pty; `tools/ui-selftest.sh` tests the widgets (CI lint job).
- **Scripts.** Every operational script sources `scripts/_lib.sh`, which `cd`s to the package/repo root. `sync.sh` relies on `.MANIFEST` to tell upstream-deleted files apart from server-local files (every site is server-local, so sync always keeps them). It stages inside the root, not `/tmp`, so docker can bind-mount the staging dir (Colima only shares `$HOME`). Its body runs as `main "$@"; exit`, because it overwrites itself.

## Commands

```bash
./scripts/init.sh [domain] [email]              # first-time: create .env (prompts if no args), validate, start, install csk
csk <command> [args]                            # any script below from any folder (csk help; ./scripts/csk.sh install)
./scripts/add-site.sh <sub|domain> <port|container:port> [--network <name>]  # create + validate + reload + probe (rolls back on error)
./scripts/network.sh list | add <name> | remove <name> [--force]   # extra networks Caddy joins (docker-compose.override.yml)
./scripts/remove-site.sh <sub|domain>           # delete + reload (restores the file if reload fails)
./scripts/start.sh | stop.sh | restart.sh | reload.sh | status.sh | logs.sh   # logs.sh follows (-f): don't run it unattended
./scripts/update-domain.sh <domain> [email]     # validate, recreate, revert on failure
./scripts/sync.sh [tag|file.tar.gz]             # update an installed package from a release

# Local end-to-end test (Colima): sites are server-only and gitignored.
# init.sh repoints ~/.local/bin/csk at this checkout; set CSK_BIN_DIR (and BASH_COMPLETION_USER_DIR) to a temp folder to avoid that
./scripts/init.sh localhost you@example.com
docker compose -f examples/whoami/docker-compose.yml up -d
./scripts/add-site.sh whoami 80
curl -k https://whoami.localhost

# Validate the Caddyfile without a running stack (use the image pinned in docker-compose.yml)
img="$(sed -n 's/^[[:space:]]*image:[[:space:]]*\([^[:space:]#]*\).*/\1/p' docker-compose.yml | head -n1)"
docker run --rm -e DOMAIN=example.com -e ACME_EMAIL=a@b.com -v "$PWD/caddy:/etc/caddy:ro" "$img" \
  caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

bash -n scripts/*.sh                            # syntax-check scripts
docker run --rm -e LANG=C.UTF-8 -v "$PWD:/mnt" -w /mnt koalaman/shellcheck:stable -x scripts/*.sh tools/*.sh
tools/package.sh v0.0.0-test                    # build package into dist/ (gitignored)
```

Colima only shares `$HOME`, so run local Docker tests from a folder under the home directory (e.g. `dist/`), not `/tmp`.

There is no build step and no unit test suite; CI smoke-tests the built package. Locally, Docker runs via Colima (`colima start`).

## Deployment target notes (Oracle Cloud)

- The server runs **Rocky Linux** (not Ubuntu): `firewalld`, `dnf`, SELinux enforcing.
- Two firewall layers must allow 80/443: the OCI VCN Security List/NSG (console, manual) **and** the VM's `firewalld`. The user's own server setup script (`local/setup-oracle.sh`, untracked and deliberately removed from git history) handles firewalld only, plus installing Docker from the docker-ce CentOS repo.
- SELinux: bind mounts need the `z` option (`./caddy:/etc/caddy:ro,z`), or the container gets permission denied. Apply the same to app repos that bind-mount host dirs.
- Always Free Ampere A1 VMs are arm64, so images must have arm64 variants.
- Caddyfiles use tabs for indentation, and scripts and Caddyfiles must keep LF line endings (enforced by `.gitattributes`).

## Git conventions

- `main` is protected by a ruleset with **no bypass**: never push to it directly. Create a branch, push it, open a PR, wait for the required `lint` + `package` checks, then squash-merge.
- Releases are cut by pushing a semver tag on `main` (`git tag -a vX.Y.Z -m ... origin/main && git push origin vX.Y.Z`). The Release workflow verifies the tag, reruns CI and publishes the tarball. Only the repo admin can create `v*` tags.
- Never add a `Claude-Session:` trailer or any claude.ai session link to commit messages or PR descriptions. A `Co-Authored-By: Claude ...` line is fine.
