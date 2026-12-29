#!/usr/bin/env bash
#
# looma-installer.sh (Linux) — installs and runs Looma on ANY Linux PC or server,
# amd64 (x86_64) or arm64 (aarch64): Ubuntu, Debian, Raspberry Pi OS, Mint,
# Fedora, RHEL/CentOS/Rocky/Alma, openSUSE, Arch… The whole app runs in Docker,
# the same containers on every CPU (every image in docker-compose.yml is built
# from multi-arch bases, and Piper, torch and zvec ship builds for both CPUs).
#
# ODROID boards have their own, more specialised installer
# (deploy/odroid/looma-installer.sh); deploy/install.sh picks it on its own.
#
#   sudo ./looma-installer.sh                  # UNATTENDED install with the defaults
#   sudo ./looma-installer.sh install [flags]  # same; flags change the defaults
#   sudo ./looma-installer.sh up | down | status | verify
#   ./looma-installer.sh --help
#
# UNATTENDED: from the moment it runs it never asks anything. It needs root; run
# without sudo it re-runs itself through sudo (one password prompt, at most).
#
# The DISK is the installer, as for the ODROID and the Mac: the repo and the
# content sit side by side, and the script is run from there:
#     <disk>/Looma/deploy/linux/looma-installer.sh
#     <disk>/content/   <disk>/maps2018/
# When it finishes the machine is STANDALONE — remove the disk.
#
# Final layout (install root, default /opt/looma):
#     /opt/looma/Looma/      <- repo (docker-compose.yml, Dockerfiles, .env)
#     /opt/looma/content/    <- books, pdfs, images, epaath …
#     /opt/looma/maps2018/
# Looma starts at boot (looma.service + the containers' restart policy) on
#     http://localhost:48080/home
set -euo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"          # …/deploy/linux
SRC_REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"     # the Looma repo (on the disk when installing)
SRC_ROOT="$(cd "$SRC_REPO/.." && pwd)"          # disk root (content/ maps2018/ are siblings)
cd / 2>/dev/null || true                        # never sit in a directory that may vanish

# ---------------------------------------------------------------------------
# Defaults (flags override them)
# ---------------------------------------------------------------------------
WWW="${WWW:-/opt/looma}"                 # install root
REPO_DEST_NAME="Looma"
WITH_SEARCH="${WITH_SEARCH:-0}"          # semantic search + AI Assistant + exams (heavy)
REMOTE_OBS_HOST="${REMOTE_OBS_HOST:-}"   # data server for traces/logs; empty = none
BOX_NAME="${BOX_NAME:-}"
INSTALL_SHORTCUT="${INSTALL_SHORTCUT:-1}"
INSTALL_KIOSK="${INSTALL_KIOSK:-0}"      # open Looma fullscreen at desktop login
OFFLINE_DIR="${LOOMA_BUNDLE_DIR:-$SCRIPT_DIR}/offline"   # offline/looma-images-<arch>.tar
APP_PORT=48080
UNIT=/etc/systemd/system/looma.service

ARCH=""            # amd64 | arm64
MONGO_IMAGE=""     # build arg of mongo-dump/Dockerfile
OFFLINE=0

