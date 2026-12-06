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
