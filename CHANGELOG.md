# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project
uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- First public version of `odoo-install.sh`.
- Any Odoo version from 11, from the official repository, a fork (`--odoo-repo`) or existing
  source (`--odoo-src`); branch checked before installing.
- Per-version Python installed with uv, in its own virtualenv.
- Modes `dev` and `server`; roles `all`, `app` and `db`.
- nginx always in front of Odoo in server mode; `--add-domain` to add a domain and
  Let's Encrypt later.
- Secure defaults: Odoo on 127.0.0.1, `/xmlrpc` blocked (`--allow-xmlrpc`), optional
  `--block-jsonrpc`, hashed master password, non-superuser database role, scram passwords for
  remote database access, hardened systemd unit, daily log rotation.
- Host firewall support (ufw, or iptables rules file with a final REJECT).
- `--dry-run`, `--uninstall`, `--purge`.
- Automatic tests on GitHub Actions.
- Dev mode paths: `--base-dir` (required), `--venv-dir` and `--conf-file`. The script stops
  instead of writing over a folder, virtualenv or config it did not make, and dev uninstall
  finds the paths from `<base-dir>/.odoo-install`.
- PostgreSQL chosen per Odoo version: a running server in the suitable range is reused,
  otherwise the suitable version is installed next to the others on a free port; other
  versions are never touched. The plan shows the version, port and action.
- One database user per instance in dev mode too (password login on 127.0.0.1), so each
  instance lists only its own databases; the summary prints a `~/.pgpass` line.
- Database port in the credentials file and in the `db` role summary.
- `--pg-existing`: use a running PostgreSQL newer than the suitable range, with a warning;
  an older one is refused (Odoo fails on it when creating a database).
- An installed instance stays on its PostgreSQL when the script runs again.
- Moving an instance to another PostgreSQL version with `--pg-version`: the new version is
  installed, the steps to copy the databases are printed, and Odoo is switched on the next run.
- Uninstall prints the commands to delete the kept databases, user and PostgreSQL by hand.
- Arabic guide rewritten in Modern Standard Arabic.

### Fixed
- Odoo 16 now uses Python 3.9: with 3.10 it pins gevent 21.8.0, which no longer builds.
- Build constraints for Odoo <= 14 also apply to build dependencies with recent pip.
- Odoo 15 and 16 get setuptools < 81, which still has pkg_resources.
- When Odoo does not answer, the service journal is shown as well as the Odoo log.
- A broken apt source no longer stops the install: it is named in a warning, with the command
  to disable it, and the other sources are used.
- Known apt errors are explained with ready commands; the install waits up to 5 minutes for
  another running install.
- The official PostgreSQL apt source is moved to apt-archive.postgresql.org when PostgreSQL has
  moved the Ubuntu version there (shown in the plan, backup kept).
- The PostgreSQL version warning is no longer shown twice.
