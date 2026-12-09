#!/usr/bin/env bash
# shellcheck disable=SC1091  # /etc/os-release is read at run time
# =============================================================================
# odoo-install.sh — install any Odoo version (11+) on Ubuntu 20.04 / 22.04 / 24.04
#
#   Modes : dev    (your own machine: everything under the folder you choose, run by hand)
#           server (system user, systemd service, log rotation, optional nginx/SSL)
#   Roles : all    (Odoo + PostgreSQL on this machine)            [default]
#           app    (Odoo only, PostgreSQL on another server)
#           db     (PostgreSQL only, serving Odoo servers you list)
#
# Run with --help for all options. Run with --dry-run to see the plan only.
#
# Project : https://github.com/al7ajhashim/odoo_install_script
# License : MIT
# =============================================================================
set -Eeuo pipefail

SCRIPT_VERSION="1.0.0"
OFFICIAL_REPO="https://github.com/odoo/odoo.git"
export GIT_TERMINAL_PROMPT=0   # never hang waiting for a git password

# ----------------------------------------------------------------------------
# Defaults
# ----------------------------------------------------------------------------
ODOO_VERSION=""; MODE=""; ROLE="all"; NAME=""
HTTP_PORT=""; GEVENT_PORT=""
DOMAIN=""; SSL=0; EMAIL=""
DB_HOST=""; DB_PORT="5432"; DB_USER=""; DB_ALLOW=""; DB_PASSWORD_FILE=""
PG_VERSION=""; PY_VERSION=""; PG_PORT=""; PG_EXISTING=0; PG_RANGE_WARNED=0
MOVE_FROM_VERSION=""; MOVE_FROM_PORT=""
BASE_DIR=""; VENV_DIR=""; CONF_FILE=""; MARKER=""
DATA_DIR=""; ADDONS=""; ENTERPRISE=""
ODOO_REPO="$OFFICIAL_REPO"; ODOO_BRANCH=""; ODOO_SRC=""
WORKERS=""; LIST_DB=""; DBFILTER=""; HTTP_INTERFACE="127.0.0.1"
ALLOW_XMLRPC=0; BLOCK_JSONRPC=0; LOG_DAYS=14
DRY_RUN=0; ASSUME_YES=0; UNINSTALL=0; PURGE=0; ADD_DOMAIN=0

WARNINGS=()
CURRENT_STEP="startup"
INSTALL_LOG=""

# ----------------------------------------------------------------------------
# Output helpers
# ----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_BLD=""; C_RST=""
fi

info()  { printf '%s[INFO]%s  %s\n' "$C_BLU" "$C_RST" "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$C_GRN" "$C_RST" "$*"; }
warn()  { printf '%s[WARN]%s  %s\n' "$C_YEL" "$C_RST" "$*"; WARNINGS+=("$*"); }
die()   { printf '%s[FAIL]%s  %s\n' "$C_RED" "$C_RST" "$*" >&2; exit 1; }
step()  { CURRENT_STEP="$*"; printf '\n%s==> %s%s\n' "$C_BLD" "$*" "$C_RST"; }

on_error() {
  local code=$1 line=$2
  printf '\n%s[FAIL]%s  Step "%s" failed (line %s, exit code %s).\n' "$C_RED" "$C_RST" "$CURRENT_STEP" "$line" "$code" >&2
  [[ -n "$INSTALL_LOG" ]] && printf '        Full log: %s\n' "$INSTALL_LOG" >&2
  printf '        It is safe to fix the problem and run the same command again.\n' >&2
}
trap 'on_error $? $LINENO' ERR

usage() {
  cat <<'EOF'
Usage:
  odoo-install.sh --version <N> --mode server [options]
  odoo-install.sh --version <N> --mode dev --base-dir <folder> [options]
  odoo-install.sh --add-domain --name <name> --domain <domain> [--ssl] [--email <addr>]
  odoo-install.sh --uninstall --mode server --name <name> [--purge]
  odoo-install.sh --uninstall --mode dev --name <name> --base-dir <folder> [--purge]

Required:
  --version N              Odoo version (11 and newer), e.g. 17 or 17.0
  --mode dev|server        dev = your machine, server = production-style service

Dev mode paths:
  --base-dir PATH          required in dev mode: folder of this instance (code, attachments,
                           config, run script); must be new, empty, or made by this script
  --venv-dir PATH          Python virtualenv folder (default: <base-dir>/venv)
  --conf-file PATH         Odoo config file (default: <base-dir>/odoo.conf)

Layout:
  --role all|app|db        all = Odoo + PostgreSQL here (default)
                           app = Odoo only (needs --db-host and --db-password-file)
                           db  = PostgreSQL only (needs --db-allow)
  --name NAME              instance name (default: odoo<N>); lowercase, digits, _
  --http-port PORT         Odoo HTTP port (default: 8069, or next free)
  --data-dir PATH          attachments/filestore folder (can be a mounted share)
  --addons P1,P2           extra addons folders (each must contain modules)
  --enterprise PATH        Odoo Enterprise addons folder

Source:
  --odoo-repo URL          git repository instead of the official one
  --odoo-branch BRANCH     branch to use (default: <N>.0)
  --odoo-src PATH          use existing Odoo source folder (no download)
  --python X.Y             force a Python version

Database:
  --pg-version N           PostgreSQL major version (default: a running server that suits this
                           Odoo version, otherwise the suitable version is installed next to it).
                           For an installed instance, another version prepares a move: the new
                           version is installed and the steps to copy the databases are printed.
  --pg-existing            use a running PostgreSQL newer than the suitable range (with a
                           warning) instead of installing another one; an older one is refused
  --db-host HOST           PostgreSQL server address (role app)
  --db-port PORT           PostgreSQL port on the remote server (role app, default 5432)
  --db-user USER           PostgreSQL user (default: instance name)
  --db-password-file FILE  file holding the PostgreSQL password (role app)
  --db-allow IP1,IP2       Odoo servers allowed to connect (role db), IP or IP/mask

Web (server mode always puts nginx in front of Odoo):
  --domain NAME            serve this domain (without it, Odoo answers on the server address)
  --ssl                    get a free Let's Encrypt certificate (needs --domain)
  --email ADDR             email for Let's Encrypt notices (optional)
  --allow-xmlrpc           keep /xmlrpc open in nginx (blocked by default)
  --block-jsonrpc          block /jsonrpc in nginx (open by default)

Tuning / security:
  --workers N              Odoo workers (default: computed in server, 0 in dev)
  --list-db                show the database manager (default; the summary explains how to hide it)
  --dbfilter REGEX         Odoo dbfilter
  --http-interface ADDR    address Odoo listens on (default 127.0.0.1)
  --log-days N             days of logs to keep (default 14)

Other:
  --add-domain             add a domain (nginx, optional SSL) to an installed server instance;
                           does not touch the code or the databases
  --dry-run                print the plan and exit, change nothing
  --yes                    do not ask for confirmation
  --uninstall              remove an instance (keeps data and databases)
  --purge                  with --uninstall: also delete data, databases and user
  -h, --help               this help
EOF
}

# ----------------------------------------------------------------------------
# Argument parsing
# ----------------------------------------------------------------------------
need_arg() { [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "Option $1 needs a value."; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)          need_arg "$@"; ODOO_VERSION="$2"; shift 2 ;;
    --mode)             need_arg "$@"; MODE="$2"; shift 2 ;;
    --role)             need_arg "$@"; ROLE="$2"; shift 2 ;;
    --name)             need_arg "$@"; NAME="$2"; shift 2 ;;
    --http-port)        need_arg "$@"; HTTP_PORT="$2"; shift 2 ;;
    --data-dir)         need_arg "$@"; DATA_DIR="$2"; shift 2 ;;
    --base-dir)         need_arg "$@"; BASE_DIR="$2"; shift 2 ;;
    --venv-dir)         need_arg "$@"; VENV_DIR="$2"; shift 2 ;;
    --conf-file)        need_arg "$@"; CONF_FILE="$2"; shift 2 ;;
    --addons)           need_arg "$@"; ADDONS="$2"; shift 2 ;;
    --enterprise)       need_arg "$@"; ENTERPRISE="$2"; shift 2 ;;
    --odoo-repo)        need_arg "$@"; ODOO_REPO="$2"; shift 2 ;;
    --odoo-branch)      need_arg "$@"; ODOO_BRANCH="$2"; shift 2 ;;
    --odoo-src)         need_arg "$@"; ODOO_SRC="$2"; shift 2 ;;
    --python)           need_arg "$@"; PY_VERSION="$2"; shift 2 ;;
    --pg-version)       need_arg "$@"; PG_VERSION="$2"; shift 2 ;;
    --pg-existing)      PG_EXISTING=1; shift ;;
    --db-host)          need_arg "$@"; DB_HOST="$2"; shift 2 ;;
    --db-port)          need_arg "$@"; DB_PORT="$2"; shift 2 ;;
    --db-user)          need_arg "$@"; DB_USER="$2"; shift 2 ;;
    --db-password-file) need_arg "$@"; DB_PASSWORD_FILE="$2"; shift 2 ;;
    --db-allow)         need_arg "$@"; DB_ALLOW="$2"; shift 2 ;;
    --domain)           need_arg "$@"; DOMAIN="$2"; shift 2 ;;
    --ssl)              SSL=1; shift ;;
    --email)            need_arg "$@"; EMAIL="$2"; shift 2 ;;
    --allow-xmlrpc)     ALLOW_XMLRPC=1; shift ;;
    --block-jsonrpc)    BLOCK_JSONRPC=1; shift ;;
    --workers)          need_arg "$@"; WORKERS="$2"; shift 2 ;;
    --list-db)          LIST_DB="True"; shift ;;
    --dbfilter)         need_arg "$@"; DBFILTER="$2"; shift 2 ;;
    --http-interface)   need_arg "$@"; HTTP_INTERFACE="$2"; shift 2 ;;
    --log-days)         need_arg "$@"; LOG_DAYS="$2"; shift 2 ;;
    --dry-run)          DRY_RUN=1; shift ;;
    --yes|-y)           ASSUME_YES=1; shift ;;
    --uninstall)        UNINSTALL=1; shift ;;
    --add-domain)       ADD_DOMAIN=1; shift ;;
    --purge)            PURGE=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    *)                  die "Unknown option: $1 (see --help)" ;;
  esac
done

# ----------------------------------------------------------------------------
# Generic helpers
# ----------------------------------------------------------------------------
as_root() { if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi; }

as_postgres() {  # run a command as the postgres OS user
  if [[ $EUID -eq 0 ]]; then runuser -u postgres -- "$@"; else sudo -u postgres "$@"; fi
}

pg_sql() {  # pg_sql "SQL" [db]  -> unaligned, tuples only, on the cluster at $PG_PORT
  local args=(-X -v ON_ERROR_STOP=1 -qAt -d "${2:-postgres}" -c "$1")
  [[ -n "$PG_PORT" ]] && args=(-p "$PG_PORT" "${args[@]}")
  as_postgres psql "${args[@]}"
}

# Local PostgreSQL clusters, one per line: "version name port status"
pg_clusters() {
  command -v pg_lsclusters >/dev/null || return 0
  pg_lsclusters -h 2>/dev/null | awk '{print $1, $2, $3, $4}'
}

APT_UPDATED=0
APT_OPTS=(-q -o DPkg::Lock::Timeout=300)   # wait up to 5 min if another install is running
BROKEN_SOURCES=()                          # "url" of sources that failed in apt-get update

# apt source files (not .save backups) that mention a repository URL
apt_source_files() {  # $1 = URL
  local f
  for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [[ -f "$f" ]] && grep -qF -- "${1%/}" "$f" && echo "$f"
  done
  return 0
}

# Print how to disable a broken source, with the real file names.
explain_disable_source() {  # $1 = URL
  local f files
  files="$(apt_source_files "$1")"
  if [[ -z "$files" ]]; then
    echo "        (no file in /etc/apt found for $1)"
    return 0
  fi
  echo "        If you no longer need it, disable it with:"
  for f in $files; do echo "          sudo mv $f $f.disabled"; done
}

# Sources that are gone or moved, from an apt-get update output file: no Release file, or
# (for [trusted=yes] sources) a 404 on the package index. Prints each URL once.
apt_broken_urls() {  # $1 = apt output file
  {
    grep -E "^E: The repository '.*(does not have|no longer has) a Release file" "$1" \
      | grep -oE "^E: The repository '[^ ']+" | sed -E "s/^E: The repository '//"
    grep -oE '^E: Failed to fetch https?://[^ ]+/dists/' "$1" \
      | sed -E 's#^E: Failed to fetch ##; s#/dists/$##'
  } | sort -u || true
}

