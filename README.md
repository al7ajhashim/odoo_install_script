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
- **Two modes**: `dev` (everything in a folder you choose, started by hand) and `server`
  (dedicated system user, systemd service, nginx, log rotation, optional Let's Encrypt).
- **The right PostgreSQL for each version**: a running PostgreSQL is reused when it suits the
  Odoo version; otherwise the suitable one is installed next to it, on its own port.
- **Several instances on one machine**: each has its own database user, so each instance sees
  only its own databases.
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

Run as your normal user (it uses `sudo` only for system packages and PostgreSQL).
`--base-dir` is required: the folder of this instance. It must be new, empty, or made by this
script before.

```bash
./odoo-install.sh --version 17 --mode dev --base-dir ~/odoo/odoo17
~/odoo/odoo17/run.sh                       # start Odoo
~/odoo/odoo17/run.sh -d mydb -u my_module  # any odoo-bin option works
```

The virtualenv and the config file go inside that folder unless you choose other places:

```bash
./odoo-install.sh --version 17 --mode dev --base-dir ~/projects/odoo17 \
     --venv-dir ~/venvs/odoo-17 --conf-file ~/projects/odoo17/odoo.conf
```

The script never writes over what it did not make: it stops if `--venv-dir` holds something
other than a virtualenv, or if `--conf-file` is a config it did not write.

Odoo runs as you, but connects to PostgreSQL as its own user (`odoo17`), with a random password
over `127.0.0.1`. The password is in `<base-dir>/credentials.txt`, and the summary prints a
ready `~/.pgpass` line if you want `psql` without a prompt.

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

It creates the database user with a random password, stored with the database port in
`/root/odoo-odoo17-credentials.txt`. Copy the password to a file on the Odoo server
(`chmod 600`), then:

```bash
sudo ./odoo-install.sh --version 17 --mode server --role app \
     --db-host 10.0.0.20 --db-password-file /root/db.pass --domain erp.example.com
```

If the database server uses a port other than 5432, add `--db-port` (the summary of the `db`
role prints the full command).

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
| Odoo's PostgreSQL user | one per instance, not superuser, cannot create roles | `--db-user` |
| Local PostgreSQL connection (server) | Unix socket with peer authentication (no password) | — |
| Local PostgreSQL connection (dev) | password over 127.0.0.1, config file readable by you only | — |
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
--base-dir PATH          dev mode: folder of the instance              (required in dev)
--venv-dir PATH          dev mode: default <base-dir>/venv
--conf-file PATH         dev mode: default <base-dir>/odoo.conf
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
--pg-version N           default: see "Python and PostgreSQL per Odoo version"
--pg-existing            use a running PostgreSQL newer than the suitable range
--db-host HOST           role app
--db-port PORT           role app, default: 5432
--db-user USER           default: instance name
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

| Odoo | Python | PostgreSQL used | Installed when none fits | Live chat path |
|---|---|---|---|---|
| 11, 12 | 3.7 | 10 to 14 | 14 | `/longpolling` |
| 13, 14, 15 | 3.8 | 10 to 14 | 14 | `/longpolling` |
| 16 | 3.9 | 12 to 15 | 15 | `/websocket` |
| 17, 18 | 3.11, 3.12 | 12 to 16 | 16 | `/websocket` |
| 19 | 3.12 | 13 to 16 | 16 | `/websocket` |
| 20 and newer | read from `odoo/release.py` | 16 | 16 | `/websocket` |

How PostgreSQL is chosen (roles `all` and `db`):

1. A **running** PostgreSQL in the range above is reused (the newest one if there are several).
2. Otherwise a PostgreSQL of the "installed" version is used: started if it exists but is
   stopped, installed if it does not exist. A new one gets the first free port (5432, 5433, ...).
3. Other PostgreSQL versions on the machine are never stopped, started or changed.
4. `--pg-version N` forces a version (it warns if the version is outside the range).
5. `--pg-existing` uses a running PostgreSQL **newer** than the range, with a warning, instead of
   installing another one. Handy on a development machine: older Odoo usually works on a newer
   PostgreSQL. An **older** PostgreSQL is refused, because Odoo uses SQL it does not have and
   fails as soon as a database is created.
6. An installed instance always stays on the PostgreSQL in its config when you run the script
   again.

**Moving an instance to another PostgreSQL version.** Run the same command with
`--pg-version N`. The script installs that version, creates the database user on it, and if the
instance has databases on the old version, it stops and prints the commands to copy them
(`pg_dump` / `pg_restore`). Nothing else changes, and Odoo keeps working on the old version.
After copying, run the same command again: Odoo is switched to the new version. The old copies
are kept until you delete them.

The plan shows the version, the port, and whether it is reused or installed. Example: Odoo 17
first installs PostgreSQL 16 on 5432; Odoo 13 later on the same server installs PostgreSQL 14
on 5433, and each config file has its own `db_port`.

To open the PostgreSQL console of a given version, use its port:

```bash
pg_lsclusters                     # versions and ports
sudo -u postgres psql -p 5433     # the PostgreSQL on port 5433
```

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

In dev mode everything is under `--base-dir` (the virtualenv and config too, unless
`--venv-dir` / `--conf-file` say otherwise). The paths are remembered in `<base-dir>/.odoo-install`.

Several instances can live on one machine: each gets its own name, folder, port, database user
and (server) service.

## Uninstall

```bash
sudo ./odoo-install.sh --uninstall --mode server --name odoo17           # keeps data and databases
sudo ./odoo-install.sh --uninstall --mode server --name odoo17 --purge   # removes everything
./odoo-install.sh --uninstall --mode dev --name odoo17 --base-dir ~/odoo/odoo17
```

`--purge` asks you to type the instance name. In dev mode it never drops databases or the
database user. Uninstall never removes PostgreSQL itself. When databases are kept, the summary
prints the commands to delete them by hand, and to remove that PostgreSQL version if nothing
else uses it. Dev uninstall finds the virtualenv and config from the instance folder, and
deletes only a real virtualenv and a config written by the script.

## Troubleshooting

- The script prints the failing step and the install log path. Fix the cause and run the
  **same command** again.
- **Package installation problems** are explained with ready commands (real file names):
  a source that was removed or moved, a missing or expired signing key, packages that cannot
  be verified, no network, another install running (the script first waits up to 5 minutes),
  an interrupted install, a package not found (missing `universe`). Unknown errors show the
  last lines of the output.
- A broken apt source does not stop the install when the needed packages come from other
  sources; it is named, with the command to disable it. The only source the script changes
  itself is the official PostgreSQL one, when PostgreSQL has moved your Ubuntu version to
  `apt-archive.postgresql.org` (shown in the plan, backup kept). Unverified packages are never
  installed.
- Odoo does not start: `sudo tail -n 100 /var/log/odoo/<name>.log`
- nginx: `sudo nginx -t && sudo systemctl status nginx`
- Let's Encrypt fails: the domain must point to the server and port 80 must be reachable
  from the internet (including cloud network rules).

## Tested

Every push runs real installations on GitHub-hosted runners (see the badge above):
Ubuntu 22.04 with Odoo 13, 15, 16, 17 and Ubuntu 24.04 with Odoo 17, 18, 19, plus a split
`db` + `app` setup, dev mode with custom paths, and Odoo 17 and 13 on one server (each on a
suitable PostgreSQL). Ubuntu 20.04 is supported but no longer available on GitHub runners.
Let's Encrypt is tested by hand.

## Contributing

Issues and pull requests are welcome. Please run `shellcheck odoo-install.sh` before opening a
pull request. Security problems: see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
