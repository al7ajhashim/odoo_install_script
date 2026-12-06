# odoo_install_script

[![test](https://github.com/al7ajhashim/odoo_install_script/actions/workflows/test.yml/badge.svg)](https://github.com/al7ajhashim/odoo_install_script/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

One script to install **any Odoo version (11 and newer)** on Ubuntu — on your laptop for
development, or on a server for production — and finish with Odoo running in the browser.

🇸🇦 [الدليل بالعربي](docs/README.ar.md)

---

## Features

- **Any Odoo version** from the official repository, your own fork, or source you already have.
  The branch is checked before anything is installed.
- **The right Python for each version**, installed side by side with [uv](https://github.com/astral-sh/uv).
  The system Python is never touched, so Odoo 13 and Odoo 19 can live on the same machine.
- **Two modes**: `dev` (everything in `~/odoo/<name>`, started by hand) and `server`
  (dedicated system user, systemd service, nginx, log rotation, optional Let's Encrypt).
- **Three roles**: Odoo + PostgreSQL on one server, or Odoo and PostgreSQL on separate servers,
  including several Odoo servers sharing one database server (load balancing).
- **Secure defaults** you can relax when you need to (see [Security](#security-defaults)).
- **Everything Odoo needs**: PostgreSQL, wkhtmltopdf with patched Qt (PDF headers/footers),
  `rtlcss` (right-to-left languages), fonts, build libraries.
- **Safe to run again**: it stops at the first error, tells you the failing step and the log file,
  and a second run continues without breaking what is already done.
- **Dry run**: `--dry-run` prints the full plan and changes nothing.

## Requirements

| | |
|---|---|
| OS | Ubuntu 20.04, 22.04 or 24.04 (amd64 or arm64) |
| Disk | 5 GB free |
| RAM | 1 GB minimum, 2 GB or more recommended |
| Network | Internet access (GitHub, PyPI, Ubuntu mirrors) |

## Quick start

Download the script and **read it before running it as root**:

```bash
curl -fsSLO https://raw.githubusercontent.com/al7ajhashim/odoo_install_script/main/odoo-install.sh
chmod +x odoo-install.sh
less odoo-install.sh
```

See the plan without changing anything:

```bash
sudo ./odoo-install.sh --version 17 --mode server --dry-run
```

### Development machine

Run as your normal user (it uses `sudo` only for system packages):

```bash
./odoo-install.sh --version 17 --mode dev
~/odoo/odoo17/run.sh                       # start Odoo
~/odoo/odoo17/run.sh -d mydb -u my_module  # any odoo-bin option works
```

### Production server

```bash
sudo ./odoo-install.sh --version 17 --mode server --domain erp.example.com --ssl
```

No domain yet? Leave out `--domain`: Odoo answers on the server address over HTTP.
Add the domain later without reinstalling:

```bash
sudo ./odoo-install.sh --add-domain --name odoo17 --domain erp.example.com --ssl
```

## Roles: one server or several

| Role | Installs | Use it when |
|---|---|---|
| `all` (default) | Odoo + PostgreSQL | one server does everything |
| `app` | Odoo only | PostgreSQL runs on another server |
| `db` | PostgreSQL only | a database server serves one or more Odoo servers |

**Separate database server.** On the database server, list the Odoo servers allowed to connect:

```bash
sudo ./odoo-install.sh --version 17 --mode server --role db --db-allow 10.0.0.10
```

It creates the database user with a random password, stored in
`/root/odoo-odoo17-credentials.txt`. Copy the password to a file on the Odoo server
(`chmod 600`), then:

```bash
sudo ./odoo-install.sh --version 17 --mode server --role app \
     --db-host 10.0.0.20 --db-password-file /root/db.pass --domain erp.example.com
```

Use the same `--name` (or the default) on both servers.

**Load balancing.** Allow every Odoo server (`--db-allow 10.0.0.10,10.0.0.11`) and point all of
them to the same attachments folder with `--data-dir` (for example an NFS mount), so files uploaded
on one server are visible on the others.

## Source of the code

| You want | Option |
|---|---|
| Official Odoo | nothing to add |
| Your fork | `--odoo-repo <url> --odoo-branch <branch>` |
| Source already on disk | `--odoo-src /path/to/odoo` (nothing is downloaded) |
| Odoo Enterprise | `--enterprise /path/to/enterprise` |
| Your own modules | `--addons /path/one,/path/two` |

For private repositories the script never asks for a password: it uses the git credentials
already set up on the machine (for example a read-only deploy key).

## Security defaults

| Setting | Default | Change with |
|---|---|---|
| Odoo listens on 127.0.0.1 only, nginx in front | on | `--http-interface 0.0.0.0` (warns) |
| `/xmlrpc` (legacy external API) | **blocked** in nginx | `--allow-xmlrpc` |
| `/jsonrpc` (external API) | open | `--block-jsonrpc` |
| Database manager (`/web/database/manager`) | visible, to create the first database | hide it afterwards: `list_db = False` (the summary shows how) |
| Odoo master password | random, stored hashed (pbkdf2) | — |
| Odoo's PostgreSQL user | not superuser, cannot create roles | — |
| Local PostgreSQL connection | Unix socket with peer authentication (no password) | — |
| Remote PostgreSQL connection | always password (scram-sha-256), only from listed addresses | `--db-allow` |
| Code and virtualenv | owned by root, read-only for the service user | — |
| systemd hardening | `NoNewPrivileges`, `PrivateTmp`, `ProtectSystem=full`, `ProtectHome` | — |
| Logs | rotated daily, 14 days kept | `--log-days N` |

The script **refuses** to let the whole internet reach PostgreSQL (`0.0.0.0/0`) and to use the
`postgres` superuser for Odoo. It warns about wide address ranges.

> **Before blocking `/xmlrpc` on an existing production setup**, check that no integration
> (mobile app, e-commerce, reporting tool) uses it, or add `--allow-xmlrpc`.

**Firewall.** If `ufw` is active, or the server uses an iptables rules file with a final
`REJECT` (as Oracle Cloud images do), the script opens only the ports it needs. Cloud network
rules (security lists, security groups) are outside the server: the summary lists the ports to
open there.

## All options

```text
--version N              Odoo version (11+), e.g. 17 or 17.0          (required)
--mode dev|server                                                       (required)
--role all|app|db        default: all
--name NAME              default: odoo<N>
--http-port PORT         default: 8069 or the next free port
--data-dir PATH          attachments folder (can be a mounted share)
--addons P1,P2           extra addons folders
--enterprise PATH        Odoo Enterprise addons
--odoo-repo URL          default: https://github.com/odoo/odoo.git
--odoo-branch BRANCH     default: <N>.0
--odoo-src PATH          use existing source, no download
--python X.Y             force a Python version
--pg-version N           default: 14 (Odoo <=15), 15 (Odoo 16), 16 (Odoo 17+)
--db-host HOST           role app
--db-port PORT           default: 5432
--db-user USER           default: instance name (dev: your user)
--db-password-file FILE  role app
--db-allow IP1,IP2       role db
--domain NAME            nginx server_name
--ssl                    Let's Encrypt (needs --domain)
--email ADDR             Let's Encrypt notices
--allow-xmlrpc           keep /xmlrpc open
--block-jsonrpc          block /jsonrpc
--workers N              default: from CPU and RAM (server), 0 (dev)
--list-db                database manager visible (default)
--dbfilter REGEX
--http-interface ADDR    default: 127.0.0.1
--log-days N             default: 14
--add-domain             add a domain to an installed instance
--uninstall [--purge]    remove an instance
--dry-run                show the plan only
--yes                    no confirmation prompt
```

## Python and PostgreSQL per Odoo version

| Odoo | Python | PostgreSQL (default) | Live chat path |
|---|---|---|---|
| 11, 12 | 3.7 | 14 | `/longpolling` |
| 13, 14, 15 | 3.8 | 14 | `/longpolling` |
| 16 | 3.10 | 15 | `/websocket` |
| 17 | 3.11 | 16 | `/websocket` |
| 18, 19 | 3.12 | 16 | `/websocket` |
| newer | read from `odoo/release.py` | 16 | `/websocket` |

If PostgreSQL is already running on port 5432, it is reused whatever its version.

## Where things go (server mode)

| What | Where |
|---|---|
| Source | `/opt/odoo/<name>/src` |
| Virtualenv | `/opt/odoo/<name>/venv` |
| Attachments | `/opt/odoo/<name>/data` (or `--data-dir`) |
| Config | `/etc/odoo/<name>.conf` |
| Log | `/var/log/odoo/<name>.log` |
| Service | `systemctl status <name>` |
| nginx site | `/etc/nginx/sites-available/<name>.conf` |
| Secrets | `/root/odoo-<name>-credentials.txt` (mode 600) |
| Install log | `/var/log/odoo-install-<name>-<date>.log` |

In dev mode everything is under `~/odoo/<name>/`.

Several instances can live on one machine: each gets its own name, folder, port and service.

## Uninstall

```bash
sudo ./odoo-install.sh --uninstall --mode server --name odoo17           # keeps data and databases
sudo ./odoo-install.sh --uninstall --mode server --name odoo17 --purge   # removes everything
```

`--purge` asks you to type the instance name. In dev mode it never drops databases.

## Troubleshooting

- The script prints the failing step and the install log path. Fix the cause and run the
  **same command** again.
- Odoo does not start: `sudo tail -n 100 /var/log/odoo/<name>.log`
- nginx: `sudo nginx -t && sudo systemctl status nginx`
- Let's Encrypt fails: the domain must point to the server and port 80 must be reachable
  from the internet (including cloud network rules).

## Tested

Every push runs real installations on GitHub-hosted runners (see the badge above):
Ubuntu 22.04 with Odoo 13, 15, 16, 17 and Ubuntu 24.04 with Odoo 17, 18, 19, plus a split
`db` + `app` setup. Ubuntu 20.04 is supported but no longer available on GitHub runners.
Dev mode and Let's Encrypt are tested by hand.

## Contributing

Issues and pull requests are welcome. Please run `shellcheck odoo-install.sh` before opening a
pull request. Security problems: see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