log()  { printf '\n\033[1;36m[looma]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }
trap 'rc=$?; printf "\n\033[1;31m[error]\033[0m aborted: the command below failed (exit %s), line %s\n    %s\n" "$rc" "$LINENO" "$BASH_COMMAND" >&2' ERR

usage() {
  cat <<EOF
Looma Linux installer (Docker; amd64 + arm64; any distribution).

  sudo $0                        install UNATTENDED with the defaults
  sudo $0 install [flags]        same; flags change the defaults
  sudo $0 up [--build]           start Looma (what looma.service runs at boot)
  sudo $0 down                   stop Looma
  sudo $0 status                 show the containers
  sudo $0 verify                 check that the app answers and has its data
  sudo $0 build-bundle [--search] build the OFFLINE images for THIS CPU into
                                 deploy/linux/offline/looma-images-<arch>.tar — run
                                 on a machine WITH internet; an install that finds
                                 the file next to it uses no internet for Looma
  $0 --help

Install flags (all optional):
  --www DIR             install root (default /opt/looma)
  --search              also install the semantic stack (semantic search, AI
                        Assistant, exams). Heavy: ~6 GB more, 8 GB RAM advised.
  --no-search           (default) leave it out — the app hides those features
  --remote-obs HOST     send traces/logs to the Looma data server at HOST
  --box-name NAME       name of this machine in the observability data
  --kiosk               open Looma fullscreen when the desktop user logs in
  --no-shortcut         do not put a "Looma" launcher on the desktop
  --bundle-dir DIR      where offline/looma-images-<arch>.tar is (offline install)
EOF
}

# ---------------------------------------------------------------------------
# Machine facts
# ---------------------------------------------------------------------------
detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64)  ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    *) die "unsupported CPU: $(uname -m). Looma runs on amd64 (x86_64) and arm64 (aarch64).
  32-bit ARM (armv7, e.g. Raspberry Pi OS 32-bit) has no torch/MongoDB builds —
  install the 64-bit OS." ;;
  esac
  [ "$(getconf LONG_BIT 2>/dev/null || echo 64)" = 64 ] || die "this is a 32-bit userland on a 64-bit CPU — install the 64-bit OS"
  # MongoDB 5.0 needs ARMv8.2-A on arm64 and dies with "Illegal instruction" on
  # older cores (Cortex-A53/A72/A73: Raspberry Pi 4, ODROID-N2). asimdhp is the
  # ARMv8.2 marker in /proc/cpuinfo. 4.4 is enough for Looma (it needs 4.2+).
  MONGO_IMAGE="mongo:5.0.27-focal"
  if [ "$ARCH" = arm64 ] && ! grep -qw asimdhp /proc/cpuinfo 2>/dev/null; then
    MONGO_IMAGE="mongo:4.4.29-focal"
  fi
}

have_network() {
  curl -fsS --max-time 8 -o /dev/null https://download.docker.com/ 2>/dev/null \
    || curl -fsS --max-time 8 -o /dev/null https://github.com/ 2>/dev/null
}

pkg_install() {  # best effort, whatever package manager this distro has
  if   command -v apt-get >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get update -qq || true
                                                DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
  elif command -v dnf     >/dev/null 2>&1; then dnf install -y -q "$@"
  elif command -v yum     >/dev/null 2>&1; then yum install -y -q "$@"
  elif command -v zypper  >/dev/null 2>&1; then zypper --non-interactive install "$@"
  elif command -v pacman  >/dev/null 2>&1; then pacman -Sy --noconfirm --needed "$@"
  elif command -v apk     >/dev/null 2>&1; then apk add --no-cache "$@"
  else return 1; fi
}