# Explain known apt errors found in an apt output file; return 1 if none was recognised.
apt_explain() {  # $1 = apt output file
  local out=$1 found=0 url key pkgs
  echo
  printf '%s[HELP]%s  What went wrong and how to fix it:\n' "$C_YEL" "$C_RST"

  while read -r url; do
    [[ -n "$url" ]] || continue
    found=1
    echo "  - The source $url is gone or has moved (no Release file)."
    explain_disable_source "$url"
  done < <(apt_broken_urls "$out")

  local line
  while read -r line; do
    url="$(grep -oE 'https?://[^ ]+' <<<"$line" | head -n1 || true)"
    key="$(grep -oE '(NO_PUBKEY|EXPKEYSIG|KEYEXPIRED) [0-9A-F]+' <<<"$line" | head -n1 || true)"
    [[ -n "$url" ]] || continue
    found=1
    echo "  - The signing key of $url is missing or expired${key:+ ($key)}."
    echo "        Get the new key from the provider of this source, or:"
    explain_disable_source "$url"
  done < <(grep -E '^(W|E): (GPG error|An error occurred during the signature verification)' "$out" | sort -u || true)

  if grep -q 'cannot be authenticated' "$out"; then
    found=1
    pkgs="$(sed -n '/cannot be authenticated/,/^E:/p' "$out" | grep -E '^  ' | tr -s ' \n' ' ')"
    echo "  - These packages could not be verified:${pkgs:- (see above)}"
    echo "        They come from an old copy of a source that is now broken. Nothing unverified is"
    echo "        ever installed. Fix or disable the broken source, then run: sudo apt-get update"
    for url in "${BROKEN_SOURCES[@]}"; do echo "        Broken source: $url"; explain_disable_source "$url"; done
  fi

  if grep -qE 'Temporary failure resolving|Could not resolve|Could not connect|Network is unreachable' "$out"; then
    found=1
    echo "  - Some servers could not be reached: check the internet connection and DNS, then run again."
  fi

  if grep -qE 'Could not get lock|Unable to acquire the dpkg frontend lock|Unable to lock' "$out"; then
    found=1
    echo "  - Another program is installing packages (often automatic updates). Wait until it"
    echo "    finishes (check with: ps aux | grep -E 'apt|dpkg'), then run the same command again."
  fi

  if grep -q 'dpkg was interrupted' "$out"; then
    found=1
    echo "  - An earlier install was interrupted. Finish it with:"
    echo "        sudo dpkg --configure -a"
  fi

  pkgs="$(grep -oE 'Unable to locate package [^ ]+|Package [^ ]+ has no installation candidate' "$out" \
          | grep -oE '(package|Package) [^ ]+' | awk '{print $2}' | sort -u | tr '\n' ' ' || true)"
  if [[ -n "$pkgs" ]]; then
    found=1
    echo "  - Not found in your sources: $pkgs"
    echo "        Ubuntu's 'universe' section is often missing. Add it, then run again:"
    echo "          sudo add-apt-repository -y universe && sudo apt-get update"
  fi

  if [[ $found -eq 0 ]]; then
    echo "  - Not a known problem. The last lines of the output:"
    tail -n 15 "$out" | sed 's/^/        /'
  fi
  [[ -n "$INSTALL_LOG" ]] && echo "  Full log: $INSTALL_LOG"
  echo "  When it is fixed, run the same command again."
  [[ $found -eq 1 ]]
}