ensure_tools() {
  local missing=()
  command -v curl  >/dev/null 2>&1 || missing+=(curl)
  command -v rsync >/dev/null 2>&1 || missing+=(rsync)
  [ ${#missing[@]} -eq 0 ] && return 0
  log "installing ${missing[*]}"
  pkg_install "${missing[@]}" || die "could not install ${missing[*]} — install them and re-run"
}

# ---------------------------------------------------------------------------
# Docker Engine + compose v2
# ---------------------------------------------------------------------------
docker_up() { docker info >/dev/null 2>&1; }

start_docker() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl enable --now docker >/dev/null 2>&1 || systemctl start docker || true
  else
    service docker start >/dev/null 2>&1 || (dockerd >/var/log/dockerd.log 2>&1 &) || true
  fi
  local i; for i in $(seq 1 60); do docker_up && return 0; sleep 2; done
  return 1
}

install_compose_plugin() {  # compose v2 as a CLI plugin, from GitHub, for this CPU
  local a; [ "$ARCH" = amd64 ] && a=x86_64 || a=aarch64
  local d=/usr/local/lib/docker/cli-plugins
  mkdir -p "$d"
  curl -fsSL --retry 3 "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$a" -o "$d/docker-compose"
  chmod +x "$d/docker-compose"
}

ensure_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    [ "$OFFLINE" = 1 ] && die "Docker is not installed and this machine has no internet.
  Install Docker Engine once (https://docs.docker.com/engine/install/) and re-run."
    log "installing Docker Engine ($ARCH)"
    local id=""; [ -f /etc/os-release ] && id="$(. /etc/os-release; echo "${ID:-} ${ID_LIKE:-}")"
    case " $id " in
      *" arch "*|*" manjaro "*)        pkg_install docker docker-compose ;;
      *" opensuse"*|*" suse "*|*" sles "*) pkg_install docker docker-compose ;;
      *" alpine "*)                    pkg_install docker docker-cli-compose ;;
      *)  # Debian/Ubuntu/Raspbian/Mint/Fedora/RHEL/CentOS/Rocky/Alma: Docker's own script
          curl -fsSL --retry 3 https://get.docker.com -o /tmp/get-docker.sh
          sh /tmp/get-docker.sh || pkg_install docker.io || pkg_install docker || die "Docker did not install (see above)"
          rm -f /tmp/get-docker.sh ;;
    esac
  fi
  start_docker || die "the Docker daemon did not start — see: journalctl -u docker"
  if ! docker compose version >/dev/null 2>&1; then
    [ "$OFFLINE" = 1 ] && die "docker compose v2 is missing and there is no internet to fetch it"
    log "installing the docker compose v2 plugin"
    pkg_install docker-compose-plugin >/dev/null 2>&1 || true
    docker compose version >/dev/null 2>&1 || install_compose_plugin
    docker compose version >/dev/null 2>&1 || die "docker compose v2 could not be installed"
  fi
  # The desktop user may run docker without sudo (takes effect at next login).
  local u="${SUDO_USER:-}"
  [ -n "$u" ] && [ "$u" != root ] && { getent group docker >/dev/null || groupadd docker; usermod -aG docker "$u" || true; }
}

# ---------------------------------------------------------------------------
# Files
# ---------------------------------------------------------------------------
copy_files() {
  local dest="$WWW/$REPO_DEST_NAME"
  mkdir -p "$WWW"
  [ "$SRC_REPO" != "$dest" ] || die "this is the installed copy ($dest) — run the installer from the disk/checkout"
  log "copying the Looma code -> $dest"
  rsync -a --delete \
    --exclude '.git/' --exclude '.venv/' --exclude '__pycache__/' --exclude 'node_modules/' \
    --exclude '.env' --exclude 'deploy/*/offline/' --exclude 'deploy/*/native-bundle/' \
    "$SRC_REPO/" "$dest/"
  local d
  for d in content maps2018; do
    if [ -d "$SRC_ROOT/$d" ]; then
      if [ "$(cd "$SRC_ROOT/$d" && pwd -P)" = "$(mkdir -p "$WWW/$d" && cd "$WWW/$d" && pwd -P)" ]; then continue; fi
      log "syncing $d -> $WWW/$d (in place; only what changed — the first copy is large)"
      rsync -a --size-only "$SRC_ROOT/$d/" "$WWW/$d/"
    else
      mkdir -p "$WWW/$d"
      warn "no $d/ next to the repo ($SRC_ROOT/$d) — Looma installs without it (no books/media until it is copied to $WWW/$d)"
    fi
  done
  chmod -R a+rX "$WWW/content" "$WWW/maps2018" 2>/dev/null || true
}

epaath_dir() {
  if [ -f "$WWW/ePaath/index.html" ]; then echo "$WWW/ePaath"
  elif [ -d "$WWW/content/epaath" ]; then echo "$WWW/content/epaath"
  else mkdir -p "$WWW/content/epaath"; echo "$WWW/content/epaath"; fi
}

# docker compose reads .env from the project directory on its own, so `up` (here,
# at boot, or by hand: cd /opt/looma/Looma && docker compose up -d) always gets
# the same settings — profiles included (COMPOSE_PROFILES).
write_env() {
  local f="$WWW/$REPO_DEST_NAME/.env" obs_disabled=1 otel="http://looma-otel-collector:4318" profiles=""
  [ -n "$REMOTE_OBS_HOST" ] && { obs_disabled=0; otel="http://$REMOTE_OBS_HOST:4318"; }
  [ "$WITH_SEARCH" = 1 ] && profiles="search,ai"
  cat > "$f" <<EOF
# Written by deploy/linux/looma-installer.sh — read by docker compose.
COMPOSE_PROJECT_NAME=looma
COMPOSE_PROFILES=$profiles
LOOMA_CONTENT_DIR=$WWW/content
LOOMA_MAPS_DIR=$WWW/maps2018
LOOMA_EPAATH_DIR=$(epaath_dir)
LOOMA_MONGO_IMAGE=$MONGO_IMAGE
LOOMA_SEMANTIC=$WITH_SEARCH
LOOMA_ZVEC=$WITH_SEARCH
LOOMA_AI=$WITH_SEARCH
LOOMA_OTEL_DISABLED=$obs_disabled
LOOMA_OTEL_ENDPOINT=$otel
LOOMA_BOX_NAME=${BOX_NAME:-$(hostname)}
LOOMA_ARCH=$ARCH
EOF
  log "settings -> $f"
}

# ---------------------------------------------------------------------------
# Start / boot
# ---------------------------------------------------------------------------
compose() { ( cd "$WWW/$REPO_DEST_NAME" && docker compose "$@" ); }

ensure_shared_objects() {  # external in docker-compose.yml, so compose will not create them
  docker network inspect loomanet >/dev/null 2>&1 || docker network create loomanet >/dev/null
  docker volume inspect looma_apache_logs >/dev/null 2>&1 || docker volume create looma_apache_logs >/dev/null
}

install_unit() {
  command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] || {
    warn "no systemd — Looma still comes back after a reboot through the containers' restart policy"
    return 0; }
  cat > "$UNIT" <<EOF
[Unit]
Description=Looma (Docker stack)
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash $WWW/$REPO_DEST_NAME/deploy/linux/looma-installer.sh up
ExecStop=/bin/bash $WWW/$REPO_DEST_NAME/deploy/linux/looma-installer.sh down
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable looma.service >/dev/null 2>&1
}

desktop_user_home() {
  local u="${SUDO_USER:-}"
  [ -n "$u" ] && [ "$u" != root ] || return 1
  getent passwd "$u" | cut -d: -f6
}

install_shortcuts() {
  local home u; home="$(desktop_user_home)" || return 0
  u="$SUDO_USER"
  local url="http://localhost:$APP_PORT/home" entry
  entry="[Desktop Entry]
Type=Application
Name=Looma
Comment=Open Looma
Exec=xdg-open $url
Icon=$WWW/$REPO_DEST_NAME/images/LoomaLogo_small.png
Terminal=false
Categories=Education;"
  if [ "$INSTALL_SHORTCUT" = 1 ]; then
    mkdir -p "$home/.local/share/applications"
    printf '%s\n' "$entry" > "$home/.local/share/applications/looma.desktop"
    if [ -d "$home/Desktop" ]; then
      printf '%s\n' "$entry" > "$home/Desktop/looma.desktop"; chmod +x "$home/Desktop/looma.desktop"
    fi
  fi
  if [ "$INSTALL_KIOSK" = 1 ]; then
    local b=""
    for b in chromium chromium-browser google-chrome google-chrome-stable firefox; do command -v "$b" >/dev/null 2>&1 && break; b=""; done
    if [ -n "$b" ]; then
      mkdir -p "$home/.config/autostart"
      printf '[Desktop Entry]\nType=Application\nName=Looma kiosk\nExec=sh -c "sleep 20; %s --kiosk %s"\nX-GNOME-Autostart-enabled=true\n' \
        "$b" "$url" > "$home/.config/autostart/looma-kiosk.desktop"
    else
      warn "--kiosk: no Chromium/Chrome/Firefox found — kiosk autostart skipped"
    fi
  fi
  chown -R "$u": "$home/.local/share/applications" "$home/.config/autostart" 2>/dev/null || true
  [ -f "$home/Desktop/looma.desktop" ] && chown "$u": "$home/Desktop/looma.desktop" || true
}

# ---------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------
V_FAIL=0
ok()   { printf '  \033[1;32m[ ok ]\033[0m  %s\n' "$*"; }
bad()  { V_FAIL=$((V_FAIL+1)); printf '  \033[1;31m[FAIL]\033[0m  %s\n' "$*"; }