# The official PostgreSQL source for an old Ubuntu moves to the archive: detected before the
# plan (shown there) and fixed before the first apt-get update. Other sources are never changed.
PGDG_FIX_FILES=()
detect_pgdg_moved() {
  local main="https://apt.postgresql.org/pub/repos/apt" archive="https://apt-archive.postgresql.org/pub/repos/apt"
  local f
  for f in $(apt_source_files "apt.postgresql.org/pub/repos/apt"); do
    grep -qE "${OS_CODENAME}-pgdg" "$f" && PGDG_FIX_FILES+=("$f")
  done
  [[ ${#PGDG_FIX_FILES[@]} -gt 0 ]] || return 0
  if curl -fsI --max-time 15 "$main/dists/${OS_CODENAME}-pgdg/Release" >/dev/null 2>&1 \
     || ! curl -fsI --max-time 15 "$archive/dists/${OS_CODENAME}-pgdg/Release" >/dev/null 2>&1; then
    PGDG_FIX_FILES=()   # still on the main server, or not in the archive either: leave it
  fi
}

fix_pgdg_source() {
  [[ ${#PGDG_FIX_FILES[@]} -gt 0 ]] || return 0
  local f
  for f in "${PGDG_FIX_FILES[@]}"; do
    as_root cp -p "$f" "$f.bak-$(date +%Y%m%d-%H%M%S)"
    as_root sed -i -E 's#https?://apt\.postgresql\.org/pub/repos/apt#https://apt-archive.postgresql.org/pub/repos/apt#g' "$f"
    ok "apt source $f now uses the PostgreSQL archive (Ubuntu $OS_CODENAME moved there; backup kept)"
  done
  APT_UPDATED=0
  PGDG_FIX_FILES=()
}

apt_update() {
  [[ $APT_UPDATED -eq 0 ]] || return 0
  fix_pgdg_source
  # One broken source (e.g. an old repository that was moved) must not stop the install:
  # the other sources are still updated, and a missing package fails later with a clear error.
  local out rc=0 url
  out="$(mktemp)"
  { as_root env DEBIAN_FRONTEND=noninteractive apt-get update "${APT_OPTS[@]}" 2>&1 | tee "$out"; } || rc=$?
  if [[ $rc -ne 0 ]]; then
    while read -r url; do
      [[ -n "$url" && " ${BROKEN_SOURCES[*]} " != *" $url "* ]] && BROKEN_SOURCES+=("$url")
    done < <(apt_broken_urls "$out")
    if [[ ${#BROKEN_SOURCES[@]} -gt 0 ]]; then
      warn "Broken apt sources skipped: ${BROKEN_SOURCES[*]}. The other sources are used."
      for url in "${BROKEN_SOURCES[@]}"; do echo "  $url"; explain_disable_source "$url"; done
    else
      apt_explain "$out" || true
      rm -f "$out"
      die "apt-get update failed."
    fi
  fi
  rm -f "$out"
  APT_UPDATED=1
}

apt_install() {
  apt_update
  local out rc=0
  out="$(mktemp)"
  { as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_OPTS[@]}" --no-install-recommends "$@" 2>&1 \
      | tee "$out"; } || rc=$?
  if [[ $rc -ne 0 ]]; then
    apt_explain "$out" || true
    rm -f "$out"
    die "Installing packages failed: $*"
  fi
  rm -f "$out"
}

apt_install_optional() {
  apt_update
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_OPTS[@]}" --no-install-recommends "$@" \
    || warn "Optional packages could not be installed: $*"
}

port_in_use() { ss -ltnH "( sport = :$1 )" 2>/dev/null | grep -q .; }

random_secret() { openssl rand -hex "${1:-24}"; }

json_version_info() {  # json_version_info URL [Host header]
  local url=$1 host=${2:-}
  local args=(-s --max-time 5 -X POST -H 'Content-Type: application/json'
              -d '{"jsonrpc":"2.0","method":"call","params":{}}')
  [[ -n "$host" ]] && args+=(-H "Host: $host")
  curl "${args[@]}" "$url/web/webclient/version_info" 2>/dev/null || true
}

confirm() {
  [[ $ASSUME_YES -eq 1 ]] && return 0
  [[ -t 0 ]] || die "No terminal to ask for confirmation. Use --yes to proceed."
  local answer
  read -r -p "$1 [y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]]
}

# ----------------------------------------------------------------------------
# Version knowledge
# ----------------------------------------------------------------------------
# Tested Python per Odoo major version. Unknown versions are read from the code.
python_for_major() {
  case "$1" in
    11|12) echo "3.7" ;;
    13|14|15) echo "3.8" ;;
    16) echo "3.9" ;;  # with 3.10 Odoo pins gevent 21.8.0, which no longer builds
    17) echo "3.11" ;;
    18|19) echo "3.12" ;;
    *) echo "" ;;
  esac
}

# Recommended PostgreSQL per Odoo version; also the newest one used for it.
pg_for_major() {
  if   (( $1 <= 15 )); then echo "14"
  elif (( $1 == 16 )); then echo "15"
  else echo "16"; fi
}

# Oldest PostgreSQL per Odoo version (MIN_PG_VERSION in odoo/release.py from Odoo 19,
# Odoo's documentation before that). Unknown newer versions assume 16.
pg_min_for_major() {
  if   (( $1 <= 15 )); then echo "10"
  elif (( $1 <= 18 )); then echo "12"
  elif (( $1 == 19 )); then echo "13"
  else echo "16"; fi
}

# Port of the cluster an installed instance already uses (from its config or credentials).
installed_pg_port() {
  local p=""
  if [[ "$ROLE" != "db" && -f "$CONF" ]]; then
    p="$(read_conf_value db_port)"
    [[ "$p" == "False" ]] && p="5432"   # configs written before db_port was set
  elif [[ -r "$CRED_FILE" ]]; then
    p="$(awk -F': ' '/^Database port:/ {print $2; exit}' "$CRED_FILE")"
  fi
  [[ "$p" =~ ^[0-9]+$ ]] && echo "$p"
  return 0
}

# Pick the PostgreSQL cluster for roles all and db (read only: also used by --dry-run).
# Sets PG_VERSION, PG_CLUSTER, PG_PORT, PG_ACTION (use | start | install), PG_NOTE, and
# MOVE_FROM_VERSION/MOVE_FROM_PORT when an installed instance asks for another version.
choose_pg_cluster() {
  PG_MIN="$(pg_min_for_major "$MAJOR")"
  PG_REC="$(pg_for_major "$MAJOR")"
  (( PG_REC >= PG_MIN )) || PG_REC="$PG_MIN"
  local ver name port status target="" others="" cur_port cur_line=""
  PG_CLUSTER="main"; PG_PORT=""; PG_ACTION=""; MOVE_FROM_VERSION=""; MOVE_FROM_PORT=""

  # An installed instance stays on its cluster, unless --pg-version asks for another version.
  cur_port="$(installed_pg_port)"
  [[ -n "$cur_port" ]] && cur_line="$(pg_clusters | awk -v p="$cur_port" '$3==p {print; exit}')"
  if [[ -n "$cur_line" ]]; then
    read -r ver name port status <<<"$cur_line"
    if [[ -z "$PG_VERSION" || "$PG_VERSION" == "$ver" ]]; then
      PG_VERSION="$ver"; PG_CLUSTER="$name"; PG_PORT="$port"
      if [[ "$status" == online* ]]; then PG_ACTION="use"; PG_NOTE="already used by this instance"
      else PG_ACTION="start"; PG_NOTE="already used by this instance; stopped, it will be started"; fi
      return 0
    fi
    MOVE_FROM_VERSION="$ver"; MOVE_FROM_PORT="$port"
  fi

  if [[ -n "$PG_VERSION" ]]; then
    target="$PG_VERSION"
    if (( PG_VERSION < PG_MIN || PG_VERSION > PG_REC )); then
      warn "PostgreSQL $PG_VERSION is outside the range used for Odoo $MAJOR ($PG_MIN-$PG_REC)."
      PG_RANGE_WARNED=1
    fi
  else
    # The newest running cluster that suits this Odoo version
    local best=""
    while read -r ver name port status; do
      [[ -n "$ver" && "$status" == online* ]] || continue
      (( ver >= PG_MIN && ver <= PG_REC )) || continue
      if [[ -z "$best" ]] || (( ver > best )); then best="$ver"; PG_CLUSTER="$name"; PG_PORT="$port"; fi
    done < <(pg_clusters)
    if [[ -n "$best" ]]; then
      PG_VERSION="$best"; PG_ACTION="use"
      PG_NOTE="existing, suits Odoo $MAJOR ($PG_MIN-$PG_REC)"
      return 0
    fi
    # --pg-existing: a running cluster NEWER than the range (old Odoo usually works on it),
    # the closest one, rather than installing another. An older one is refused: Odoo uses SQL
    # that older PostgreSQL does not have, and fails as soon as a database is created.
    if [[ $PG_EXISTING -eq 1 ]]; then
      local older=""
      while read -r ver name port status; do
        [[ -n "$ver" && "$status" == online* ]] || continue
        if (( ver < PG_MIN )); then older="$older $ver"; continue; fi
        if [[ -z "$best" ]] || (( ver < best )); then best="$ver"; PG_CLUSTER="$name"; PG_PORT="$port"; fi
      done < <(pg_clusters)
      if [[ -n "$best" ]]; then
        PG_VERSION="$best"; PG_ACTION="use"
        PG_NOTE="existing, used because of --pg-existing"
        warn "PostgreSQL $best is newer than the range tested for Odoo $MAJOR ($PG_MIN-$PG_REC); it is used because of --pg-existing. It usually works, but some operations may fail."
        PG_RANGE_WARNED=1
        return 0
      fi
      if [[ -n "$older" ]]; then
        die "--pg-existing: the running PostgreSQL (${older# }) is older than Odoo $MAJOR needs ($PG_MIN or newer); Odoo would fail when creating a database. Leave out --pg-existing to install PostgreSQL $PG_REC next to it."
      fi
      info "--pg-existing: no PostgreSQL is running, so the suitable version is installed."
    fi
    target="$PG_REC"
  fi

  # A cluster of the target version, running or stopped
  while read -r ver name port status; do
    [[ "$ver" == "$target" ]] || continue
    PG_VERSION="$ver"; PG_CLUSTER="$name"; PG_PORT="$port"
    if [[ "$status" == online* ]]; then PG_ACTION="use"; PG_NOTE="existing"
    else PG_ACTION="start"; PG_NOTE="existing but stopped; it will be started"; fi
    return 0
  done < <(pg_clusters)

  # Install it next to any other cluster, on the first free port
  PG_VERSION="$target"; PG_ACTION="install"
  local used; used=" $(pg_clusters | awk '{print $3}' | tr '\n' ' ') "
  port=5432
  while [[ "$used" == *" $port "* ]] || port_in_use "$port"; do port=$((port + 1)); done
  PG_PORT="$port"
  others="$(pg_clusters | awk '{printf "%s%s on %s", (NR>1?", ":""), $1, $3}')"
  if [[ -n "$others" ]]; then
    PG_NOTE="will be installed next to the existing PostgreSQL ($others), which is left untouched"
  else
    PG_NOTE="will be installed"
  fi
}

# After a change of PostgreSQL version: continue only when every database of the instance
# is already on the new cluster; otherwise print the steps to copy them, and stop.
check_pg_move() {
  [[ -n "$MOVE_FROM_PORT" ]] || return 0
  step "Checking the databases to move from PostgreSQL $MOVE_FROM_VERSION"
  local q="SELECT datname FROM pg_database d JOIN pg_roles r ON r.oid = d.datdba WHERE r.rolname = '$DB_USER' ORDER BY 1"
  local old_dbs new_dbs missing=() db new_port="$PG_PORT"
  old_dbs="$(PG_PORT="$MOVE_FROM_PORT" pg_sql "$q" 2>/dev/null || true)"
  new_dbs=" $(pg_sql "$q" | tr '\n' ' ') "
  for db in $old_dbs; do [[ "$new_dbs" == *" $db "* ]] || missing+=("$db"); done
  if [[ ${#missing[@]} -eq 0 ]]; then
    ok "All databases of $NAME are on PostgreSQL $PG_VERSION (port $new_port)"
    [[ -n "$old_dbs" ]] && warn "The old copies stay on PostgreSQL $MOVE_FROM_VERSION (port $MOVE_FROM_PORT); delete them when you are sure: sudo -u postgres dropdb -p $MOVE_FROM_PORT <database>"
    MOVE_FROM_PORT=""
    # Record the new port in the credentials file (role db and dev mode keep it there)
    [[ "$ROLE" == "db" || "$MODE" == "dev" ]] && load_or_create_credentials
    return 0
  fi

  local stop_cmd="stop Odoo ($BASE/run.sh)"
  [[ "$MODE" == "server" ]] && stop_cmd="sudo systemctl stop $SERVICE"
  printf '\n%sPostgreSQL %s is ready on port %s. Odoo still uses PostgreSQL %s (port %s).%s\n' \
    "$C_BLD" "$PG_VERSION" "$new_port" "$MOVE_FROM_VERSION" "$MOVE_FROM_PORT" "$C_RST"
  echo "Nothing else was changed. To move the databases, do these steps yourself:"
  echo
  echo " 1) Stop Odoo:"
  echo "      $stop_cmd"
  echo " 2) Copy each database (the old one is kept):"
  for db in "${missing[@]}"; do
    echo "      sudo -u postgres pg_dump -p $MOVE_FROM_PORT -Fc -f /var/lib/postgresql/$db.dump $db"
    echo "      sudo -u postgres createdb -p $new_port -O $DB_USER $db"
    echo "      sudo -u postgres pg_restore -p $new_port -d $db --no-owner --role=$DB_USER /var/lib/postgresql/$db.dump"
  done
  echo " 3) Run the same command again: Odoo is switched to PostgreSQL $PG_VERSION and started."
  echo " 4) When everything works, delete the dump files and, if you wish, the old databases:"
  echo "      sudo rm /var/lib/postgresql/<database>.dump"
  echo "      sudo -u postgres dropdb -p $MOVE_FROM_PORT <database>"
  echo
  exit 0
}

# Read MIN/MAX_PY_VERSION from odoo/release.py, echo "MIN MAX" (e.g. "3.10 3.12") or nothing.
python_range_from_source() {
  local rel="$1/odoo/release.py" min max
  [[ -f "$rel" ]] || return 0
  min=$(grep -oE 'MIN_PY_VERSION *= *\( *[0-9]+ *, *[0-9]+' "$rel" | grep -oE '[0-9]+ *, *[0-9]+' | tr -d ' ' | tr ',' '.' || true)
  max=$(grep -oE 'MAX_PY_VERSION *= *\( *[0-9]+ *, *[0-9]+' "$rel" | grep -oE '[0-9]+ *, *[0-9]+' | tr -d ' ' | tr ',' '.' || true)
  [[ -n "$min" && -n "$max" ]] && echo "$min $max"
  return 0
}

ver_le() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" == "$1" ]]; }

# ----------------------------------------------------------------------------
# Validation and derived values
# ----------------------------------------------------------------------------
validate_and_derive() {
  if [[ $ADD_DOMAIN -eq 1 ]]; then
    [[ -z "$MODE" || "$MODE" == "server" ]] || die "--add-domain works only in server mode."
    MODE="server"
    [[ $UNINSTALL -eq 0 ]] || die "--add-domain and --uninstall cannot be used together."
    [[ -n "$NAME" ]] || die "--add-domain needs --name of the installed instance."
    [[ -n "$DOMAIN" ]] || die "--add-domain needs --domain."
  fi
  [[ "$MODE" == "dev" || "$MODE" == "server" ]] || die "--mode must be dev or server."
  [[ "$ROLE" =~ ^(all|app|db)$ ]] || die "--role must be all, app or db."

  # OS
  [[ -f /etc/os-release ]] || die "Cannot detect the operating system."
  # Read only what we need: os-release also defines NAME, which must not clash with ours.
  local os_id
  os_id="$(. /etc/os-release && echo "${ID:-}")"
  VERSION_ID="$(. /etc/os-release && echo "${VERSION_ID:-}")"
  OS_CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
  [[ "$os_id" == "ubuntu" ]] || die "Only Ubuntu is supported (found: ${os_id:-unknown})."
  case "$VERSION_ID" in
    20.04|22.04|24.04) ;;
    *) die "Supported Ubuntu versions: 20.04, 22.04, 24.04 (found: ${VERSION_ID:-unknown})." ;;
  esac
  ARCH=$(dpkg --print-architecture)
  [[ "$ARCH" == "amd64" || "$ARCH" == "arm64" ]] || die "Supported architectures: amd64, arm64 (found: $ARCH)."

  # Privileges
  if [[ "$MODE" == "server" ]]; then
    [[ $EUID -eq 0 ]] || die "Server mode must run as root (use sudo)."
  else
    [[ $EUID -ne 0 ]] || die "Dev mode must run as your normal user (not root). It uses sudo when needed."
    command -v sudo >/dev/null || die "sudo is required in dev mode."
    [[ "$ROLE" == "all" ]] || die "Dev mode supports only --role all."
  fi

  # Version (not needed to uninstall or add a domain to a named instance)
  if [[ ( $UNINSTALL -eq 0 && $ADD_DOMAIN -eq 0 ) || -z "$NAME" ]]; then
    [[ -n "$ODOO_VERSION" ]] || die "--version is required."
  fi
  if [[ -n "$ODOO_VERSION" ]]; then
    [[ "$ODOO_VERSION" =~ ^([0-9]+)(\.0)?$ ]] || die "--version must look like 17 or 17.0"
    MAJOR="${BASH_REMATCH[1]}"
    (( MAJOR >= 11 )) || die "Odoo $MAJOR uses Python 2 and is not supported. Use 11 or newer."
    [[ -n "$ODOO_BRANCH" ]] || ODOO_BRANCH="${MAJOR}.0"
  else
    MAJOR=0
  fi

  # Name
  [[ -n "$NAME" ]] || NAME="odoo${MAJOR}"
  [[ "$NAME" =~ ^[a-z][a-z0-9_]{1,30}$ ]] || die "--name must be lowercase letters, digits or _ (2-31 chars), starting with a letter."
  NAME_ID="${NAME//[^a-z0-9_]/_}"

  # DB user: one per instance, so each instance sees only its own databases
  [[ -n "$DB_USER" ]] || DB_USER="$NAME"
  [[ "$DB_USER" != *'"'* && "$DB_USER" != *"'"* ]] || die "--db-user contains invalid characters."
  [[ "$DB_USER" != "postgres" ]] || die "Odoo must not use the postgres superuser."

  # Paths
  if [[ "$MODE" == "server" ]]; then
    [[ -z "$BASE_DIR$VENV_DIR$CONF_FILE" ]] || die "--base-dir, --venv-dir and --conf-file are for dev mode only."
    BASE="/opt/odoo/$NAME"
    CONF="/etc/odoo/$NAME.conf"
    LOGFILE="/var/log/odoo/$NAME.log"
    CRED_FILE="/root/odoo-$NAME-credentials.txt"
    SERVICE="$NAME"
    UNIT_FILE="/etc/systemd/system/$SERVICE.service"
    NGINX_SITE="/etc/nginx/sites-available/$NAME.conf"
    LOGROTATE_FILE="/etc/logrotate.d/odoo-$NAME"
    PY_INSTALL_DIR="/opt/odoo/.python"
    UV_BIN_DIR="/usr/local/bin"
  else
    [[ -n "$BASE_DIR" ]] || die "Dev mode needs --base-dir: the folder of this instance (code, attachments, config, run script), e.g. --base-dir ~/odoo/$NAME"
    BASE="$(realpath -m "$BASE_DIR")"
    MARKER="$BASE/.odoo-install"
    [[ "$BASE" != "/" && "$BASE" != "$(realpath -m "$HOME")" ]] \
      || die "--base-dir cannot be / or your home folder; give the instance a folder of its own."
    VENV=""; CONF=""
    if [[ -f "$MARKER" ]]; then
      local owner
      owner="$(marker_value name)"
      [[ "$owner" == "$NAME" ]] || die "$BASE belongs to instance '$owner'. Use --name $owner or another --base-dir."
      VENV="$(marker_value venv)"; CONF="$(marker_value conf)"
    elif [[ $UNINSTALL -eq 1 ]]; then
      die "$BASE is not an instance installed by this script (no .odoo-install file in it)."
    fi
    [[ -n "$VENV_DIR" ]] && VENV="$(realpath -m "$VENV_DIR")"
    [[ -n "$CONF_FILE" ]] && CONF="$(realpath -m "$CONF_FILE")"
    [[ -n "$VENV" ]] || VENV="$BASE/venv"
    [[ -n "$CONF" ]] || CONF="$BASE/odoo.conf"
    LOGFILE=""
    CRED_FILE="$BASE/credentials.txt"
    SERVICE=""
    PY_INSTALL_DIR=""
    UV_BIN_DIR="$HOME/.local/bin"
  fi
  [[ "$MODE" == "server" ]] && VENV="$BASE/venv"
  if [[ -n "$ODOO_SRC" ]]; then
    SRC="$(realpath -m "$ODOO_SRC")"
    SRC_EXTERNAL=1
  else
    SRC="$BASE/src"
    SRC_EXTERNAL=0
  fi
  [[ -n "$DATA_DIR" ]] && DATA_DIR="$(realpath -m "$DATA_DIR")" || DATA_DIR="$BASE/data"

  if [[ $ADD_DOMAIN -eq 1 ]]; then
    [[ "$ROLE" == "all" || "$ROLE" == "app" ]] || die "--add-domain is for Odoo instances (role all or app)."
    [[ "$LOG_DAYS" =~ ^[0-9]+$ ]] || die "--log-days must be a number."
    return 0
  fi
  [[ $UNINSTALL -eq 1 ]] && return 0
  [[ "$MODE" == "dev" ]] && check_dev_paths

  # Role specific checks
  if [[ "$ROLE" == "app" ]]; then
    [[ -n "$DB_HOST" ]] || die "Role app needs --db-host."
    [[ -n "$DB_PASSWORD_FILE" ]] || die "Role app needs --db-password-file."
    [[ -r "$DB_PASSWORD_FILE" ]] || die "Cannot read $DB_PASSWORD_FILE."
    DB_PASSWORD="$(head -n1 "$DB_PASSWORD_FILE" | tr -d '\r\n')"
    [[ -n "$DB_PASSWORD" ]] || die "$DB_PASSWORD_FILE is empty."
    local perm; perm=$(stat -c '%a' "$DB_PASSWORD_FILE")
    [[ "$perm" =~ ^[0-7]00$ ]] || warn "$DB_PASSWORD_FILE is readable by others (mode $perm). Use chmod 600."
  else
    [[ -z "$DB_HOST" ]] || warn "--db-host is ignored for role $ROLE."
    DB_HOST=""
    DB_PASSWORD=""
  fi

  if [[ "$ROLE" == "db" ]]; then
    [[ -n "$DB_ALLOW" ]] || die "Role db needs --db-allow with the Odoo server addresses."
    validate_db_allow
  else
    [[ -z "$DB_ALLOW" ]] || warn "--db-allow is used only with --role db; ignored."
  fi

  if [[ -n "$DOMAIN" || $SSL -eq 1 ]]; then
    [[ "$MODE" == "server" ]] || die "--domain/--ssl are for server mode."
    [[ "$ROLE" != "db" ]] || die "--domain/--ssl make no sense for role db."
  fi
  [[ $SSL -eq 0 || -n "$DOMAIN" ]] || die "--ssl needs --domain."

  [[ "$LOG_DAYS" =~ ^[0-9]+$ ]] || die "--log-days must be a number."
  [[ -z "$WORKERS" || "$WORKERS" =~ ^[0-9]+$ ]] || die "--workers must be a number."
  [[ -z "$PY_VERSION" || "$PY_VERSION" =~ ^3\.[0-9]+$ ]] || die "--python must look like 3.11"
  [[ -z "$PG_VERSION" || "$PG_VERSION" =~ ^[0-9]+$ ]] || die "--pg-version must be a number."
  [[ $PG_EXISTING -eq 0 || -z "$PG_VERSION" ]] || die "Use either --pg-existing or --pg-version, not both."
  [[ $PG_EXISTING -eq 0 || "$ROLE" != "app" ]] || warn "--pg-existing is ignored for role app (PostgreSQL is on another server)."

  # Security choices
  if [[ "$HTTP_INTERFACE" != "127.0.0.1" && "$HTTP_INTERFACE" != "localhost" ]]; then
    warn "Odoo will listen on $HTTP_INTERFACE: its port is reachable without nginx in front."
  fi
  # The database manager stays visible so the first database can be created in the
  # browser; the summary explains how to hide it afterwards.
  [[ -n "$LIST_DB" ]] || LIST_DB="True"

  # Versions
  # Role app needs only a client; roles all and db pick a cluster in choose_pg_cluster.
  [[ "$ROLE" != "app" || -n "$PG_VERSION" ]] || PG_VERSION="$(pg_for_major "$MAJOR")"
  PY_FROM_TABLE="$(python_for_major "$MAJOR")"
  if (( MAJOR <= 12 )); then
    warn "Odoo $MAJOR is not tested with this script."
  elif (( MAJOR >= 20 )); then
    warn "Odoo $MAJOR is newer than the versions tested with this script."
  fi
  if (( MAJOR >= 16 )); then GEVENT_KEY="gevent_port"; CHAT_PATH="/websocket"
  else GEVENT_KEY="longpolling_port"; CHAT_PATH="/longpolling"; fi

  # Addons paths
  EXTRA_ADDONS=()
  if [[ -n "$ADDONS" ]]; then
    local p
    IFS=',' read -r -a _addons <<<"$ADDONS"
    for p in "${_addons[@]}"; do
      [[ -n "$p" ]] || continue
      p="$(realpath -m "$p")"
      [[ -d "$p" ]] || die "Addons folder not found: $p"
      has_modules "$p" || die "No Odoo modules found directly inside: $p"
      EXTRA_ADDONS+=("$p")
    done
  fi
  if [[ -n "$ENTERPRISE" ]]; then
    ENTERPRISE="$(realpath -m "$ENTERPRISE")"
    has_modules "$ENTERPRISE" || die "No modules found in enterprise folder: $ENTERPRISE"
  fi
  if [[ $SRC_EXTERNAL -eq 1 ]]; then
    [[ -f "$SRC/odoo-bin" ]] || die "No odoo-bin found in $SRC"
  fi
}

marker_value() {  # marker_value KEY -> value from $MARKER (dev instance folder)
  [[ -f "$MARKER" ]] || return 0
  awk -F'=' -v k="$1" '$1==k {sub(/^[^=]*=/, ""); print; exit}' "$MARKER"
}

write_marker() {
  printf 'name=%s\nvenv=%s\nconf=%s\n' "$NAME" "$VENV" "$CONF" >"$MARKER"
}

# A path can be created only if its nearest existing parent is a folder.
check_creatable() {  # check_creatable PATH OPTION
  local p="$1"
  while [[ ! -e "$p" && "$p" != "/" ]]; do p="$(dirname "$p")"; done
  [[ -d "$p" ]] || die "$2: $p is a file, not a folder, so $1 cannot be created."
}

# Dev mode writes and deletes only in folders it made itself: checked before anything changes.
check_dev_paths() {
  check_creatable "$BASE" "--base-dir"
  if [[ -d "$BASE" && ! -f "$MARKER" && -n "$(ls -A "$BASE" 2>/dev/null)" ]]; then
    die "--base-dir $BASE is not empty and was not made by this script. Choose a new or empty folder."
  fi

  check_creatable "$VENV" "--venv-dir"
  [[ "$VENV" != "/" && "$VENV" != "$(realpath -m "$HOME")" ]] || die "--venv-dir cannot be / or your home folder."
  if [[ -d "$VENV" && ! -f "$VENV/pyvenv.cfg" && -n "$(ls -A "$VENV" 2>/dev/null)" ]]; then
    die "--venv-dir $VENV is not empty and is not a Python virtualenv. Choose a new or empty folder, e.g. $VENV/$NAME"
  fi

  check_creatable "$(dirname "$CONF")" "--conf-file"
  if [[ -e "$CONF" ]]; then
    [[ -f "$CONF" ]] || die "--conf-file $CONF exists and is not a file."
    head -n1 "$CONF" | grep -q '^; Generated by odoo-install.sh' \
      || die "--conf-file $CONF exists and was not written by this script; it is not overwritten. Choose another path."
  fi
}

has_modules() {
  local d
  for d in "$1"/*/; do
    [[ -f "$d/__manifest__.py" || -f "$d/__openerp__.py" ]] && return 0
  done
  return 1
}

validate_db_allow() {
  DB_ALLOW_LIST=()
  local item ip mask
  IFS=',' read -r -a _allow <<<"$DB_ALLOW"
  for item in "${_allow[@]}"; do
    item="${item// /}"
    [[ -n "$item" ]] || continue
    if [[ "$item" =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3})(/([0-9]{1,2}))?$ ]]; then
      ip="${BASH_REMATCH[1]}"; mask="${BASH_REMATCH[4]:-32}"
    else
      die "--db-allow: '$item' is not an IPv4 address or IPv4/mask."
    fi
    (( mask >= 1 && mask <= 32 )) || die "--db-allow: refused '$item' (allows the whole internet)."
    [[ "$ip" != "0.0.0.0" ]] || die "--db-allow: refused '$item' (allows the whole internet)."
    (( mask >= 24 )) || warn "--db-allow: '$item' is a wide range (/$mask). Prefer exact server addresses (/32)."
    DB_ALLOW_LIST+=("$ip/$mask")
  done
  [[ ${#DB_ALLOW_LIST[@]} -gt 0 ]] || die "--db-allow is empty."
}

# ----------------------------------------------------------------------------
# Ports, workers
# ----------------------------------------------------------------------------
read_conf_value() {  # read_conf_value KEY -> value from existing $CONF
  [[ -f "$CONF" ]] || return 0
  awk -F' *= *' -v k="$1" '$1==k {print $2; exit}' "$CONF" 2>/dev/null || true
}

choose_ports() {
  local existing
  existing="$(read_conf_value http_port)"
  [[ -n "$existing" ]] || existing="$(read_conf_value xmlrpc_port)"
  if [[ -z "$HTTP_PORT" ]]; then
    if [[ -n "$existing" ]]; then
      HTTP_PORT="$existing"
    else
      local p=8069
      while port_in_use "$p" || port_in_use $((p + 3)); do p=$((p + 100)); done
      HTTP_PORT=$p
    fi
  elif [[ "$HTTP_PORT" != "$existing" ]] && port_in_use "$HTTP_PORT"; then
    die "Port $HTTP_PORT is already in use."
  fi
  [[ "$HTTP_PORT" =~ ^[0-9]+$ ]] || die "--http-port must be a number."
  GEVENT_PORT=$((HTTP_PORT + 3))
}

compute_workers() {
  if [[ -n "$WORKERS" ]]; then return; fi
  if [[ "$MODE" == "dev" ]]; then WORKERS=0; return; fi
  local cores mem_mb by_cpu by_mem
  cores=$(nproc)
  mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
  if (( mem_mb < 2048 )); then
    WORKERS=0
    warn "Less than 2 GB RAM: Odoo will run without workers (threaded mode)."
    return
  fi
  by_cpu=$((cores * 2 + 1))
  by_mem=$(((mem_mb - 1024) / 400))
  WORKERS=$(( by_cpu < by_mem ? by_cpu : by_mem ))
  (( WORKERS >= 2 )) || WORKERS=2
}

# ----------------------------------------------------------------------------
# Plan
# ----------------------------------------------------------------------------
print_plan() {
  printf '\n%sOdoo installer %s — plan%s\n' "$C_BLD" "$SCRIPT_VERSION" "$C_RST"
  printf '  %-22s %s\n' "System" "Ubuntu $VERSION_ID ($ARCH)"
  printf '  %-22s %s\n' "Mode / role" "$MODE / $ROLE"
  printf '  %-22s %s\n' "Instance name" "$NAME"
  [[ "$MODE" == "dev" ]] && printf '  %-22s %s\n' "Instance folder" "$BASE"
  if [[ "$ROLE" != "db" ]]; then
    printf '  %-22s %s\n' "Odoo version" "$MAJOR (branch $ODOO_BRANCH)"
    if [[ $SRC_EXTERNAL -eq 1 ]]; then
      printf '  %-22s %s\n' "Odoo source" "$SRC (existing, not downloaded)"
    else
      printf '  %-22s %s\n' "Odoo source" "$ODOO_REPO -> $SRC"
    fi
    printf '  %-22s %s\n' "Python" "${PY_VERSION:-${PY_FROM_TABLE:-read from source after download}}"
    printf '  %-22s %s\n' "Virtualenv" "$VENV"
    printf '  %-22s %s\n' "Config file" "$CONF"
    printf '  %-22s %s\n' "Attachments (data)" "$DATA_DIR"
    [[ ${#EXTRA_ADDONS[@]} -gt 0 ]] && printf '  %-22s %s\n' "Extra addons" "${EXTRA_ADDONS[*]}"
    [[ -n "$ENTERPRISE" ]] && printf '  %-22s %s\n' "Enterprise" "$ENTERPRISE"
    printf '  %-22s %s\n' "Odoo listens on" "$HTTP_INTERFACE:$HTTP_PORT (live chat port $GEVENT_PORT)"
    printf '  %-22s %s\n' "Workers" "$WORKERS"
    printf '  %-22s %s\n' "Database manager" "$([[ $LIST_DB == True ]] && echo visible || echo hidden)"
    [[ -n "$DBFILTER" ]] && printf '  %-22s %s\n' "dbfilter" "$DBFILTER"
  fi
  if [[ "$ROLE" == "app" ]]; then
    printf '  %-22s %s\n' "PostgreSQL" "remote $DB_HOST:$DB_PORT as $DB_USER (client $PG_VERSION here)"
  else
    printf '  %-22s %s\n' "PostgreSQL" "$PG_VERSION on port $PG_PORT ($PG_NOTE)"
    if [[ -n "$MOVE_FROM_PORT" ]]; then
      printf '  %-22s %s\n' "Change of version" "from PostgreSQL $MOVE_FROM_VERSION (port $MOVE_FROM_PORT): the databases are moved by you, with the steps printed"
    fi
    if [[ "$MODE" == "dev" ]]; then
      printf '  %-22s %s\n' "DB user" "$DB_USER (not superuser; password login on 127.0.0.1, saved in $CRED_FILE)"
    else
      printf '  %-22s %s\n' "DB user" "$DB_USER (not superuser, can create databases)"
    fi
  fi
  [[ "$ROLE" == "db" ]] && printf '  %-22s %s\n' "Allowed Odoo servers" "${DB_ALLOW_LIST[*]} (password required)"
  if [[ "$MODE" == "server" && "$ROLE" != "db" ]]; then
    printf '  %-22s %s\n' "Service" "$SERVICE (user $NAME)"
    printf '  %-22s %s\n' "Log" "$LOGFILE (kept $LOG_DAYS days)"
    if [[ -n "$DOMAIN" ]]; then
      printf '  %-22s %s\n' "nginx" "$DOMAIN$([[ $SSL -eq 1 ]] && echo ' + Let'"'"'s Encrypt SSL')"
    else
      printf '  %-22s %s\n' "nginx" "server address, HTTP only (add a domain later with --add-domain)"
    fi
    printf '  %-22s %s\n' "/xmlrpc" "$([[ $ALLOW_XMLRPC -eq 1 ]] && echo open || echo blocked)"
    printf '  %-22s %s\n' "/jsonrpc" "$([[ $BLOCK_JSONRPC -eq 1 ]] && echo blocked || echo open)"
  fi
  if [[ ${#PGDG_FIX_FILES[@]} -gt 0 ]]; then
    printf '  %-22s %s\n' "apt source fix" "${PGDG_FIX_FILES[*]}: PostgreSQL moved Ubuntu $OS_CODENAME to apt-archive.postgresql.org; the address is updated (backup kept)"
  fi
  if [[ ${#WARNINGS[@]} -gt 0 ]]; then
    printf '\n%sWarnings:%s\n' "$C_YEL" "$C_RST"
    local w; for w in "${WARNINGS[@]}"; do printf '  - %s\n' "$w"; done
  fi
  echo
}

# ----------------------------------------------------------------------------
# Preflight
# ----------------------------------------------------------------------------
preflight() {
  step "Checking the system"
  curl -fsS --max-time 15 -o /dev/null https://github.com || die "No internet access (cannot reach github.com)."
  ok "Internet access"

  local target free_gb
  target="$(dirname "$BASE")"
  while [[ ! -d "$target" ]]; do target="$(dirname "$target")"; done
  free_gb=$(df -BG --output=avail "$target" | tail -n1 | tr -dc '0-9')
  (( free_gb >= 5 )) || die "Only ${free_gb} GB free in $target; at least 5 GB needed."
  ok "Disk space: ${free_gb} GB free"

  local mem_mb
  mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
  (( mem_mb >= 1024 )) || die "At least 1 GB RAM is needed (found ${mem_mb} MB)."
  (( mem_mb >= 2048 )) || warn "Only ${mem_mb} MB RAM; 2 GB or more is recommended."
  ok "Memory: ${mem_mb} MB"

  if [[ "$ROLE" != "db" && $SRC_EXTERNAL -eq 0 && ! -d "$SRC/.git" ]]; then
    if command -v git >/dev/null; then
      if git ls-remote --exit-code --heads "$ODOO_REPO" "$ODOO_BRANCH" >/dev/null 2>&1; then
        ok "Branch $ODOO_BRANCH exists in $ODOO_REPO"
      else
        local avail
        avail=$(git ls-remote --heads "$ODOO_REPO" 2>/dev/null | grep -oE 'refs/heads/[0-9]+\.0$' | sed 's#refs/heads/##' | sort -V | tr '\n' ' ' || true)
        die "Branch $ODOO_BRANCH not found in $ODOO_REPO. Available: ${avail:-none found (check access to the repository)}"
      fi
    else
      info "git not installed yet; the branch is checked after installing it."
    fi
  fi
}

# ----------------------------------------------------------------------------
# Packages
# ----------------------------------------------------------------------------
install_base_packages() {
  step "Installing system packages"
  local pkgs=(ca-certificates curl gnupg openssl iproute2)
  if [[ "$ROLE" != "db" ]]; then
    pkgs+=(git build-essential pkg-config libpq-dev libxml2-dev libxslt1-dev
           libldap2-dev libsasl2-dev libjpeg-dev zlib1g-dev libfreetype6-dev
           libffi-dev libssl-dev fontconfig xfonts-75dpi xfonts-base nodejs npm)
  fi
  apt_install "${pkgs[@]}"
  if [[ "$ROLE" != "db" ]]; then
    apt_install_optional fonts-dejavu-core fonts-noto-core
    if [[ $SRC_EXTERNAL -eq 0 && ! -d "$SRC/.git" ]]; then
      git ls-remote --exit-code --heads "$ODOO_REPO" "$ODOO_BRANCH" >/dev/null 2>&1 \
        || die "Branch $ODOO_BRANCH not found in $ODOO_REPO."
    fi
  fi
  ok "System packages"
}

# ----------------------------------------------------------------------------
# PostgreSQL
# ----------------------------------------------------------------------------
ensure_pgdg_if_needed() {  # $1 = package name that must be installable
  apt_update
  if apt-cache show "$1" >/dev/null 2>&1; then return 0; fi
  info "Adding the official PostgreSQL repository for $1"
  as_root install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | as_root tee /etc/apt/keyrings/pgdg.asc >/dev/null
  local base="https://apt.postgresql.org/pub/repos/apt"
  if ! curl -fsI --max-time 15 "$base/dists/${OS_CODENAME}-pgdg/Release" >/dev/null 2>&1; then
    base="https://apt-archive.postgresql.org/pub/repos/apt"
    warn "Ubuntu $OS_CODENAME is no longer on the main PostgreSQL repository; using the archive repository."
  fi
  echo "deb [signed-by=/etc/apt/keyrings/pgdg.asc] $base ${OS_CODENAME}-pgdg main" \
    | as_root tee /etc/apt/sources.list.d/pgdg.list >/dev/null
  APT_UPDATED=0
  apt_update
  apt-cache show "$1" >/dev/null 2>&1 || die "Package $1 is not available for Ubuntu $OS_CODENAME."
}

setup_postgres() {
  if [[ "$ROLE" == "app" ]]; then
    step "Installing PostgreSQL client $PG_VERSION"
    ensure_pgdg_if_needed "postgresql-client-$PG_VERSION"
    apt_install "postgresql-client-$PG_VERSION"
    ok "PostgreSQL client"
    return
  fi

  step "Installing PostgreSQL server"
  # Other clusters are never stopped, started or changed.
  case "$PG_ACTION" in
    use)
      info "Using PostgreSQL $PG_VERSION on port $PG_PORT ($PG_NOTE)."
      ;;
    start)
      info "Starting the stopped PostgreSQL $PG_VERSION cluster ($PG_CLUSTER, port $PG_PORT)."
      as_root pg_ctlcluster "$PG_VERSION" "$PG_CLUSTER" start
      ;;
    install)
      ensure_pgdg_if_needed "postgresql-$PG_VERSION"
      apt_install "postgresql-$PG_VERSION" "postgresql-client-$PG_VERSION"
      as_root systemctl enable postgresql >/dev/null 2>&1 || true
      # Ubuntu creates the "main" cluster on the first free port; create it if it did not.
      if ! pg_clusters | awk -v v="$PG_VERSION" '$1==v {f=1} END {exit !f}'; then
        as_root pg_createcluster "$PG_VERSION" main >/dev/null
      fi
      local line
      line="$(pg_clusters | awk -v v="$PG_VERSION" '$1==v {print; exit}')"
      PG_CLUSTER="$(awk '{print $2}' <<<"$line")"
      PG_PORT="$(awk '{print $3}' <<<"$line")"
      [[ "$(awk '{print $4}' <<<"$line")" == online* ]] || as_root pg_ctlcluster "$PG_VERSION" "$PG_CLUSTER" start
      ;;
    *) die "Internal error: no PostgreSQL cluster chosen." ;;
  esac
  as_postgres pg_isready -q -p "$PG_PORT" || die "PostgreSQL $PG_VERSION is not ready on port $PG_PORT (check: pg_lsclusters)."
  PG_CONF_FILE="$(pg_sql 'SHOW config_file')"
  PG_HBA_FILE="$(pg_sql 'SHOW hba_file')"
  PG_CONF_D="$(dirname "$PG_CONF_FILE")/conf.d"
  ok "PostgreSQL $PG_VERSION running on port $PG_PORT"

  # Make sure new passwords are stored with scram (default only from PG 14)
  local enc; enc="$(pg_sql 'SHOW password_encryption')"
  if [[ "$enc" != "scram-sha-256" ]]; then
    as_root grep -qE "^\s*include_dir\s*=\s*'conf.d'" "$PG_CONF_FILE" \
      || die "PostgreSQL config has no include_dir 'conf.d'; cannot apply settings safely."
    echo "password_encryption = 'scram-sha-256'" | as_root tee "$PG_CONF_D/90-odoo-install-scram.conf" >/dev/null
    pg_sql 'SELECT pg_reload_conf()' >/dev/null
    ok "Password encryption set to scram-sha-256"
  fi
}

setup_db_role() {
  [[ "$ROLE" == "app" ]] && return 0
  step "Creating database user $DB_USER"
  local exists super comment tag="odoo-install:$NAME"
  exists="$(pg_sql "SELECT 1 FROM pg_roles WHERE rolname = '$DB_USER'")"
  if [[ -z "$exists" ]]; then
    pg_sql "CREATE ROLE \"$DB_USER\" LOGIN CREATEDB NOSUPERUSER NOCREATEROLE" >/dev/null
    pg_sql "COMMENT ON ROLE \"$DB_USER\" IS '$tag'" >/dev/null
    ok "Created role $DB_USER (can create databases, not superuser)"
  elif [[ "$MODE" == "server" ]]; then
    super="$(pg_sql "SELECT rolsuper FROM pg_roles WHERE rolname = '$DB_USER'")"
    pg_sql "ALTER ROLE \"$DB_USER\" LOGIN CREATEDB NOSUPERUSER NOCREATEROLE" >/dev/null
    [[ "$super" == "t" ]] && warn "Role $DB_USER was superuser; superuser rights were removed."
    ok "Role $DB_USER exists; rights checked"
  else
    # Dev mode sets a password on the role: never take over a role made by someone else.
    comment="$(pg_sql "SELECT shobj_description(oid, 'pg_authid') FROM pg_roles WHERE rolname = '$DB_USER'")"
    [[ "$comment" == "$tag" ]] \
      || die "Database user $DB_USER already exists on PostgreSQL $PG_VERSION and was not made for this instance. Use another --name or --db-user."
    ok "Role $DB_USER exists"
  fi

  if [[ "$ROLE" == "db" || "$MODE" == "dev" ]]; then
    load_or_create_credentials
    pg_sql "ALTER ROLE \"$DB_USER\" PASSWORD '$DB_PASSWORD'" >/dev/null
    ok "Password set for $DB_USER"
  fi
}

setup_db_network() {
  [[ "$ROLE" == "db" ]] || return 0
  step "Allowing Odoo servers to reach PostgreSQL"

  # listen_addresses: localhost + this server's address towards each allowed server
  local cur want=() a ip src changed=0
  cur="$(pg_sql 'SHOW listen_addresses')"
  if [[ "$cur" == "*" ]]; then
    warn "PostgreSQL already listens on all addresses (*); left unchanged. Consider restricting it."
  else
    IFS=',' read -r -a want <<<"${cur// /}"
    for a in "${DB_ALLOW_LIST[@]}"; do
      ip="${a%/*}"
      src="$(ip -4 route get "$ip" 2>/dev/null | grep -oE 'src [0-9.]+' | awk '{print $2}' | head -n1)"
      [[ -n "$src" ]] || die "Cannot find a local address that reaches $ip."
      [[ " ${want[*]} " == *" $src "* ]] || { want+=("$src"); changed=1; }
    done
    [[ " ${want[*]} " == *" localhost "* ]] || want=("localhost" "${want[@]}")
    if [[ $changed -eq 1 ]]; then
      as_root grep -qE "^\s*include_dir\s*=\s*'conf.d'" "$PG_CONF_FILE" \
        || die "PostgreSQL config has no include_dir 'conf.d'; cannot apply settings safely."
      local joined; joined="$(IFS=','; echo "${want[*]}")"
      echo "listen_addresses = '$joined'" | as_root tee "$PG_CONF_D/90-odoo-install-listen.conf" >/dev/null
      info "Restarting PostgreSQL to listen on: $joined"
      as_root pg_ctlcluster "$PG_VERSION" "$PG_CLUSTER" restart
      sleep 2
      ok "PostgreSQL listens on: $joined"
    else
      ok "PostgreSQL already listens on the needed addresses ($cur)"
    fi
  fi

  # pg_hba: one scram line per allowed address
  local line marker="# odoo-install:$NAME"
  as_root cp -p "$PG_HBA_FILE" "$PG_HBA_FILE.bak-$(date +%Y%m%d-%H%M%S)"
  for a in "${DB_ALLOW_LIST[@]}"; do
    line="host    all    \"$DB_USER\"    $a    scram-sha-256    $marker"
    if as_root grep -qF -- "$a    scram-sha-256    $marker" "$PG_HBA_FILE"; then
      info "pg_hba already allows $a"
    else
      echo "$line" | as_root tee -a "$PG_HBA_FILE" >/dev/null
      ok "pg_hba: $DB_USER may connect from $a (password required)"
    fi
  done
  pg_sql 'SELECT pg_reload_conf()' >/dev/null
  local errors
  errors="$(pg_sql 'SELECT count(*) FROM pg_hba_file_rules WHERE error IS NOT NULL')"
  [[ "$errors" == "0" ]] || die "pg_hba.conf has errors after the change (see the .bak copy next to it)."

  for a in "${DB_ALLOW_LIST[@]}"; do open_port "$PG_PORT" "$a"; done
}

# ----------------------------------------------------------------------------
# Credentials
# ----------------------------------------------------------------------------
load_or_create_credentials() {
  # Keeps secrets stable across re-runs.
  local f="$CRED_FILE" own_db=0
  # The database password is made here for role db, and in dev mode (password login).
  [[ "$ROLE" == "db" || "$MODE" == "dev" ]] && own_db=1
  if [[ -f "$f" ]]; then
    MASTER_PASSWORD="$(awk -F': ' '/^Odoo master password:/ {print $2}' "$f")"
    [[ $own_db -eq 1 ]] && DB_PASSWORD="$(awk -F': ' '/^Database password:/ {print $2}' "$f")"
  fi
  if [[ "$ROLE" != "db" && -z "${MASTER_PASSWORD:-}" ]]; then MASTER_PASSWORD="$(random_secret 16)"; NEW_SECRETS=1; fi
  if [[ $own_db -eq 1 && -z "${DB_PASSWORD:-}" ]]; then DB_PASSWORD="$(random_secret 24)"; NEW_SECRETS=1; fi

  local tmp; tmp="$(mktemp)"
  chmod 600 "$tmp"
  {
    echo "# Odoo instance $NAME — created by odoo-install.sh on $(date '+%F %T')"
    echo "# Move these values to your password manager, then you may delete this file."
    [[ "$ROLE" != "db" ]] && echo "Odoo master password: $MASTER_PASSWORD"
    if [[ $own_db -eq 1 ]]; then
      # During a move between versions, the old port stays until the databases are moved.
      echo "Database port: ${MOVE_FROM_PORT:-$PG_PORT}"
      echo "Database user: $DB_USER"
      echo "Database password: $DB_PASSWORD"
    fi
  } >"$tmp"
  if [[ "$MODE" == "server" ]]; then
    install -m 600 -o root -g root "$tmp" "$f"
  else
    install -m 600 "$tmp" "$f"
  fi
  rm -f "$tmp"
}

# ----------------------------------------------------------------------------
# System user, folders
# ----------------------------------------------------------------------------
setup_system_user() {
  [[ "$MODE" == "server" ]] || { mkdir -p "$BASE"; return 0; }
  step "Creating system user $NAME"
  if id "$NAME" >/dev/null 2>&1; then
    ok "User $NAME exists"
  else
    useradd --system --user-group --home-dir "$BASE" --no-create-home --shell /usr/sbin/nologin "$NAME"
    ok "User $NAME created"
  fi
  install -d -m 0755 /opt/odoo
  install -d -m 0750 -o root -g "$NAME" "$BASE"
  install -d -m 0755 /etc/odoo
  install -d -m 0755 /var/log/odoo
}

setup_data_dir() {
  if [[ "$MODE" == "server" ]]; then
    install -d -m 0750 "$DATA_DIR" 2>/dev/null || mkdir -p "$DATA_DIR"
    if ! chown "$NAME:$NAME" "$DATA_DIR" 2>/dev/null; then
      warn "Could not change owner of $DATA_DIR (shared folder?). Make sure user $NAME can write to it."
    fi
    chmod 0750 "$DATA_DIR" 2>/dev/null || true
    runuser -u "$NAME" -- test -w "$DATA_DIR" || die "User $NAME cannot write to $DATA_DIR."
  else
    mkdir -p "$DATA_DIR"
  fi
  ok "Attachments folder: $DATA_DIR"
}

# ----------------------------------------------------------------------------
# Odoo source
# ----------------------------------------------------------------------------
get_source() {
  step "Getting Odoo source"
  if [[ $SRC_EXTERNAL -eq 1 ]]; then
    ok "Using existing source: $SRC"
  elif [[ -d "$SRC/.git" ]]; then
    ok "Source already downloaded: $SRC (left as is)"
  else
    info "Downloading $ODOO_REPO branch $ODOO_BRANCH (this can take a few minutes)"
    git clone --depth 1 --branch "$ODOO_BRANCH" --single-branch "$ODOO_REPO" "$SRC"
    ok "Source downloaded"
  fi
  [[ -f "$SRC/odoo-bin" ]] || die "No odoo-bin in $SRC."
  [[ -f "$SRC/requirements.txt" ]] || die "No requirements.txt in $SRC."

  # Odoo 19+ declares its oldest PostgreSQL; compare with the one chosen before download.
  local min_pg
  min_pg="$(grep -oE '^MIN_PG_VERSION *= *[0-9]+' "$SRC/odoo/release.py" 2>/dev/null | grep -oE '[0-9]+$' || true)"
  # Skipped when the plan already warned about this PostgreSQL version.
  if [[ -n "$min_pg" && "$ROLE" == "all" && $PG_RANGE_WARNED -eq 0 ]] && (( PG_VERSION < min_pg )); then
    warn "This Odoo declares PostgreSQL $min_pg or newer, but PostgreSQL $PG_VERSION is used. Some operations may fail."
  fi
}

resolve_python() {
  local range min max
  range="$(python_range_from_source "$SRC")"
  if [[ -n "$range" ]]; then read -r min max <<<"$range"; fi
  if [[ -n "$PY_VERSION" ]]; then
    info "Python $PY_VERSION (forced with --python)"
    if (( MAJOR == 16 )) && [[ "$PY_VERSION" == "3.10" ]]; then
      warn "Odoo 16 on Python 3.10 pins gevent 21.8.0, which has no ready wheel and no longer builds; the install will likely fail. Leave --python out to use 3.9."
    fi
  elif [[ -n "$PY_FROM_TABLE" ]]; then
    PY_VERSION="$PY_FROM_TABLE"
    if [[ -n "${min:-}" ]] && ! { ver_le "$min" "$PY_VERSION" && ver_le "$PY_VERSION" "$max"; }; then
      warn "Tested Python $PY_VERSION is outside the range in the source ($min-$max); using $max."
      PY_VERSION="$max"
    fi
  elif [[ -n "${max:-}" ]]; then
    PY_VERSION="$max"
    info "Python $PY_VERSION read from the Odoo source (supported $min-$max)"
  else
    die "Cannot tell which Python this Odoo needs. Use --python X.Y"
  fi
  ok "Python $PY_VERSION"
}

# ----------------------------------------------------------------------------
# Python, virtualenv, requirements
# ----------------------------------------------------------------------------
setup_python() {
  step "Installing Python $PY_VERSION and Odoo requirements"
  export UV_PYTHON_PREFERENCE=only-managed
  if [[ "$MODE" == "server" ]]; then
    export UV_PYTHON_INSTALL_DIR="$PY_INSTALL_DIR"
    export UV_CACHE_DIR="/var/cache/odoo-install/uv"
  fi
  local UV
  if command -v uv >/dev/null; then
    UV="$(command -v uv)"
  elif [[ -x "$UV_BIN_DIR/uv" ]]; then
    UV="$UV_BIN_DIR/uv"
  else
    info "Installing uv (Python version manager) into $UV_BIN_DIR"
    mkdir -p "$UV_BIN_DIR"
    curl -LsSf https://astral.sh/uv/install.sh | env UV_UNMANAGED_INSTALL="$UV_BIN_DIR" sh >/dev/null
    UV="$UV_BIN_DIR/uv"
  fi
  [[ -x "$UV" ]] || die "uv could not be installed."

  "$UV" python install "$PY_VERSION"
  [[ "$MODE" == "server" ]] && chmod -R a+rX "$PY_INSTALL_DIR"

  if [[ -x "$VENV/bin/python" ]] && "$VENV/bin/python" -c "import sys; sys.exit(0 if '%d.%d' % sys.version_info[:2] == '$PY_VERSION' else 1)"; then
    ok "Virtualenv exists with Python $PY_VERSION"
  else
    # Delete only a virtualenv, never another folder given by mistake
    if [[ -e "$VENV" && ! -f "$VENV/pyvenv.cfg" && -n "$(ls -A "$VENV" 2>/dev/null)" ]]; then
      die "$VENV is not a Python virtualenv; it is not deleted. Choose another folder."
    fi
    rm -rf "$VENV"
    "$UV" venv --seed --python "$PY_VERSION" "$VENV" >/dev/null
    ok "Virtualenv created: $VENV"
  fi

  export PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_ROOT_USER_ACTION=ignore
  local constraint=""
  if (( MAJOR <= 14 )); then
    # Old requirements (e.g. feedparser 5) do not build with setuptools >= 58.
    constraint="$(mktemp)"
    echo "setuptools<58" >"$constraint"
    export PIP_CONSTRAINT="$constraint" PIP_BUILD_CONSTRAINT="$constraint"
    "$VENV/bin/python" -m pip install -q "setuptools<58" wheel
  elif (( MAJOR <= 16 )); then
    # Odoo <= 16 imports pkg_resources, removed from setuptools 81.
    "$VENV/bin/python" -m pip install -q "setuptools<81" wheel
  else
    "$VENV/bin/python" -m pip install -q --upgrade wheel
  fi
  # Odoo <= 14 pins python-ldap 3.2/3.3, which cannot build against OpenLDAP 2.5+
  # (Ubuntu 22.04 and newer). 3.4.0 is API compatible: use it in a temporary copy.
  local reqs="$SRC/requirements.txt" reqs_tmp=""
  if (( MAJOR <= 14 )) && grep -qE '^python-ldap==3\.[0-3]' "$reqs"; then
    reqs_tmp="$(mktemp)"
    sed -E 's/^python-ldap==3\.[0-3][0-9.]*/python-ldap==3.4.0/' "$reqs" >"$reqs_tmp"
    reqs="$reqs_tmp"
    info "Using python-ldap 3.4.0 instead of the old pinned version (needed on newer Ubuntu)"
  fi
  info "Installing Odoo Python requirements (can take several minutes)"
  "$VENV/bin/python" -m pip install -q -r "$reqs"
  [[ -n "$reqs_tmp" ]] && rm -f "$reqs_tmp"
  "$VENV/bin/python" -m pip install -q passlib
  [[ -n "$constraint" ]] && { rm -f "$constraint"; unset PIP_CONSTRAINT PIP_BUILD_CONSTRAINT; }
  ok "Python requirements installed"
}

# ----------------------------------------------------------------------------
# wkhtmltopdf and rtlcss
# ----------------------------------------------------------------------------
setup_wkhtmltopdf() {
  step "Installing wkhtmltopdf (PDF reports)"
  if command -v wkhtmltopdf >/dev/null && wkhtmltopdf --version 2>/dev/null | grep -q 'patched qt'; then
    ok "wkhtmltopdf with patched Qt already installed"
    return
  fi
  local code="$OS_CODENAME"
  [[ "$code" == "noble" ]] && code="jammy"
  local base="https://github.com/wkhtmltopdf/packaging/releases/download"
  local candidates=(
    "$base/0.12.6.1-2/wkhtmltox_0.12.6.1-2.${code}_${ARCH}.deb"
    "$base/0.12.6.1-3/wkhtmltox_0.12.6.1-3.${code}_${ARCH}.deb"
    "$base/0.12.6-1/wkhtmltox_0.12.6-1.${code}_${ARCH}.deb"
  )
  local tmpdir url deb=""
  tmpdir="$(mktemp -d)"
  for url in "${candidates[@]}"; do
    if curl -fsSL --max-time 120 -o "$tmpdir/wkhtmltox.deb" "$url"; then deb="$tmpdir/wkhtmltox.deb"; break; fi
  done
  if [[ -n "$deb" ]]; then
    chmod 644 "$deb"; chmod 755 "$tmpdir"
    apt_install "$deb"
    ok "wkhtmltopdf installed: $(wkhtmltopdf --version 2>/dev/null | head -n1)"
  else
    warn "Could not download the patched wkhtmltopdf; installing the Ubuntu one (headers/footers may be missing in PDFs)."
    apt_install wkhtmltopdf
  fi
  rm -rf "$tmpdir"
}

setup_rtlcss() {
  step "Installing rtlcss (right-to-left languages such as Arabic)"
  if command -v rtlcss >/dev/null; then ok "rtlcss already installed"; return; fi
  as_root npm install -g --silent rtlcss >/dev/null 2>&1 \
    || as_root npm install -g --silent rtlcss@2.6.2 >/dev/null 2>&1 \
    || { warn "rtlcss could not be installed; Arabic layout may be broken."; return; }
  ok "rtlcss installed"
}

# ----------------------------------------------------------------------------
# Permissions on code (server): readable by the service user, not writable
# ----------------------------------------------------------------------------
fix_code_permissions() {
  [[ "$MODE" == "server" ]] || return 0
  chown -R root:"$NAME" "$VENV"
  chmod -R g+rX,o-rwx "$VENV"
  if [[ $SRC_EXTERNAL -eq 0 ]]; then
    chown -R root:"$NAME" "$SRC"
    chmod -R g+rX,o-rwx "$SRC"
  fi
  local p
  for p in "$SRC/odoo-bin" "${EXTRA_ADDONS[@]}" ${ENTERPRISE:+"$ENTERPRISE"}; do
    runuser -u "$NAME" -- test -r "$p" || die "User $NAME cannot read $p. Fix its permissions and run again."
  done
}

# ----------------------------------------------------------------------------
# Odoo configuration
# ----------------------------------------------------------------------------
write_config() {
  step "Writing Odoo configuration"
  load_or_create_credentials
  local hash
  hash="$(printf '%s' "$MASTER_PASSWORD" | "$VENV/bin/python" -c 'import sys
from passlib.context import CryptContext
print(CryptContext(["pbkdf2_sha512"]).hash(sys.stdin.read()))')"

  local addons_path="$SRC/addons"
  [[ -d "$SRC/odoo/addons" ]] && addons_path="$SRC/odoo/addons,$addons_path"
  [[ -n "$ENTERPRISE" ]] && addons_path="$ENTERPRISE,$addons_path"
  local p
  for p in "${EXTRA_ADDONS[@]}"; do addons_path="$addons_path,$p"; done

  local tmp; tmp="$(mktemp)"
  {
    echo "; Generated by odoo-install.sh $SCRIPT_VERSION on $(date '+%F %T')"
    echo "; A copy of the previous file is kept next to it when it is regenerated."
    echo "[options]"
    echo "admin_passwd = $hash"
    echo "addons_path = $addons_path"
    echo "data_dir = $DATA_DIR"
    if [[ "$ROLE" == "app" ]]; then
      echo "db_host = $DB_HOST"
      echo "db_port = $DB_PORT"
      echo "db_password = $DB_PASSWORD"
    elif [[ "$MODE" == "dev" ]]; then
      # Odoo runs as you, not as $DB_USER: password login on this machine's own address
      echo "db_host = 127.0.0.1"
      echo "db_port = $PG_PORT"
      echo "db_password = $DB_PASSWORD"
    else
      # The service runs as user $NAME = database user: local login without a password
      echo "db_host = False"
      echo "db_port = $PG_PORT"
      echo "db_password = False"
    fi
    echo "db_user = $DB_USER"
    echo "list_db = $LIST_DB"
    [[ -n "$DBFILTER" ]] && echo "dbfilter = $DBFILTER"
    echo "http_interface = $HTTP_INTERFACE"
    echo "http_port = $HTTP_PORT"
    echo "$GEVENT_KEY = $GEVENT_PORT"
    echo "proxy_mode = $([[ "$MODE" == "server" ]] && echo True || echo False)"
    echo "workers = $WORKERS"
    if (( WORKERS > 0 )); then
      echo "max_cron_threads = 1"
      echo "limit_memory_soft = 2147483648"
      echo "limit_memory_hard = 2684354560"
      echo "limit_time_cpu = 600"
      echo "limit_time_real = 1200"
      echo "limit_request = 8192"
    fi
    if [[ "$MODE" == "server" ]]; then
      echo "logfile = $LOGFILE"
    fi
    echo "log_level = info"
  } >"$tmp"

  if [[ -f "$CONF" ]]; then
    cp -p "$CONF" "$CONF.bak-$(date +%Y%m%d-%H%M%S)"
    info "Previous config saved as $CONF.bak-*"
  fi
  if [[ "$MODE" == "server" ]]; then
    install -m 640 -o root -g "$NAME" "$tmp" "$CONF"
  else
    mkdir -p "$(dirname "$CONF")"
    install -m 600 "$tmp" "$CONF"
  fi
  rm -f "$tmp"
  ok "Config: $CONF"
}

# ----------------------------------------------------------------------------
# Service (server) or run script (dev)
# ----------------------------------------------------------------------------
setup_service() {
  if [[ "$MODE" == "dev" ]]; then
    step "Creating run script"
    cat >"$BASE/run.sh" <<EOF
#!/usr/bin/env bash
# Start Odoo instance $NAME. Extra options are passed to odoo-bin, e.g.:
#   ./run.sh -d mydb -u my_module
exec "$VENV/bin/python" "$SRC/odoo-bin" -c "$CONF" "\$@"
EOF
    chmod 755 "$BASE/run.sh"
    ok "Run script: $BASE/run.sh"
    return
  fi

  step "Creating service $SERVICE"
  [[ -f "$LOGFILE" ]] || touch "$LOGFILE"
  chown "$NAME:adm" "$LOGFILE"; chmod 640 "$LOGFILE"

  local protect_home="true" p
  for p in "$SRC" "$DATA_DIR" "${EXTRA_ADDONS[@]}" ${ENTERPRISE:+"$ENTERPRISE"}; do
    [[ "$p" == /home/* || "$p" == /root/* ]] && protect_home="read-only"
  done

  cat >"$UNIT_FILE" <<EOF
[Unit]
Description=Odoo $MAJOR ($NAME)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=$NAME
Group=$NAME
ExecStart=$VENV/bin/python $SRC/odoo-bin -c $CONF
Restart=on-failure
RestartSec=5
KillMode=mixed
LimitNOFILE=65536
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=$protect_home

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null 2>&1
  systemctl restart "$SERVICE"
  ok "Service $SERVICE enabled and started"

  cat >"$LOGROTATE_FILE" <<EOF
$LOGFILE {
    daily
    rotate $LOG_DAYS
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF
  ok "Log rotation: daily, keep $LOG_DAYS days"
}

# ----------------------------------------------------------------------------
# nginx + SSL
# ----------------------------------------------------------------------------
setup_nginx() {
  [[ "$MODE" == "server" ]] || return 0
  if [[ -n "$DOMAIN" ]]; then
    step "Configuring nginx for $DOMAIN"
  else
    step "Configuring nginx for the server address (no domain)"
  fi
  apt_install nginx

  local listen_opts="" server_name="$DOMAIN"
  if [[ -z "$DOMAIN" ]]; then
    # Answer on the server address: this site becomes nginx's default site.
    server_name="_"
    listen_opts=" default_server"
    local other
    other="$(grep -lsE 'listen[^;]*default_server' /etc/nginx/sites-enabled/* 2>/dev/null \
             | grep -vxF "/etc/nginx/sites-enabled/$NAME.conf" | grep -vxF /etc/nginx/sites-enabled/default || true)"
    [[ -z "$other" ]] || die "Another nginx site already answers on the server address ($other). Use --domain for this instance."
    if [[ -L /etc/nginx/sites-enabled/default ]]; then
      rm -f /etc/nginx/sites-enabled/default
      info "Disabled nginx's welcome page (sites-enabled/default); the file stays in sites-available."
    fi
  fi

  local chat_upstream="${NAME_ID}_chat"
  (( WORKERS > 0 )) || chat_upstream="${NAME_ID}_http"
  local blocks=""
  [[ $ALLOW_XMLRPC -eq 0 ]] && blocks+=$'    location ^~ /xmlrpc { return 403; }\n'
  [[ $BLOCK_JSONRPC -eq 1 ]] && blocks+=$'    location = /jsonrpc { return 403; }\n'

  cat >"$NGINX_SITE" <<EOF
# Odoo $NAME — generated by odoo-install.sh
upstream ${NAME_ID}_http { server 127.0.0.1:$HTTP_PORT; }
upstream ${NAME_ID}_chat { server 127.0.0.1:$GEVENT_PORT; }

map \$http_upgrade \$${NAME_ID}_conn_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80$listen_opts;
    listen [::]:80$listen_opts;
    server_name $server_name;

    client_max_body_size 200m;
    proxy_read_timeout 720s;
    proxy_connect_timeout 720s;
    proxy_send_timeout 720s;

    gzip on;
    gzip_types text/css text/plain text/xml application/json application/javascript;

$blocks
    location $CHAT_PATH {
        proxy_pass http://$chat_upstream;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$${NAME_ID}_conn_upgrade;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Real-IP \$remote_addr;
    }

    location / {
        proxy_pass http://${NAME_ID}_http;
        proxy_redirect off;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Real-IP \$remote_addr;
    }
}
EOF
  ln -sfn "$NGINX_SITE" "/etc/nginx/sites-enabled/$NAME.conf"
  nginx -t >/dev/null 2>&1 || { nginx -t; die "nginx configuration test failed."; }
  systemctl enable --now nginx >/dev/null 2>&1
  systemctl reload nginx
  ok "nginx site: $NGINX_SITE"

  open_port 80
  [[ -n "$DOMAIN" ]] && open_port 443

  if [[ $SSL -eq 1 && -n "$DOMAIN" ]]; then
    step "Getting SSL certificate for $DOMAIN"
    apt_install certbot python3-certbot-nginx
    local mail_args=(--register-unsafely-without-email)
    [[ -n "$EMAIL" ]] && mail_args=(--email "$EMAIL")
    if certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos --redirect "${mail_args[@]}"; then
      ok "SSL certificate installed (renews automatically)"
    else
      warn "SSL certificate failed. Check that $DOMAIN points to this server and port 80 is open, then run: certbot --nginx -d $DOMAIN"
    fi
  fi
}

# ----------------------------------------------------------------------------
# Host firewall (ufw or iptables rules file as on Oracle Cloud images)
# ----------------------------------------------------------------------------
FIREWALL_NOTES=()
open_port() {  # open_port PORT [SOURCE_CIDR]
  local port=$1 src=${2:-}
  FIREWALL_NOTES+=("tcp $port${src:+ from $src}")
  if command -v ufw >/dev/null && as_root ufw status 2>/dev/null | grep -q '^Status: active'; then
    if [[ -n "$src" ]]; then as_root ufw allow from "$src" to any port "$port" proto tcp >/dev/null
    else as_root ufw allow "$port/tcp" >/dev/null; fi
    ok "Firewall (ufw): opened tcp $port${src:+ from $src}"
    return
  fi
  local rules=/etc/iptables/rules.v4
  if as_root test -f "$rules" && as_root grep -qE '^-A INPUT .*-j REJECT' "$rules"; then
    local spec=(-p tcp -m state --state NEW -m tcp --dport "$port" -j ACCEPT)
    [[ -n "$src" ]] && spec=(-s "$src" "${spec[@]}")
    local line="-A INPUT ${spec[*]}"
    if ! as_root grep -qF -- "$line" "$rules"; then
      as_root cp -p "$rules" "$rules.bak-$(date +%Y%m%d-%H%M%S)"
      local tmp; tmp="$(mktemp)"
      awk -v r="$line" '!done && /^-A INPUT .*-j REJECT/ {print r; done=1} {print}' "$rules" >"$tmp"
      cat "$tmp" >"$rules"; rm -f "$tmp"
    fi
    if ! as_root iptables -C INPUT "${spec[@]}" 2>/dev/null; then
      local pos
      pos="$(as_root iptables -L INPUT --line-numbers -n | awk '$2=="REJECT" {print $1; exit}')"
      if [[ -n "$pos" ]]; then as_root iptables -I INPUT "$pos" "${spec[@]}"
      else as_root iptables -A INPUT "${spec[@]}"; fi
    fi
    ok "Firewall (iptables): opened tcp $port${src:+ from $src}"
    return
  fi
  info "No active host firewall found; nothing to open for tcp $port."
}

# ----------------------------------------------------------------------------
# Verification
# ----------------------------------------------------------------------------
verify() {
  step "Verifying"
  if [[ "$ROLE" == "db" ]]; then
    as_postgres pg_isready -q -p "$PG_PORT" || die "PostgreSQL is not ready."
    ok "PostgreSQL is accepting connections"
    return
  fi

  if [[ "$ROLE" == "app" ]]; then
    PGPASSWORD="$DB_PASSWORD" psql -X -qAt -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d postgres -c 'SELECT 1' >/dev/null 2>&1 \
      || die "Cannot connect to PostgreSQL at $DB_HOST:$DB_PORT as $DB_USER. Check the db server (--db-allow), password and network rules."
    ok "Connected to PostgreSQL at $DB_HOST:$DB_PORT"
  fi
  if [[ "$MODE" == "dev" ]]; then
    PGPASSWORD="$DB_PASSWORD" psql -X -qAt -h 127.0.0.1 -p "$PG_PORT" -U "$DB_USER" -d postgres -c 'SELECT 1' >/dev/null 2>&1 \
      || die "Cannot log in to PostgreSQL as $DB_USER with a password on 127.0.0.1:$PG_PORT. Its pg_hba.conf needs a line like: host all all 127.0.0.1/32 scram-sha-256"
    ok "Database login works: $DB_USER on 127.0.0.1:$PG_PORT"
  fi

  local url="http://127.0.0.1:$HTTP_PORT" resp="" dev_pid=""
  if [[ "$MODE" == "dev" ]]; then
    "$BASE/run.sh" >"$BASE/verify-run.log" 2>&1 &
    dev_pid=$!
  fi
  for _ in $(seq 1 45); do
    resp="$(json_version_info "$url")"
    [[ "$resp" == *server_version* ]] && break
    sleep 2
  done
  if [[ -n "$dev_pid" ]]; then kill "$dev_pid" 2>/dev/null || true; wait "$dev_pid" 2>/dev/null || true; fi

  if [[ "$resp" == *server_version* ]]; then
    ODOO_RUNNING_VERSION="$(printf '%s' "$resp" | grep -oE '"server_version": *"[^"]+"' | cut -d'"' -f4)"
    ok "Odoo answers on $url (version $ODOO_RUNNING_VERSION)"
  else
    if [[ "$MODE" == "server" ]]; then
      echo "---- last lines of $LOGFILE ----"; tail -n 30 "$LOGFILE" || true
      # Errors before Odoo opens its log file (e.g. a failed import) only reach the journal.
      echo "---- last lines of journalctl -u $SERVICE ----"
      journalctl -u "$SERVICE" --no-pager -n 30 || true
    else
      echo "---- last lines of $BASE/verify-run.log ----"; tail -n 30 "$BASE/verify-run.log" || true
    fi
    die "Odoo did not answer on $url."
  fi
  [[ "$MODE" == "dev" ]] && rm -f "$BASE/verify-run.log"

  [[ "$MODE" == "server" ]] && verify_nginx
  return 0
}

verify_nginx() {
  local resp=""
  for _ in $(seq 1 10); do
    resp="$(json_version_info "http://127.0.0.1" "$DOMAIN")"
    [[ "$resp" == *server_version* ]] && break
    # With SSL, port 80 redirects to https: check that instead.
    if [[ $SSL -eq 1 && -n "$DOMAIN" ]]; then
      resp="$(curl -sk --max-time 5 --resolve "$DOMAIN:443:127.0.0.1" -X POST -H 'Content-Type: application/json' \
              -d '{"jsonrpc":"2.0","method":"call","params":{}}' "https://$DOMAIN/web/webclient/version_info" 2>/dev/null || true)"
      [[ "$resp" == *server_version* ]] && break
    fi
    sleep 1
  done
  if [[ "$resp" == *server_version* ]]; then
    ok "nginx forwards ${DOMAIN:-the server address} to Odoo"
  else
    warn "nginx did not answer for ${DOMAIN:-the server address}; check: nginx -t && systemctl status nginx"
  fi
}

server_address() {  # local address; in clouds the public address may differ
  local a
  a="$(hostname -I 2>/dev/null | awk '{print $1}')"
  echo "${a:-<server-address>}"
}

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
summary() {
  printf '\n%s==============================================================%s\n' "$C_GRN" "$C_RST"
  printf '%s Done: %s (%s, role %s)%s\n' "$C_BLD" "$NAME" "$MODE" "$ROLE" "$C_RST"
  printf '%s==============================================================%s\n' "$C_GRN" "$C_RST"

  if [[ "$ROLE" == "db" ]]; then
    echo " PostgreSQL      : $PG_VERSION on port $PG_PORT"
    echo " PostgreSQL user : $DB_USER"
    echo " Allowed servers : ${DB_ALLOW_LIST[*]}"
    echo " Credentials     : $CRED_FILE"
    echo
    echo " On each Odoo server, put the database password in a file (chmod 600) and run:"
    echo "   sudo ./odoo-install.sh --version <N> --mode server --role app --name $NAME \\"
    echo "        --db-host <this server address> --db-password-file <file>$([[ "$PG_PORT" != 5432 ]] && echo " --db-port $PG_PORT")"
  else
    if [[ "$MODE" == "dev" ]]; then
      echo " Start Odoo      : $BASE/run.sh"
      echo " Open            : http://localhost:$HTTP_PORT"
    else
      if [[ -n "$DOMAIN" ]]; then
        echo " Open            : $([[ $SSL -eq 1 ]] && echo https || echo http)://$DOMAIN"
      else
        echo " Open            : http://$(server_address)   (or the server's public address; no domain yet)"
        echo " Add a domain    : sudo $0 --add-domain --name $NAME --domain <your-domain> --ssl"
      fi
      echo " Service         : systemctl status|restart|stop $SERVICE"
      echo " Log             : $LOGFILE (rotated daily, $LOG_DAYS days kept)"
    fi
    echo " Config          : $CONF"
    echo " Source          : $SRC"
    echo " Python          : $PY_VERSION in $VENV"
    echo " Attachments     : $DATA_DIR"
    echo " Credentials     : $CRED_FILE"
    [[ "${NEW_SECRETS:-0}" == "1" ]] && echo " Master password : $MASTER_PASSWORD   (shown once; also in the credentials file)"
    if [[ "$ROLE" == "all" ]]; then
      echo " PostgreSQL      : $PG_VERSION on port $PG_PORT, user $DB_USER"
      echo " Admin console   : sudo -u postgres psql -p $PG_PORT"
    fi
    if [[ "$MODE" == "dev" ]]; then
      echo " Database login  : psql -h 127.0.0.1 -p $PG_PORT -U $DB_USER -d <database>   (password in the credentials file)"
      echo "   To skip the password prompt, you may add this line to ~/.pgpass (chmod 600):"
      echo "     127.0.0.1:$PG_PORT:*:$DB_USER:$DB_PASSWORD"
    fi
    if [[ "$MODE" == "server" ]]; then
      echo
      echo " /xmlrpc         : $([[ $ALLOW_XMLRPC -eq 1 ]] && echo open || echo 'BLOCKED in nginx (use --allow-xmlrpc if an integration needs it)')"
      echo " /jsonrpc        : $([[ $BLOCK_JSONRPC -eq 1 ]] && echo 'BLOCKED in nginx' || echo open)"
    fi
  fi

  if [[ "$ROLE" != "db" && "$LIST_DB" == "True" && "$MODE" == "server" ]]; then
    echo
    echo " Database manager: VISIBLE (/web/database/manager), so you can create the first database."
    echo "   On a production server, hide it after creating your database:"
    echo "     1) edit $CONF and set:  list_db = False"
    echo "     2) systemctl restart $SERVICE"
  fi

  if [[ "$MODE" == "server" && ${#FIREWALL_NOTES[@]} -gt 0 ]]; then
    echo
    echo " If this server is in a cloud (Oracle, AWS, ...), also open in the provider's network rules:"
    local n; for n in "${FIREWALL_NOTES[@]}"; do echo "   - $n"; done
  fi
  if [[ ${#WARNINGS[@]} -gt 0 ]]; then
    printf '\n%s Warnings:%s\n' "$C_YEL" "$C_RST"
    local w; for w in "${WARNINGS[@]}"; do echo "   - $w"; done
  fi
  [[ -n "$INSTALL_LOG" ]] && echo && echo " Install log     : $INSTALL_LOG"
  echo
}

# ----------------------------------------------------------------------------
# Add a domain to an installed instance (nginx + optional SSL only)
# ----------------------------------------------------------------------------
add_domain() {
  [[ -f "$CONF" ]] || die "No config found for instance $NAME ($CONF)."
  [[ -f "$UNIT_FILE" ]] || die "No service found for instance $NAME ($UNIT_FILE)."

  HTTP_PORT="$(read_conf_value http_port)"
  [[ -n "$HTTP_PORT" ]] || HTTP_PORT="$(read_conf_value xmlrpc_port)"
  [[ "$HTTP_PORT" =~ ^[0-9]+$ ]] || die "Cannot read http_port from $CONF."
  GEVENT_PORT="$(read_conf_value gevent_port)"
  if [[ -n "$GEVENT_PORT" ]]; then
    CHAT_PATH="/websocket"
  else
    GEVENT_PORT="$(read_conf_value longpolling_port)"
    CHAT_PATH="/longpolling"
  fi
  [[ "$GEVENT_PORT" =~ ^[0-9]+$ ]] || GEVENT_PORT=$((HTTP_PORT + 3))
  WORKERS="$(read_conf_value workers)"
  [[ "$WORKERS" =~ ^[0-9]+$ ]] || WORKERS=0

  printf '\n%sAdd domain — plan%s\n' "$C_BLD" "$C_RST"
  printf '  %-22s %s\n' "Instance" "$NAME (service $SERVICE, Odoo port $HTTP_PORT)"
  printf '  %-22s %s\n' "Domain" "$DOMAIN$([[ $SSL -eq 1 ]] && echo ' + Let'"'"'s Encrypt SSL')"
  printf '  %-22s %s\n' "/xmlrpc" "$([[ $ALLOW_XMLRPC -eq 1 ]] && echo open || echo blocked)"
  printf '  %-22s %s\n' "/jsonrpc" "$([[ $BLOCK_JSONRPC -eq 1 ]] && echo blocked || echo open)"
  printf '  %-22s %s\n' "Not touched" "Odoo code, Python, databases, attachments"
  echo
  [[ $DRY_RUN -eq 0 ]] || { info "Dry run: nothing was changed."; exit 0; }
  confirm "Proceed?" || die "Cancelled."

  INSTALL_LOG="/var/log/odoo-install-$NAME-domain-$(date +%Y%m%d-%H%M%S).log"
  install -m 600 /dev/null "$INSTALL_LOG"
  exec > >(tee -a "$INSTALL_LOG") 2>&1

  setup_nginx

  step "Updating Odoo configuration"
  if [[ "$(read_conf_value proxy_mode)" != "True" ]]; then
    cp -p "$CONF" "$CONF.bak-$(date +%Y%m%d-%H%M%S)"
    if grep -qE '^proxy_mode *=' "$CONF"; then
      sed -i -E 's/^proxy_mode *=.*/proxy_mode = True/' "$CONF"
    else
      echo "proxy_mode = True" >>"$CONF"
    fi
    ok "proxy_mode = True"
  else
    ok "proxy_mode already True"
  fi
  systemctl restart "$SERVICE"

  step "Verifying"
  local resp=""
  for _ in $(seq 1 45); do
    resp="$(json_version_info "http://127.0.0.1:$HTTP_PORT")"
    [[ "$resp" == *server_version* ]] && break
    sleep 2
  done
  [[ "$resp" == *server_version* ]] || die "Odoo did not answer after the restart (see $LOGFILE)."
  ok "Odoo answers after the restart"
  verify_nginx

  printf '\n%s Done:%s %s now serves %s://%s\n' "$C_BLD" "$C_RST" "$NAME" "$([[ $SSL -eq 1 ]] && echo https || echo http)" "$DOMAIN"
  if [[ ${#FIREWALL_NOTES[@]} -gt 0 ]]; then
    echo " If this server is in a cloud, also open in the provider's network rules:"
    local n; for n in "${FIREWALL_NOTES[@]}"; do echo "   - $n"; done
  fi
  if [[ ${#WARNINGS[@]} -gt 0 ]]; then
    printf '%s Warnings:%s\n' "$C_YEL" "$C_RST"
    local w; for w in "${WARNINGS[@]}"; do echo "   - $w"; done
  fi
  echo " Log: $INSTALL_LOG"
}

# ----------------------------------------------------------------------------
# Uninstall
# ----------------------------------------------------------------------------
online_pg_ports() {
  command -v psql >/dev/null || return 0
  pg_clusters | awk '$4 ~ /^online/ {print $3}'
}

uninstall() {
  step "Uninstalling $NAME ($MODE)"
  local data_from_conf="" pg_port
  data_from_conf="$(read_conf_value data_dir)"
  pg_port="$(installed_pg_port)"   # read before the config is removed
  local found=0

  echo "This will remove: service, config, nginx site, log rotation, virtualenv, downloaded source."
  [[ $PURGE -eq 1 ]] && echo "PURGE also removes: attachments folder, logs, credentials, and (server, local DB) the databases owned by $DB_USER, the role and the system user."
  confirm "Continue?" || die "Cancelled."
  if [[ $PURGE -eq 1 ]]; then
    [[ -t 0 ]] || die "--purge needs a terminal to confirm."
    local typed
    read -r -p "Type the instance name ($NAME) to confirm PURGE: " typed
    [[ "$typed" == "$NAME" ]] || die "Name did not match. Nothing purged."
  fi

  if [[ "$MODE" == "server" ]]; then
    if [[ -f "$UNIT_FILE" ]]; then
      systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
      rm -f "$UNIT_FILE"; systemctl daemon-reload; found=1; ok "Service removed"
    fi
    if [[ -f "$NGINX_SITE" ]]; then
      rm -f "/etc/nginx/sites-enabled/$NAME.conf" "$NGINX_SITE"
      nginx -t >/dev/null 2>&1 && systemctl reload nginx; found=1; ok "nginx site removed"
    fi
    [[ -f "$LOGROTATE_FILE" ]] && { rm -f "$LOGROTATE_FILE"; ok "Log rotation removed"; }
    if [[ -f "$CONF" ]]; then
      cp -p "$CONF" "/root/$NAME.conf.removed-$(date +%Y%m%d-%H%M%S)"
      rm -f "$CONF"; found=1; ok "Config removed (copy kept in /root)"
    fi
    # pg_hba lines added for role db, on every running cluster
    local port hba
    for port in $(online_pg_ports); do
      PG_PORT="$port"
      hba="$(pg_sql 'SHOW hba_file' 2>/dev/null || true)"
      if [[ -n "$hba" ]] && grep -qF "# odoo-install:$NAME" "$hba"; then
        cp -p "$hba" "$hba.bak-$(date +%Y%m%d-%H%M%S)"
        sed -i "\|# odoo-install:$NAME\$|d" "$hba"
        pg_sql 'SELECT pg_reload_conf()' >/dev/null
        found=1; ok "pg_hba lines for $NAME removed on port $port (firewall rules, if any, are left in place)"
      fi
    done
  fi

  # Delete only what this script made: a virtualenv, its own source folder and config
  if [[ -f "$VENV/pyvenv.cfg" ]]; then rm -rf "$VENV"; found=1; ok "Virtualenv removed: $VENV"; fi
  if [[ -d "$BASE/src" ]]; then rm -rf "$BASE/src"; found=1; ok "Downloaded source removed"; fi
  if [[ "$MODE" == "dev" ]]; then
    rm -f "$BASE/run.sh"
    if [[ -f "$CONF" ]] && head -n1 "$CONF" | grep -q '^; Generated by odoo-install.sh'; then
      rm -f "$CONF"; found=1; ok "Run script and config removed"
    fi
  fi

  if [[ $PURGE -eq 1 ]]; then
    local d="${data_from_conf:-$DATA_DIR}"
    [[ -n "$d" && -d "$d" && "$d" != "/" ]] && { rm -rf "$d"; ok "Attachments removed: $d"; }
    rm -f "$CRED_FILE"
    if [[ "$MODE" == "server" ]]; then
      rm -f "$LOGFILE"*
      local db port
      for port in $(online_pg_ports); do
        PG_PORT="$port"
        [[ -n "$(pg_sql "SELECT 1 FROM pg_roles WHERE rolname = '$DB_USER'" 2>/dev/null || true)" ]] || continue
        for db in $(pg_sql "SELECT datname FROM pg_database d JOIN pg_roles r ON r.oid = d.datdba WHERE r.rolname = '$DB_USER'"); do
          pg_sql "DROP DATABASE \"$db\"" >/dev/null && ok "Database dropped: $db (port $port)"
        done
        pg_sql "DROP ROLE IF EXISTS \"$DB_USER\"" >/dev/null && ok "Role dropped: $DB_USER (port $port)"
      done
      id "$NAME" >/dev/null 2>&1 && { userdel "$NAME" 2>/dev/null || true; ok "System user removed: $NAME"; }
    else
      info "Dev mode: the databases and the database user $DB_USER are NOT dropped. Drop them yourself if needed."
    fi
    [[ "$MODE" == "dev" ]] && rm -f "$BASE"/install-*.log "$MARKER"
    rmdir "$BASE" 2>/dev/null || true
  else
    info "Kept: attachments ($([[ -n "$data_from_conf" ]] && echo "$data_from_conf" || echo "$DATA_DIR")), databases, logs, credentials."
  fi
  [[ $found -eq 1 ]] || warn "Nothing of instance $NAME was found."
  ok "Uninstall finished"
  if [[ $PURGE -eq 0 || "$MODE" == "dev" ]]; then
    print_manual_db_removal "${pg_port:-5432}"
  fi
}

# Commands to delete, by hand, what uninstall keeps in PostgreSQL.
print_manual_db_removal() {  # $1 = port
  local port=$1 ver
  ver="$(pg_clusters | awk -v p="$port" '$3==p {print $1; exit}')"
  echo
  echo " The databases of $NAME were kept$([[ -n "$ver" ]] && echo " (PostgreSQL $ver, port $port)")."
  echo " To delete them yourself, when you are sure you no longer need them:"
  echo "   1) List them:"
  echo "        sudo -u postgres psql -p $port -c \"SELECT datname FROM pg_database d JOIN pg_roles r ON r.oid = d.datdba WHERE r.rolname = '$DB_USER'\""
  echo "   2) Delete each one:"
  echo "        sudo -u postgres dropdb -p $port <database>"
  echo "   3) Delete the database user:"
  echo "        sudo -u postgres dropuser -p $port $DB_USER"
  if [[ -n "$ver" ]]; then
    echo "   4) Only if no other Odoo uses PostgreSQL $ver (check with: pg_lsclusters), remove it:"
    echo "        sudo pg_dropcluster --stop $ver $(pg_clusters | awk -v p="$port" '$3==p {print $2; exit}')"
    echo "        sudo apt purge postgresql-$ver"
  fi
  echo
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
main() {
  validate_and_derive

  if [[ $ADD_DOMAIN -eq 1 ]]; then
    add_domain
    exit 0
  fi

  if [[ $UNINSTALL -eq 1 ]]; then
    [[ $DRY_RUN -eq 0 ]] || die "--dry-run is not supported with --uninstall."
    uninstall
    exit 0
  fi
  [[ $PURGE -eq 0 ]] || die "--purge is only valid with --uninstall."

  if [[ "$ROLE" != "db" ]]; then
    choose_ports
    compute_workers
  fi
  [[ "$ROLE" == "app" ]] || choose_pg_cluster
  detect_pgdg_moved
  print_plan

  if [[ $DRY_RUN -eq 1 ]]; then
    info "Dry run: nothing was changed."
    exit 0
  fi
  confirm "Proceed with the installation?" || die "Cancelled."

  # Log everything from here on
  if [[ "$MODE" == "server" ]]; then
    INSTALL_LOG="/var/log/odoo-install-$NAME-$(date +%Y%m%d-%H%M%S).log"
    install -m 600 /dev/null "$INSTALL_LOG"
  else
    mkdir -p "$BASE"
    write_marker   # first, so a re-run after a failure recognises the folder
    INSTALL_LOG="$BASE/install-$(date +%Y%m%d-%H%M%S).log"
    install -m 600 /dev/null "$INSTALL_LOG"
  fi
  exec > >(tee -a "$INSTALL_LOG") 2>&1
  info "Logging to $INSTALL_LOG"

  preflight
  install_base_packages
  setup_postgres
  setup_db_role
  check_pg_move
  setup_db_network

  if [[ "$ROLE" != "db" ]]; then
    setup_system_user
    setup_data_dir
    get_source
    resolve_python
    setup_python
    setup_wkhtmltopdf
    setup_rtlcss
    fix_code_permissions
    write_config
    setup_service
    setup_nginx
  fi

  verify
  summary
}

main