verify() {
  log "verifying"
  local i code=000
  for i in $(seq 1 90); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
            -b 'source=looma;theme=looma' "http://127.0.0.1:$APP_PORT/home" 2>/dev/null || true)"
    [ "$code" = 200 ] && break; sleep 4
  done
  [ "$code" = 200 ] && ok "the app answers on http://localhost:$APP_PORT/home" || bad "the app does not answer on :$APP_PORT (HTTP $code) — docker logs looma-web"
  local c
  for c in looma-web looma-db; do
    docker ps --format '{{.Names}}' | grep -qx "$c" && ok "container $c is running" || bad "container $c is not running — docker logs $c"
  done
  local n=""
  for i in $(seq 1 30); do
    n="$(docker exec looma-db sh -c 'mongosh --quiet --eval "db.getSiblingDB(\"looma\").activities.countDocuments({})" 2>/dev/null || mongo --quiet --eval "db.getSiblingDB(\"looma\").activities.count()" 2>/dev/null' | tr -dc '0-9' || true)"
    [ -n "$n" ] && [ "$n" -gt 0 ] && break; sleep 5
  done
  [ -n "$n" ] && [ "$n" -gt 0 ] && ok "database restored ($n activities, $MONGO_IMAGE)" || bad "the database is empty or unreachable — docker logs looma-db"
  [ -n "$(ls -A "$WWW/content" 2>/dev/null)" ] && ok "content present in $WWW/content" || printf '  \033[1;33m[warn]\033[0m  %s\n' "no content in $WWW/content"
  if [ "$WITH_SEARCH" = 1 ]; then
    curl -fsS --max-time 10 http://127.0.0.1:46333/health >/dev/null 2>&1 && ok "search service answers" || bad "search service not answering — docker logs looma-search"
  fi
  [ "$V_FAIL" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------
need_root() {
  [ "$(id -u)" -eq 0 ] && return 0
  command -v sudo >/dev/null 2>&1 || die "run as root"
  exec sudo -E bash "$SCRIPT_PATH" "$@"
}

load_installed_env() {  # for up/down/status/verify run from the installed copy
  local f="$SRC_REPO/.env"
  [ -f "$f" ] || f="$WWW/$REPO_DEST_NAME/.env"
  [ -f "$f" ] || return 0
  WWW="$(cd "$(dirname "$f")/.." && pwd)"
  WITH_SEARCH="$(sed -n 's/^LOOMA_SEMANTIC=//p' "$f")"; WITH_SEARCH="${WITH_SEARCH:-0}"
  MONGO_IMAGE="$(sed -n 's/^LOOMA_MONGO_IMAGE=//p' "$f")"
}

cmd_up() {
  set +e; trap - ERR
  load_installed_env
  docker_up || start_docker || { echo "[looma-up] ERROR: Docker is not running" >&2; exit 1; }
  ensure_shared_objects
  local build=(); [ "${1:-}" = "--build" ] && build=(--build)
  compose up -d ${build[@]+"${build[@]}"} || { echo "[looma-up] ERROR: the stack failed to start" >&2; exit 1; }
}

cmd_build_bundle() {
  local profiles=()
  while [ $# -gt 0 ]; do case "$1" in
    --search) profiles=(--profile search --profile ai); shift;;
    --bundle-dir) OFFLINE_DIR="$2/offline"; shift 2;;
    *) die "unknown option for build-bundle: $1";;
  esac; done
  detect_arch
  ensure_tools; ensure_docker
  # 4.4 in a bundle for arm64: it runs on every arm64 CPU, ARMv8.0 included.
  [ "$ARCH" = arm64 ] && MONGO_IMAGE="mongo:4.4.29-focal"
  log "building the images for $ARCH (mongo: $MONGO_IMAGE)"
  ( cd "$SRC_REPO" && LOOMA_MONGO_IMAGE="$MONGO_IMAGE" docker compose ${profiles[@]+"${profiles[@]}"} build )
  local imgs=(loomaweb:latest loomadb:latest) i
  for i in loomasearch:latest looma-ai:latest; do docker image inspect "$i" >/dev/null 2>&1 && imgs+=("$i"); done
  mkdir -p "$OFFLINE_DIR"
  log "saving ${imgs[*]} -> $OFFLINE_DIR/looma-images-$ARCH.tar (large; be patient)"
  docker save "${imgs[@]}" -o "$OFFLINE_DIR/looma-images-$ARCH.tar"
  log "done. Carry deploy/linux/offline/ on the install disk; Docker itself must already be installed on an offline target."
}

cmd_install() {
  while [ $# -gt 0 ]; do case "$1" in
    --www) WWW="$2"; shift 2;;
    --search) WITH_SEARCH=1; shift;;
    --no-search) WITH_SEARCH=0; shift;;
    --remote-obs) REMOTE_OBS_HOST="$2"; shift 2;;
    --no-observability) REMOTE_OBS_HOST=""; shift;;
    --box-name) BOX_NAME="$2"; shift 2;;
    --kiosk) INSTALL_KIOSK=1; shift;;
    --no-kiosk) INSTALL_KIOSK=0; shift;;
    --no-shortcut) INSTALL_SHORTCUT=0; shift;;
    --bundle-dir) OFFLINE_DIR="$2/offline"; shift 2;;
    -h|--help) usage; exit 0;;
    *) die "unknown option: $1 (see --help)";;
  esac; done

  [ "$(uname -s)" = Linux ] || die "this is the Linux installer — run deploy/install.sh (it picks the right one)"
  [ -f "$SRC_REPO/docker-compose.yml" ] || die "no docker-compose.yml in $SRC_REPO — is this the Looma repo?"
  detect_arch
  local bundle="$OFFLINE_DIR/looma-images-$ARCH.tar"
  if [ -f "$bundle" ]; then OFFLINE=1
  elif ! have_network; then
    die "no internet and no offline image bundle ($bundle) — nothing was changed."
  fi
  log "Looma install — $(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Linux}"), $ARCH, root=$WWW, search=$WITH_SEARCH, mongo=$MONGO_IMAGE, source=$([ "$OFFLINE" = 1 ] && echo "disk bundle" || echo internet)"
  ensure_tools
  ensure_docker
  copy_files
  write_env
  ensure_shared_objects
  install_unit
  if [ "$OFFLINE" = 1 ]; then
    log "loading the container images from $bundle (large — be patient)"
    docker load -i "$bundle"
    compose up -d --pull never
  else
    log "building and starting Looma (the first build downloads several GB — it takes a while)"
    compose up -d --build
  fi
  if [ "$WITH_SEARCH" = 1 ]; then
    local i
    for i in $(seq 1 60); do curl -fsS http://127.0.0.1:46333/health >/dev/null 2>&1 && break; sleep 5; done
    curl -fsS http://127.0.0.1:46333/health 2>/dev/null | grep -qE '"doc_count":[[:space:]]*[1-9]' \
      || { log "starting the first search-index build (runs in the background)"; curl -fsS -X POST --max-time 60 http://127.0.0.1:46333/rebuild >/dev/null 2>&1 || true; }
  fi
  install_shortcuts
  if verify; then
    log "DONE — Looma is installed and starts on its own at every boot."
  else
    warn "installed, but some checks failed (above)."
  fi
  cat <<EOF

  Open:    http://localhost:$APP_PORT/home        (from the network: http://$(hostname -I 2>/dev/null | awk '{print $1}'):$APP_PORT/home)
  Manage:  sudo $WWW/$REPO_DEST_NAME/deploy/linux/looma-installer.sh up | down | status | verify
EOF
  [ "$V_FAIL" -eq 0 ] || exit 1
}

main() {
  local cmd="${1:-install}"; [ $# -gt 0 ] && shift
  case "$cmd" in -h|--help) usage; exit 0;; esac
  need_root "$cmd" "$@"
  case "$cmd" in
    install) cmd_install "$@" ;;
    up)      cmd_up "$@" ;;
    down)    load_installed_env; compose down ;;
    status)  load_installed_env; compose ps ;;
    verify)  detect_arch; load_installed_env; verify || exit 1 ;;
    build-bundle) cmd_build_bundle "$@" ;;
    -*)      cmd_install "$cmd" "$@" ;;
    *)       die "unknown command: $cmd (see --help)" ;;
  esac
}
main "$@"
