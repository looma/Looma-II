#!/usr/bin/env bash
#
# looma-installer.sh (macOS) — THE single script that installs and runs Looma on
# a Mac. Same idea as deploy/odroid/looma-installer.sh, translated to macOS:
# one file holds the interactive form, the native install (Homebrew Apache/PHP/
# MongoDB + Piper on the host), the Docker install (Docker Desktop), the offline
# install, the start/stop used at login, the post-install checks and the
# offline-bundle builders. There is nothing else to copy or call.
#
#        ./looma-installer.sh                 # UNATTENDED install with the defaults
#        ./looma-installer.sh install [flags] # unattended install, flags change defaults
#        ./looma-installer.sh install --form  # interactive form (navigate + choose)
#        ./looma-installer.sh up [--build]    # start Looma        (used at login)
#        ./looma-installer.sh down [--volumes]# stop Looma
#        ./looma-installer.sh status          # what is running
#        ./looma-installer.sh verify          # does this Mac actually work?
#        ./looma-installer.sh build-bundle native|docker|all
#                                             # build the OFFLINE payload — run on a
#                                             # Mac WITH internet, same CPU (arm64/x86_64)
#        ./looma-installer.sh --help
#
# Run it as the DESKTOP USER, NOT with sudo: Homebrew refuses to run as root.
# The script asks for your password once and uses sudo only for the few steps
# that need it (creating /usr/local/var/www, energy settings).
#
# The DISK is the installer: run it from the disk. When it finishes the Mac is
# STANDALONE — eject the disk and reuse it on the next Mac.
#
#     /Volumes/<DISK>/Looma/Looma/deploy/macos/looma-installer.sh
#
# Final layout on the Mac (install root, default /usr/local/var/www — the same
# DocumentRoot parent the Looma code and the developer Macs already use):
#     /usr/local/var/www/Looma/        <- repo
#     /usr/local/var/www/content/      <- books, pdfs, images, epaath …
#     /usr/local/var/www/maps2018/  /ePaath/  /piper/  /voices/
#     /usr/local/var/looma/            <- state: env file, venv, HF cache, AI data,
#                                         LLM model, logs, helper scripts
#
# Everything that differs from the ODROID is a property of macOS, not a change of
# logic: launchd instead of systemd, Homebrew instead of apt, no swapfile (macOS
# manages swap itself), no CPU-frequency cap (no brownouts to guard against) —
# replaced by "never sleep" energy settings, which is what a kiosk Mac needs.
#
# Written for the bash 3.2 that ships with macOS: no associative arrays, no
# ${x,,}, and every possibly-empty array is expanded as ${a[@]+"${a[@]}"} (bash
# 3.2 treats "${a[@]}" of an empty array as unbound under `set -u`).
set -euo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"          # …/deploy/macos
SRC_REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"     # the Looma repo (on the disk when installing)
SRC_ROOT="$(cd "$SRC_REPO/.." && pwd)"          # disk root (content/ maps2018/ … are siblings)
REPO_NAME="$(basename "$SRC_REPO")"
OBS_DIR="$SRC_REPO/observability"

# Step off the caller's working directory (see the ODROID installer: a USB disk
# whose mount goes stale leaves the shell in a directory getcwd() cannot read,
# and rsync then refuses to start). Every path below is absolute.
cd / 2>/dev/null || true

# Offline payload directories (data only — produced by `build-bundle`). Next to
# this script by default, i.e. ON THE DISK; --bundle-dir puts them anywhere else.
BUNDLE_ROOT="${LOOMA_BUNDLE_DIR:-$SCRIPT_DIR}"
OFFLINE_DIR=""                                  # offline/: Docker.dmg + images/looma-images.tar
NATIVE_BUNDLE=""                                # native-bundle/: brew-cache/ wheels/ piper/ hf/ …
set_bundle_paths() {
  OFFLINE_DIR="$BUNDLE_ROOT/offline"
  NATIVE_BUNDLE="$BUNDLE_ROOT/native-bundle"
}
set_bundle_paths

# ---------------------------------------------------------------------------
# Options (defaults; overridden by the form or by flags)
# ---------------------------------------------------------------------------
# native = Homebrew Apache/PHP/MongoDB on the Mac. Piper TTS and — if chosen — the
# semantic stack run on the Mac too by default; SIDECARS=docker / PIPER_MODE=docker
# put either of them in Docker Desktop instead (same two choices as the ODROID,
# opposite default: a Mac has a Python that can build torch, and no VM is faster).
DEPLOY="${DEPLOY:-native}"                 # native | docker
SIDECARS="${SIDECARS:-host}"               # native only: where the zvec stack runs — host | docker
PIPER_MODE="${PIPER_MODE:-host}"           # native only: Piper TTS — host | docker
WITH_CONTENT="${WITH_CONTENT:-1}"          # 0 = do not copy content/ even if the disk has it
HAVE_CONTENT=0                             # set by settle_content
OFFLINE="${OFFLINE:-}"                     # ""=auto-detect, 1=disk bundle, 0=internet
OFFLINE_EXPLICIT=0
WWW="${WWW:-/usr/local/var/www}"           # install root ON THE MAC
STATE_DIR="${LOOMA_STATE_DIR:-/usr/local/var/looma}"
ENV_FILE="$STATE_DIR/looma-macos.env"
TARGET_USER="$(id -un)"                    # the desktop user = whoever runs this
LA_DIR="$HOME/Library/LaunchAgents"
# The semantic stack (semantic search + AI Assistant + exams). OFF by default,
# exactly as on the ODROID: it is the heaviest part of Looma.
WITH_SEARCH="${WITH_SEARCH:-0}"
WITH_AI="${WITH_AI:-0}"                    # derived from WITH_SEARCH; demoted on failure
WITH_MIMIC="${WITH_MIMIC:-1}"
INSTALL_KIOSK="${INSTALL_KIOSK:-1}"
KIOSK_URL="${KIOSK_URL:-}"                 # empty = derive from DEPLOY (native :80, docker :48080)
NO_SLEEP="${NO_SLEEP:-1}"                  # pmset: never sleep, restart after power loss
# Observability: agents only, shipping to the data server — auto-detected, see
# settle_observability(). --remote-obs / --no-observability override it.
WITH_AGENTS="${WITH_AGENTS:-0}"
OBS_EXPLICIT=0
LOOMA_DATA_SERVER_DEFAULT="192.168.1.115"
REMOTE_OBS_HOST="${REMOTE_OBS_HOST:-}"
BOX_NAME="${BOX_NAME:-}"
LOOMA_OTEL_ENDPOINT="${LOOMA_OTEL_ENDPOINT:-http://looma-otel-collector:4318}"
LOOMA_OPENSEARCH_URL="${LOOMA_OPENSEARCH_URL:-http://looma-opensearch:9200}"
LOOMA_VECTOR_SERVER="${LOOMA_VECTOR_SERVER:-looma-vector:6000}"

# Homebrew formulae. MongoDB 7.0 runs on every Mac Looma targets (Apple Silicon
# and Intel) — the ARMv8.2 problem that pins the ODROID to 4.4 does not exist here.
MONGO_FORMULA="${MONGO_FORMULA:-mongodb-community@7.0}"
PY_FORMULA="${PY_FORMULA:-python@3.11}"    # = the looma-ai Docker image's Python
PHP_FORMULA="${PHP_FORMULA:-php}"
# vendorPHP8/ ships mongodb/mongodb 2.1, which requires ext-mongodb ^2.1.
MONGODB_EXT_VERSION="${MONGODB_EXT_VERSION:-2.1.1}"
MONGO_MIN_VERNUM=402                       # pymongo 4 needs MongoDB >= 4.2

# Piper: the C++ binary (it has to support --json-input, which piper_server.py's
# warm workers use). rhasspy/piper's last release is the one with macOS builds.
PIPER_MAC_VERSION="${PIPER_MAC_VERSION:-2023.11.14-2}"
PIPER_VOICES="${PIPER_VOICES:-ne/ne_NP/google/x_low/ne_NP-google-x_low en/en_US/amy/low/en_US-amy-low}"
PIPER_EXTRA_VOICES="${PIPER_EXTRA_VOICES:-en/en_US/ryan/low/en_US-ryan-low en/en_US/lessac/low/en_US-lessac-low en/en_GB/alan/low/en_GB-alan-low ne/ne_NP/google/medium/ne_NP-google-medium}"
PIPER_VOICES_BASE="${PIPER_VOICES_BASE:-https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0}"
# Mimic (optional, English only).
MIMIC_VERSION="${MIMIC_VERSION:-1.3.0.1}"
MIMIC_VOICES="${MIMIC_VOICES:-cmu_us_aup cmu_us_axb cmu_us_awb cmu_us_bdl cmu_us_ljm cmu_us_slt}"
MIMIC_SRC_URL="https://github.com/MycroftAI/mimic1/archive/refs/tags/${MIMIC_VERSION}.tar.gz"
MIMIC_VOICE_URL="https://github.com/MycroftAI/mimic1/raw/${MIMIC_VERSION}/voices"
# Local LLM for the AI Assistant (same model as the ODROID; llama.cpp from Homebrew).
LLM_MODEL_FILE="${LLM_MODEL_FILE:-qwen2.5-0.5b-instruct-q4_0.gguf}"
LLM_MODEL_URL="${LLM_MODEL_URL:-https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_0.gguf}"
CONTENT_MIN_GB="${CONTENT_MIN_GB:-5}"

# launchd labels (user LaunchAgents: they start when the desktop user logs in —
# a kiosk Mac logs in automatically, see README-MACOS.md).
L_PIPER=com.looma.piper
L_AI=com.looma.ai
L_LLM=com.looma.llm
L_KIOSK=com.looma.kiosk
L_STACK=com.looma.stack                    # docker deployment: runs `up` at login

BREW=""                                    # set by ensure_brew / find_brew
BREW_PREFIX=""
RSYNC="rsync"                              # Homebrew's rsync 3 once installed

log()  { printf '\n\033[1;36m[looma]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }
onoff(){ [ "$1" = "1" ] && echo on || echo off; }
yesno(){ [ "$1" = "1" ] && echo yes || echo no; }
sed_i(){ sed -i '' "$@"; }                 # BSD sed

trap 'rc=$?; printf "\n\033[1;31m[error]\033[0m aborted: the command below failed (exit %s), at line %s of %s\n    %s\n" \
        "$rc" "$LINENO" "$(basename "$SCRIPT_PATH")" "$BASH_COMMAND" >&2' ERR

mkdirs() {  # mkdir -p that explains a read-only disk instead of failing silently
  local d mp
  for d in "$@"; do
    mkdir -p "$d" 2>/dev/null && continue
    mp="$(df -P "$d" 2>/dev/null | awk 'NR==2{print $6}' || true)"
    die "cannot create $d — that filesystem is read-only (or full).
  A disk formatted NTFS is ALWAYS read-only on macOS, and an ext4 disk (the ODROID
  kind) cannot be read at all. Use an exFAT or APFS disk, or keep the bundle
  elsewhere:
      $SCRIPT_PATH build-bundle native --bundle-dir \$HOME/looma-bundle
  and install with the same --bundle-dir.  (mount point: ${mp:-?})"
  done
}

xml_esc() {  # escape for a plist <string>. sed, not ${s//&/…}: bash 3.2 and 5.2
             # disagree on what & and \& mean in a substitution's replacement.
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

has_files() { [ -d "$1" ] && [ -n "$(ls -A "$1" 2>/dev/null || true)" ]; }
NO_CHAPTERS_MSG="no content/chapters on this Mac — search covers the database only; re-run the installer once content/ is there"
file_size() { stat -f%z "$1" 2>/dev/null || echo 0; }

# ---------------------------------------------------------------------------
# Homebrew
# ---------------------------------------------------------------------------
find_brew() {
  local b
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew "$(command -v brew 2>/dev/null || true)"; do
    [ -n "$b" ] && [ -x "$b" ] && { BREW="$b"; break; }
  done
  [ -n "$BREW" ] || return 1
  eval "$("$BREW" shellenv)"
  BREW_PREFIX="$("$BREW" --prefix)"
  [ -x "$BREW_PREFIX/bin/rsync" ] && RSYNC="$BREW_PREFIX/bin/rsync"
  # Never let an install wander off and update every formula on the Mac, and
  # never phone home with analytics from a school.
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_INSTALL_CLEANUP=1
  export HOMEBREW_NO_ENV_HINTS=1
  return 0
}

ensure_brew() {
  find_brew && return 0
  [ "$OFFLINE" = "1" ] && die "Homebrew is not installed, and it cannot be installed offline.
  Install it once with internet (https://brew.sh), then re-run this installer offline."
  log "installing Homebrew (it asks for your password once)"
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
    || die "the Homebrew installer failed (see above)"
  find_brew || die "Homebrew installed, but no brew binary was found"
}

# Offline: brew installs from the bottles and the formula API cache the bundle
# carries. Copied to a writable place first — the disk is often read-only.
use_bundled_brew_cache() {
  [ "$OFFLINE" = "1" ] && [ -d "$NATIVE_BUNDLE/brew-cache" ] || return 0
  log "using the Homebrew bottles from the bundle (no internet)"
  mkdirs "$STATE_DIR/brew-cache"
  "$RSYNC" -a "$NATIVE_BUNDLE/brew-cache/" "$STATE_DIR/brew-cache/"
  export HOMEBREW_CACHE="$STATE_DIR/brew-cache"
  export HOMEBREW_API_AUTO_UPDATE_SECS=315360000
  # The MongoDB tap is a git repository, not an API entry: bring it along too.
  if [ -d "$NATIVE_BUNDLE/taps/mongodb/homebrew-brew" ]; then
    local taps; taps="$("$BREW" --repository)/Library/Taps/mongodb"
    mkdir -p "$taps"
    [ -d "$taps/homebrew-brew" ] || cp -R "$NATIVE_BUNDLE/taps/mongodb/homebrew-brew" "$taps/"
  fi
}

brew_has() { "$BREW" list --versions "$1" >/dev/null 2>&1; }

brew_install() {  # formula… — installs what is missing, never upgrades what is there
  local f missing=()
  for f in "$@"; do brew_has "$f" || missing+=("$f"); done
  [ "${#missing[@]}" -gt 0 ] || return 0
  log "brew install ${missing[*]}"
  "$BREW" install "${missing[@]}"
}

# ---------------------------------------------------------------------------
# Small helpers shared with the ODROID logic
# ---------------------------------------------------------------------------
lookup_box_geo() {
  box_public_ip=""; box_geo_city=""; box_geo_country=""
  local geo_json=""
  [ "$OFFLINE" = "1" ] || geo_json="$(curl -fsS --max-time 5 http://ip-api.com/json/ 2>/dev/null || true)"
  case "$geo_json" in
    *'"status":"success"'*)
      box_public_ip="$(printf '%s' "$geo_json" | sed -n 's/.*"query":"\([^"]*\)".*/\1/p')"
      box_geo_city="$(printf '%s' "$geo_json" | sed -n 's/.*"city":"\([^"]*\)".*/\1/p' | tr -d "#&\\\\'\$\`")"
      box_geo_country="$(printf '%s' "$geo_json" | sed -n 's/.*"country":"\([^"]*\)".*/\1/p' | tr -d "#&\\\\'\$\`")"
      ;;
  esac
  case "$box_public_ip" in ''|*[!0-9.]*) box_public_ip="" ;; esac
  if [ -z "$box_public_ip" ] && [ -f "$ENV_FILE" ]; then
    box_public_ip="$(. "$ENV_FILE"; printf '%s' "${LOOMA_BOX_PUBLIC_IP:-}")"
    box_geo_city="$(. "$ENV_FILE"; printf '%s' "${LOOMA_BOX_GEO_CITY:-}")"
    box_geo_country="$(. "$ENV_FILE"; printf '%s' "${LOOMA_BOX_GEO_COUNTRY:-}")"
  fi
  return 0
}

box_lan_ip() {
  local ifc ip
  ifc="$(route -n get default 2>/dev/null | awk '/interface:/{print $2}' || true)"
  [ -n "$ifc" ] && ip="$(ipconfig getifaddr "$ifc" 2>/dev/null || true)"
  [ -n "${ip:-}" ] || ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
  echo "${ip:-unknown}"
}

kiosk_url() {
  if [ -n "$KIOSK_URL" ]; then echo "$KIOSK_URL"
  elif [ "$DEPLOY" = "native" ]; then echo "http://localhost/home"
  else echo "http://localhost:48080/home"; fi
}

usage() {
  cat <<EOF
Looma macOS installer — one script, all deployments. Run it as the desktop user
(NOT with sudo); it asks for your password when it needs it.

  $0                          install UNATTENDED with the defaults (recommended)
  $0 install [flags]          unattended install; flags change the defaults
  $0 install --form           interactive form instead (navigate + choose)
  $0 up [--build]             start Looma (what the login agent runs)
  $0 down [--volumes]         stop Looma (--volumes also WIPES the Docker data)
  $0 status                   show what is running
  $0 verify                   check that this Mac works: the app answers, the
                              content is there and reachable, and TTS really speaks
                              English + Nepali. Runs at the end of every install too.
  $0 build-bundle native|docker|all [--bundle-dir PATH]
                              build the offline payload — run on a Mac WITH
                              internet, same CPU (arm64 / x86_64) as the target
  $0 --help

Install flags (all optional; the install never stops to ask anything):
  --native | --docker     native (the default): Homebrew Apache/PHP/MongoDB, Piper
                          and the semantic stack on the Mac itself.
                          docker: the whole app in Docker Desktop.
  --search | --no-search  Install the semantic stack (semantic search + AI Assistant
                          + exams). OFF by default — it is the heaviest part.
  --sidecars host|docker  native only: where the semantic stack runs (default: host;
                          an Intel Mac always uses docker)
  --piper host|docker     native only: where Piper TTS runs (default: host)
  --no-content            Don't copy content/ (books, videos…) even if it is on the
                          disk. Without content/ on the disk this is automatic:
                          Looma installs and runs, and content can be added later.
  --offline | --online    Pin the install source. Normally detected: a usable
                          bundle on the disk is used, otherwise the internet.
  --www PATH              Install root (default: $WWW)
  --kiosk-url URL         URL the kiosk opens (default: native :80, docker :48080)
  --no-kiosk              Don't open Looma fullscreen at login
  --no-mimic              Don't install the optional Mimic TTS engine
  --no-energy             Leave the sleep/power settings alone (default: never
                          sleep, restart after a power cut)
  --remote-obs IP         Ship telemetry to the data server at IP (default
                          $LOOMA_DATA_SERVER_DEFAULT, used automatically when reachable)
  --no-observability      Never ship telemetry
  --box-name NAME         Name of this Mac in the observability data (default: hostname)
  --bundle-dir PATH       Where the offline bundle lives (default: next to this script)

State (env file, venv, models, logs) lives in \$LOOMA_STATE_DIR (default $STATE_DIR).
EOF
}

# ===========================================================================
# Embedded templates (@PLACEHOLDERS@ are substituted when written)
# ===========================================================================
tpl_apache_conf() {
# Homebrew Apache site. Same vhost as the ODROID's (keep the RewriteRule list in
# step with docker_httpd.conf and deploy/odroid/looma-installer.sh), with macOS
# paths. Included from httpd.conf by a marked block — httpd.conf itself is only
# touched for Listen 80 and the modules.
cat <<'EOF'
# Generated by deploy/macos/looma-installer.sh — re-generated on every install.
Define LOOMA_ROOT @LOOMA_ROOT@

# Homebrew's httpd runs as the logged-in user (a LaunchAgent), so these only
# matter if someone starts it as root — then it must still be able to read the
# files, which belong to that user.
User @USER@
Group staff

<VirtualHost *:80>
    ServerName looma
    DocumentRoot "${LOOMA_ROOT}/@REPO_NAME@"
    DirectoryIndex index.php index.html
    ErrorDocument 404 /looma-404.php

    SetEnv LOOMA_SEARCH_ENGINE zvec
    SetEnv LOOMA_SEARCH_URL http://127.0.0.1:8089/search_activities
    SetEnv LOOMA_SEARCH_URL_ZVEC http://127.0.0.1:8089/search_activities
    SetEnv LOOMA_SEARCH_URL_SEMANTIC http://127.0.0.1:8089/search_activities
    SetEnv LOOMA_AI_URL http://127.0.0.1:8089
    SetEnv LOOMA_PIPER_URL http://127.0.0.1:5002
    SetEnv LOOMA_MIMIC_BIN @STATE_DIR@/bin/mimic
    SetEnv LOOMA_MIMIC_VOICE_DIR @LOOMA_ROOT@/voices

    # Telemetry. Without an endpoint the PHP shim would resolve a Docker
    # hostname on every request — OTEL_DISABLED=1 makes it skip emission.
    SetEnv OTEL_DISABLED @OTEL_DISABLED@
    SetEnv OTEL_EXPORTER_OTLP_ENDPOINT @OTEL_ENDPOINT@
    SetEnv LOOMA_BOX_NAME "@BOX_NAME@"
    SetEnv LOOMA_BOX_PUBLIC_IP "@BOX_PUBLIC_IP@"
    SetEnv LOOMA_BOX_GEO_CITY "@BOX_GEO_CITY@"
    SetEnv LOOMA_BOX_GEO_COUNTRY "@BOX_GEO_COUNTRY@"

    # 0 = installed WITHOUT the semantic stack: includes/looma-features.php then
    # hides semantic search, the AI Assistant and exams. LOOMA_ZVEC is the legacy
    # name of the same switch.
    SetEnv LOOMA_SEMANTIC @LOOMA_ZVEC@
    SetEnv LOOMA_ZVEC @LOOMA_ZVEC@
    SetEnv LOOMA_AI @LOOMA_AI_ON@

    <Directory "${LOOMA_ROOT}/@REPO_NAME@">
        Options -Indexes +FollowSymLinks
        # As on the developer Macs: the rules live here, .htaccess is ignored.
        AllowOverride None
        Require all granted
        <IfModule mod_rewrite.c>
            RewriteEngine on
            RewriteRule ^home$        /looma-home.php [NC,L]
            RewriteRule ^library$     /looma-library.php [NC,L]
            RewriteRule ^search$      /looma-library-search.php [NC,L]
            RewriteRule ^chapters$    /looma-chapters.php [NC,L]
            RewriteRule ^activities$  /looma-activities.php [NC,L]
            RewriteRule ^dictionary$  /looma-dictionary.php [NC,L]
            RewriteRule ^video$       /looma-play-video.php [NC,L]
            RewriteRule ^image$       /looma-play-image.php [NC,L]
            RewriteRule ^pdf$         /looma-play-pdf.php [NC,L]
            RewriteRule ^text$        /looma-play-text.php [NC,L]
            RewriteRule ^html$        /looma-html.php [NC,L]
            RewriteRule ^epaath$      /looma-epaath.php [NC,L]
            RewriteRule ^wikipedia$   /looma-wikipedia.php [NC,L]
            RewriteRule ^lesson$      /looma-play-lesson.php [NC,L]
            RewriteRule ^game$        /looma-game.php [NC,L]
            RewriteRule ^games$       /looma-games.php [NC,L]
            RewriteRule ^game-list$   /looma-game-list.php [NC,L]
            RewriteRule ^histories$   /looma-histories.php [NC,L]
            RewriteRule ^history$     /looma-history.php [NC,L]
            RewriteRule ^calculator$  /looma-calculator.php [NC,L]
            RewriteRule ^audio$       /looma-play-audio.php [NC,L]
            RewriteRule ^web$         /looma-web.php [NC,L]
            RewriteRule ^info$        /looma-info.php [NC,L]
            RewriteRule ^settings$    /looma-settings.php [NC,L]
            RewriteRule ^book$        /looma-book.php [NC,L]
            RewriteRule ^slideshow$   /looma-play-slideshow.php [NC,L]
            RewriteRule ^map$         /looma-play-map.php [NC,L]
            RewriteRule ^maps$        /looma-maps.php [NC,L]
            RewriteRule ^paint$       /looma-paint.php [NC,L]
            RewriteRule ^clock$       /looma-clock.php [NC,L]
            RewriteRule ^activity$    /looma-log-viewer.php [NC,L]
        </IfModule>
    </Directory>

    Alias /content/  "${LOOMA_ROOT}/content/"
    Alias /content   "${LOOMA_ROOT}/content"
    <Directory "${LOOMA_ROOT}/content">
        Options -Indexes +FollowSymLinks
        Require all granted
    </Directory>

    Alias /maps2018/ "${LOOMA_ROOT}/maps2018/"
    Alias /maps2018  "${LOOMA_ROOT}/maps2018"
    <Directory "${LOOMA_ROOT}/maps2018">
        Options -Indexes +FollowSymLinks
        Require all granted
    </Directory>

    # ePaath 2019 + ePaath2022 live at ${LOOMA_ROOT}/ePaath, next to content/.
    Alias /ePaath/ "${LOOMA_ROOT}/ePaath/"
    Alias /ePaath  "${LOOMA_ROOT}/ePaath"
    <Directory "${LOOMA_ROOT}/ePaath">
        Options -Indexes +FollowSymLinks
        Require all granted
    </Directory>

    ErrorLog  "@LOG_DIR@/looma-error.log"
    CustomLog "@LOG_DIR@/looma-access.log" combined
</VirtualHost>
EOF
}

# A LaunchAgent plist.
#   write_agent LABEL KEEPALIVE WORKDIR  K=V … --  PROGRAM ARG …
# KEEPALIVE=1: launchd restarts it whenever it exits (the systemd Restart=always).
write_agent() {
  local label="$1" keep="$2" wd="$3"; shift 3
  local envs=() args=() a
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "${1:-}" = "--" ] && shift
  while [ $# -gt 0 ]; do args+=("$1"); shift; done
  mkdir -p "$LA_DIR" "$STATE_DIR/logs"
  {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><$([ "$keep" = 1 ] && echo true || echo false)/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>WorkingDirectory</key><string>$(xml_esc "$wd")</string>
  <key>StandardOutPath</key><string>$(xml_esc "$STATE_DIR/logs/$label.log")</string>
  <key>StandardErrorPath</key><string>$(xml_esc "$STATE_DIR/logs/$label.log")</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>$(xml_esc "$BREW_PREFIX/bin:$BREW_PREFIX/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")</string>
    <key>LANG</key><string>en_US.UTF-8</string>
EOF
    for a in ${envs[@]+"${envs[@]}"}; do
      printf '    <key>%s</key><string>%s</string>\n' "$(xml_esc "${a%%=*}")" "$(xml_esc "${a#*=}")"
    done
    printf '  </dict>\n  <key>ProgramArguments</key>\n  <array>\n'
    for a in ${args[@]+"${args[@]}"}; do
      printf '    <string>%s</string>\n' "$(xml_esc "$a")"
    done
    printf '  </array>\n</dict>\n</plist>\n'
  } > "$LA_DIR/$label.plist"
  plutil -lint "$LA_DIR/$label.plist" >/dev/null || die "generated an invalid plist: $LA_DIR/$label.plist"
}

agent_loaded() { launchctl print "gui/$UID/$1" >/dev/null 2>&1; }

load_agent() {  # (re)load a LaunchAgent so the new plist takes effect now
  local label="$1" plist="$LA_DIR/$1.plist" i
  [ -f "$plist" ] || return 1
  launchctl bootout "gui/$UID/$label" >/dev/null 2>&1 || true
  # bootout returns before the job is fully gone; bootstrap then fails with
  # "5: Input/output error". Retry for a few seconds.
  for i in 1 2 3 4 5 6 7 8 9 10; do
    launchctl bootstrap "gui/$UID" "$plist" >/dev/null 2>&1 && { launchctl enable "gui/$UID/$label" 2>/dev/null || true; return 0; }
    sleep 1
  done
  launchctl load -w "$plist" >/dev/null 2>&1 || { warn "launchd would not load $label"; return 1; }
}

remove_agent() {
  launchctl bootout "gui/$UID/$1" >/dev/null 2>&1 || true
  rm -f "$LA_DIR/$1.plist"
}

# ===========================================================================
# Interactive form — same navigable menu as the ODROID. whiptail when present
# (brew install newt), plain text otherwise.
# ===========================================================================
USE_TUI=0
FORM_TITLE="Looma macOS installer"

# macOS has no whiptail. Offer to install it (it is Homebrew's `newt`), so the form
# looks like the ODROID's; without Homebrew or internet the plain-text form is used.
settle_form_ui() {
  [ -t 0 ] || return 0
  find_brew || true                       # puts Homebrew's bin on the PATH
  if ! command -v whiptail >/dev/null 2>&1 && [ -n "$BREW" ] && have_network; then
    if ui_yesno "Install the small 'newt' package to show this form as a graphical menu? (No = plain text)"; then
      "$BREW" install newt >/dev/null 2>&1 || warn "could not install newt — using the plain-text form"
    fi
  fi
  if command -v whiptail >/dev/null 2>&1; then USE_TUI=1; fi
  return 0
}

ui_input() {  # VAR "prompt" "default"
  local __v="$1" p="$2" d="${3:-}" x
  if [ "$USE_TUI" = 1 ]; then
    x=$(whiptail --title "$FORM_TITLE" --inputbox "$p" 11 78 "$d" 3>&1 1>&2 2>&3) || return 1
  else
    read -rp "$p [$d]: " x || true; x="${x:-$d}"
  fi
  printf -v "$__v" '%s' "$x"
}

ui_choose() {  # VAR "title" tag desc tag desc …
  local __v="$1" t="$2"; shift 2
  local cur="${!__v}" c
  if [ "$USE_TUI" = 1 ]; then
    local a=(); local n=$(( $# / 2 ))
    while [ $# -gt 0 ]; do a+=("$1" "$2"); shift 2; done
    c=$(whiptail --title "$FORM_TITLE" --default-item "$cur" --menu "$t" 20 78 "$n" "${a[@]}" 3>&1 1>&2 2>&3) || return 1
  else
    echo; echo "$t"
    local i=1 tags=()
    while [ $# -gt 0 ]; do
      tags+=("$1"); printf '  %d) %-8s %s%s\n' "$i" "$1" "$2" "$([ "$1" = "$cur" ] && echo '   <- current')"
      shift 2; i=$((i+1))
    done
    local s; read -rp "Choose [1-${#tags[@]}] (Enter = keep '$cur'): " s || true
    [ -n "${s:-}" ] || return 0
    case "$s" in *[!0-9]*) return 0 ;; esac
    if [ "$s" -lt 1 ] || [ "$s" -gt "${#tags[@]}" ]; then return 0; fi   # bash 3.2 dies on tags[-1]
    c="${tags[$((s-1))]}"
  fi
  printf -v "$__v" '%s' "$c"
}

ui_yesno() {
  local q="$1"
  if [ "$USE_TUI" = 1 ]; then whiptail --title "$FORM_TITLE" --scrolltext --yesno "$q" 22 78
  else local a; printf '%b\n' "$q"; read -rp "[Y/n]: " a || true; case "${a:-Y}" in [Nn]*) return 1;; *) return 0;; esac; fi
}

obs_label() { [ "$WITH_AGENTS" = "1" ] && echo "-> ${REMOTE_OBS_HOST:-?}" || echo "none"; }
content_label() {
  if [ "$WITH_CONTENT" != 1 ]; then echo "no — install without it"
  elif [ -d "$SRC_ROOT/content" ]; then echo "yes — copy it from the disk"
  else echo "not on the disk — install without it"; fi
}
where_label() { [ "$1" = docker ] && echo "in Docker" || echo "on the Mac"; }
box_name_label() { [ -n "$BOX_NAME" ] && echo "$BOX_NAME" || echo "$(hostname -s) (this Mac's hostname)"; }

edit_observability() {
  local OBS=none
  [ "$WITH_AGENTS" = "1" ] && OBS=remote
  ui_choose OBS "Observability (auto-detected: $(obs_label))" \
    "remote" "Ship telemetry to the data server" \
    "none"   "Off — don't ship anything" || return 0
  OBS_EXPLICIT=1
  case "$OBS" in
    none)   WITH_AGENTS=0; REMOTE_OBS_HOST="" ;;
    remote) local h="${REMOTE_OBS_HOST:-$LOOMA_DATA_SERVER_DEFAULT}"
            ui_input h "Data server (must be reachable on :4318 OTLP and :6000 Vector)" "$h" || return 0
            [ -n "$h" ] || { warn "observability needs a host — leaving it unchanged"; return 0; }
            WITH_AGENTS=1; REMOTE_OBS_HOST="$h" ;;
  esac
}

install_source_label() {
  if [ "$OFFLINE_EXPLICIT" = "1" ]; then
    [ "$OFFLINE" = "1" ] && echo "offline — the disk bundle (forced)" || echo "online — the internet (forced)"
    return 0
  fi
  if bundle_present; then echo "auto -> offline, the bundle on the disk ($(bundle_where))"
  else echo "auto -> online, no bundle on the disk"; fi
}

summary() {
  local row='  %-16s: %s\n'
  printf "$row" "Deployment" "$DEPLOY$([ "$DEPLOY" = native ] && echo ' (Homebrew Apache/PHP/MongoDB + Piper on the Mac)' || echo ' (Docker Desktop)')"
  [ "$DEPLOY" = native ] && [ "$WITH_SEARCH" = 1 ] && printf "$row" "zvec deploy" "$(where_label "$SIDECARS")"
  [ "$DEPLOY" = native ] && printf "$row" "piper deploy" "$(where_label "$PIPER_MODE")"
  printf "$row" "School content" "$(content_label)"
  printf "$row" "Install source" "$(install_source_label)"
  printf "$row" "Observability" "$(obs_label)"
  printf "$row" "Box name (obs)" "$(box_name_label)"
  printf "$row" "zvec" "$(onoff "$WITH_SEARCH")$([ "$WITH_SEARCH" = 1 ] && echo ' — semantic search + AI Assistant + exams' || echo ' — no semantic search, no AI Assistant, no exams')"
  [ "$DEPLOY" = native ] && printf "$row" "Mimic TTS" "$(onoff "$WITH_MIMIC")"
  printf "$row" "Kiosk at login" "$(onoff "$INSTALL_KIOSK")$([ "$INSTALL_KIOSK" = 1 ] && echo " -> $(kiosk_url)")"
  printf "$row" "Never sleep" "$(yesno "$NO_SLEEP")"
  printf "$row" "Install root" "$WWW"
  printf "$row" "State dir" "$STATE_DIR"
  printf "$row" "Desktop user" "$TARGET_USER (the user running this)"
  return 0
}

run_form() {
  local choice
  while :; do
    local rows=(
      "deploy"  "Deployment ............ $DEPLOY"
      "obs"     "Observability ......... $(obs_label)"
      "boxname" "Box name (obs tag) .... $(box_name_label)"
      "zvec"    "zvec .................. $(onoff "$WITH_SEARCH")  (search + AI + exams)"
    )
    [ "$DEPLOY" = "native" ] && rows+=(
      "zvec deploy"  "zvec deploy ........... $([ "$WITH_SEARCH" = 1 ] && where_label "$SIDECARS" || echo '(turn zvec on first)')"
      "piper deploy" "piper deploy .......... $(where_label "$PIPER_MODE")" )
    [ "$DEPLOY" = "native" ] && rows+=("mimic" "Mimic TTS ............. $(onoff "$WITH_MIMIC")  (optional, English only)")
    rows+=(
      "content" "School content ........ $(content_label)"
      "kiosk"   "Kiosk at login ........ $(onoff "$INSTALL_KIOSK")"
      "url"     "Kiosk URL ............. $(kiosk_url)"
      "sleep"   "Never sleep ........... $(yesno "$NO_SLEEP")  (restart after power loss)"
      "root"    "Install root .......... $WWW"
      "INSTALL" "==> Review and install"
      "QUIT"    "Quit without changing anything"
    )

    choice=INSTALL
    if [ "$USE_TUI" = 1 ]; then
      choice=$(whiptail --title "$FORM_TITLE" --default-item "$choice" \
        --menu "Select an option to change it, then choose 'Review and install'." \
        23 78 14 "${rows[@]}" 3>&1 1>&2 2>&3) || die "cancelled — nothing was changed"
    else
      echo; echo "=== $FORM_TITLE ==="
      local i=1 tags=() n=0
      while [ $n -lt ${#rows[@]} ]; do
        tags+=("${rows[$n]}"); printf '  %2d) %s\n' "$i" "${rows[$((n+1))]}"
        n=$((n+2)); i=$((i+1))
      done
      local s; read -rp "Choose [1-${#tags[@]}]: " s || true
      case "${s:-}" in ''|*[!0-9]*) s=0 ;; esac
      # Guard BEFORE indexing: bash 3.2 dies on tags[-1] ("bad array subscript").
      if [ "$s" -ge 1 ] && [ "$s" -le "${#tags[@]}" ]; then choice="${tags[$(( s - 1 ))]}"; else choice=INSTALL; fi
    fi

    case "$choice" in
      deploy)
        ui_choose DEPLOY "How should Looma run on this Mac?" \
          "native" "Homebrew Apache/PHP/MongoDB + Piper on the Mac — recommended, lightest" \
          "docker" "Docker Desktop — the same containers as everywhere else, heavier" || true
        case "$KIOSK_URL" in
          ""|http://localhost/home|http://localhost:48080/home|http://localhost|http://localhost:48080) KIOSK_URL="" ;;
        esac ;;
      obs)     edit_observability ;;
      boxname) ui_input BOX_NAME "Name that identifies this Mac in the observability data. Blank = the hostname." "$BOX_NAME" || true ;;
      zvec)    if ui_yesno "Install the zvec stack?\n\nIt provides SEMANTIC SEARCH, the AI ASSISTANT and EXAM GENERATION — one switch, because all three run on it.\n\nIt is the heaviest part of Looma (torch + an index over the whole curriculum). Saying no hides those three features in the app.\n\nPiper TTS is NOT part of this: speech works either way."; then
                 WITH_SEARCH=1; else WITH_SEARCH=0; fi ;;
      "zvec deploy")
        if [ "$WITH_SEARCH" != "1" ]; then
          ui_yesno "zvec is OFF, so there is nothing to place.\n\nTurn zvec on now? It brings semantic search, the AI Assistant and exam generation." \
            && WITH_SEARCH=1 || true
          continue
        fi
        ui_choose SIDECARS "Where should the zvec stack (search + AI) run?" \
          "host"   "On the Mac — recommended on Apple Silicon" \
          "docker" "In Docker Desktop — the only option on an Intel Mac" || true ;;
      "piper deploy")
        ui_choose PIPER_MODE "Where should Piper TTS run?" \
          "host"   "On the Mac — recommended, lightest" \
          "docker" "In Docker Desktop — the voices are inside the image" || true ;;
      content)
        if [ ! -d "$SRC_ROOT/content" ]; then
          ui_yesno "There is no content/ folder next to the repo:\n  $SRC_ROOT/content\n\nLooma will install and run without books, PDFs and videos. Copy content/ to $WWW/content later, or re-run this installer with it on the disk.\n\nContinue?" || true
        elif ui_yesno "Copy the school content (books, PDFs, videos — tens of GB) to this Mac?\n\nSay no to install only the software. You can add the content later."; then
          WITH_CONTENT=1
        else
          WITH_CONTENT=0
        fi ;;
      mimic)   ui_yesno "Install Mimic, the optional English-only TTS engine?\n\nIt is compiled on this Mac (a few minutes). Piper stays the default either way." \
                 && WITH_MIMIC=1 || WITH_MIMIC=0 ;;
      kiosk)   ui_yesno "Open Looma fullscreen (Chrome kiosk) when the user logs in?" && INSTALL_KIOSK=1 || INSTALL_KIOSK=0 ;;
      url)     ui_input KIOSK_URL "URL the kiosk opens" "$(kiosk_url)" || true ;;
      sleep)   ui_yesno "Keep this Mac awake for good (no sleep, no display sleep) and restart it after a power cut?\n\nThat is what a classroom kiosk needs. Say no on a personal laptop." \
                 && NO_SLEEP=1 || NO_SLEEP=0 ;;
      root)    ui_input WWW "Install root on the Mac" "$WWW" || true ;;
      QUIT)    die "cancelled — nothing was changed" ;;
      INSTALL) settle_cpu
               ui_yesno "Review your choices:\n\n$(summary)\n\nProceed with the install?" && return 0 ;;
    esac
  done
}

# ===========================================================================
# Settling what is detected, not asked
# ===========================================================================
have_network() {
  if [ -n "${_HAVE_NETWORK_CACHE:-}" ]; then [ "$_HAVE_NETWORK_CACHE" = "1" ]; return; fi
  if curl -fsS --max-time 8 -o /dev/null https://formulae.brew.sh/ 2>/dev/null \
     || ping -c1 -t3 8.8.8.8 >/dev/null 2>&1; then
    _HAVE_NETWORK_CACHE=1
  else
    _HAVE_NETWORK_CACHE=0
  fi
  [ "$_HAVE_NETWORK_CACHE" = "1" ]
}

docker_bundle_present() { [ -f "$OFFLINE_DIR/images/looma-images.tar" ]; }
native_bundle_present() {
  [ -d "$NATIVE_BUNDLE/brew-cache" ] && [ -n "$(ls "$NATIVE_BUNDLE"/piper/piper_macos_*.tar.gz 2>/dev/null || true)" ]
}
bundle_where() { [ "$DEPLOY" = native ] && echo "$NATIVE_BUNDLE" || echo "$OFFLINE_DIR"; }
# Does a NATIVE install put anything in Docker Desktop?
native_uses_docker() {
  [ "$DEPLOY" = native ] || return 1
  [ "$PIPER_MODE" = docker ] && return 0
  [ "$WITH_SEARCH" = 1 ] && [ "$SIDECARS" = docker ]
}
bundle_present() {
  if [ "$DEPLOY" != native ]; then docker_bundle_present; return; fi
  native_bundle_present || return 1
  if native_uses_docker; then docker_bundle_present; fi
}

# A usable bundle on the disk wins, otherwise the network, and a Mac with neither
# is told so before anything has been changed. --offline / --online pin it.
settle_install_source() {
  if [ "$OFFLINE_EXPLICIT" = "1" ]; then
    [ "$OFFLINE" = "1" ] || return 0
    bundle_present && return 0
    warn "you asked for an OFFLINE install, but there is no bundle for it in $(bundle_where)"
    if have_network; then warn "this Mac IS online — installing ONLINE instead."; OFFLINE=0; return 0; fi
    die "no bundle and no network — build one on a Mac with internet:
      $SCRIPT_PATH build-bundle $DEPLOY --bundle-dir /some/dir"
  fi
  if bundle_present; then
    OFFLINE=1; log "install source: the disk bundle ($(bundle_where)) — no internet will be used"; return 0
  fi
  log "no disk bundle for this configuration ($(bundle_where)) — checking the network…"
  if have_network; then OFFLINE=0; log "install source: the internet"; return 0; fi
  die "this Mac has NO network and the disk has NO bundle for a $DEPLOY install.
  Nothing has been changed. Build the bundle on a Mac that has internet:
      $SCRIPT_PATH build-bundle $DEPLOY
  and re-run — it is picked up on its own."
}

settle_stack_flags() { WITH_AI="$WITH_SEARCH"; }

# What this Mac's CPU can run, decided here so the install never stops halfway.
# Apple Silicon (arm64) runs everything natively. An Intel Mac (x86_64) runs the
# base app natively too, but NOT the semantic stack: torch stopped publishing
# macOS x86_64 wheels after 2.2 and zvec only ships macOS arm64 wheels. The Linux
# images have both, so there the stack goes into Docker Desktop on its own; the
# rest of the app stays where it was asked for.
settle_cpu() {
  case "$(uname -m)" in
    arm64) ;;
    x86_64)
      if [ "$WITH_SEARCH" = "1" ] && [ "$DEPLOY" = "native" ] && [ "$SIDECARS" != "docker" ]; then
        warn "Intel Mac: torch/zvec publish no macOS x86_64 wheels — the zvec stack will run in Docker Desktop."
        SIDECARS=docker
      fi ;;
    *) die "unsupported CPU: $(uname -m) (Looma supports Apple Silicon arm64 and Intel x86_64)" ;;
  esac
}

# On when the data server actually answers on its OTLP port, off otherwise —
# a Mac that cannot reach it would only add a doomed connection to every request.
settle_observability() {
  [ "$OBS_EXPLICIT" = "1" ] && return 0
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://$LOOMA_DATA_SERVER_DEFAULT:4318/" 2>/dev/null || true)"
  if [ -n "$code" ] && [ "$code" != "000" ]; then
    WITH_AGENTS=1; REMOTE_OBS_HOST="$LOOMA_DATA_SERVER_DEFAULT"
  else
    WITH_AGENTS=0; REMOTE_OBS_HOST=""
  fi
}

resolve_obs_endpoints() {
  if [ -n "$REMOTE_OBS_HOST" ]; then
    LOOMA_OTEL_ENDPOINT="http://$REMOTE_OBS_HOST:4318"
    LOOMA_VECTOR_SERVER="$REMOTE_OBS_HOST:6000"
  fi
}

check_source_readable() {
  ls "$SRC_REPO" >/dev/null 2>&1 && [ -r "$SCRIPT_PATH" ] && return 0
  die "cannot read the Looma repo on the install disk:
    $SRC_REPO
  The disk is unreadable or was ejected. Re-plug it and re-run. If macOS asked
  whether Terminal may access a removable volume, the answer must be Allow
  (System Settings > Privacy & Security > Files and Folders)."
}

# content/ (the textbooks and media) is NOT required: without it Looma installs and
# runs, just with no books/media until content/ is copied into $WWW/content.
settle_content() {
  HAVE_CONTENT=0
  if [ "$WITH_CONTENT" != 1 ]; then
    log "installing WITHOUT copying the school content (as chosen)"
  elif [ -d "$SRC_ROOT/content" ]; then
    HAVE_CONTENT=1; return 0
  else
    warn "no content/ next to the repo ($SRC_ROOT/content) — installing WITHOUT the school content."
  fi
  log "Looma will run, but books, PDFs, videos and ePaath need content/ in $WWW/content.
        Copy it there later, or re-run this installer with it on the disk."
}

preflight() {
  [ "$(uname -s)" = "Darwin" ] || die "this is the macOS installer — on an ODROID use deploy/odroid/looma-installer.sh"
  [ "$(id -u)" -ne 0 ] || die "do NOT run this with sudo — Homebrew refuses to run as root.
  Run it as the desktop user:  $SCRIPT_PATH ${1:-}"
  check_source_readable
  settle_content
  [ -f "$SRC_REPO/looma-TTS.php" ] || die "the repo at $SRC_REPO does not look like Looma"
  # Running the INSTALLED copy would rsync $WWW/Looma onto itself with --delete.
  # (This is also what keeps a developer Mac whose repo IS /usr/local/var/www/Looma
  # from being "installed" over itself.)
  [ "$SRC_REPO" != "$WWW/$REPO_NAME" ] || \
    die "this is the installed copy at $SRC_REPO — run the installer from the DISK, not from $WWW"
  if ! xcode-select -p >/dev/null 2>&1; then
    # Not fatal: open Apple's installer and WAIT for it, so the install carries on
    # by itself once the tools are there (no re-run needed).
    log "installing the Xcode Command Line Tools (accept Apple's dialog; waiting up to 60 min)…"
    xcode-select --install >/dev/null 2>&1 || true
    local i
    for i in $(seq 1 360); do xcode-select -p >/dev/null 2>&1 && break; sleep 10; done
    xcode-select -p >/dev/null 2>&1 || die "the Xcode Command Line Tools did not install — run: xcode-select --install"
  fi
  log "this installer needs administrator rights for a few steps — your password, once:"
  sudo -v || die "sudo is required (an administrator account)"
  # Keep the sudo ticket alive for the whole run (brew and pecl take a while).
  ( while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) >/dev/null 2>&1 &
}

prepare_dirs() {
  local d
  for d in "$WWW" "$STATE_DIR"; do
    if [ ! -d "$d" ] || [ ! -w "$d" ]; then
      sudo mkdir -p "$d"
      sudo chown "$TARGET_USER":staff "$d"
    fi
  done
  mkdir -p "$STATE_DIR/logs" "$STATE_DIR/bin"
}

check_space() {
  local content_dir="$WWW/content" need_kb free_kb have_kb
  [ "$HAVE_CONTENT" = 1 ] || return 0      # nothing to copy, nothing to measure
  have_kb="$(du -sk "$content_dir" 2>/dev/null | awk '{print $1}' || true)"
  if [ ! -d "$content_dir" ] || [ "${have_kb:-0}" -lt 1000000 ]; then
    need_kb=$(du -sk "$SRC_ROOT/content" | awk '{print $1}')
    free_kb=$(df -Pk "$WWW" | awk 'NR==2{print $4}')
    log "content ~$((need_kb/1024/1024)) GB, free on $WWW ~$((free_kb/1024/1024)) GB"
    [ "$free_kb" -gt "$((need_kb + 8000000))" ] || die "not enough free space at $WWW for the content"
  fi
}

copy_content() {
  # The folders must exist even without content: Apache aliases and Docker binds point at them.
  mkdir -p "$WWW/content/epaath" "$WWW/maps2018"
  if [ "$HAVE_CONTENT" = 1 ]; then
    log "syncing content -> $WWW/content (in place; --size-only)…"
    local progress=(--progress)
    "$RSYNC" --version 2>/dev/null | grep -q 'version 3' && progress=(--info=progress2)
    "$RSYNC" -a "${progress[@]}" --size-only "$SRC_ROOT/content/" "$WWW/content/"
  else
    log "content/ is not copied — whatever is already in $WWW/content stays as it is"
  fi
  [ -d "$SRC_ROOT/maps2018" ] && "$RSYNC" -a --size-only "$SRC_ROOT/maps2018/" "$WWW/maps2018/" || true
  [ -d "$SRC_ROOT/ePaath" ]   && "$RSYNC" -a --size-only "$SRC_ROOT/ePaath/"   "$WWW/ePaath/"   || true
  # Spotlight would otherwise spend hours indexing 80 GB of lesson files.
  touch "$WWW/content/.metadata_never_index" 2>/dev/null || true
}

copy_repo() {
  log "copying repo -> $WWW/$REPO_NAME"
  "$RSYNC" -a --delete \
    --exclude '.git/' --exclude '**/.venv/' --exclude '**/__pycache__/' --exclude '**/node_modules/' \
    --exclude 'deploy/odroid/offline/' --exclude 'deploy/odroid/native-bundle/' \
    --exclude 'deploy/macos/offline/' --exclude 'deploy/macos/native-bundle/' \
    --exclude '.DS_Store' \
    "$SRC_REPO/" "$WWW/$REPO_NAME/"
  chmod +x "$WWW/$REPO_NAME/deploy/macos/looma-installer.sh" 2>/dev/null || true
}

write_env_file() {
  local otel_disabled=1
  [ -n "$REMOTE_OBS_HOST" ] && otel_disabled=0
  mkdir -p "$STATE_DIR"
  cat > "$ENV_FILE" <<EOF
# Generated by deploy/macos/looma-installer.sh — read by 'up', 'down', 'verify'.
DEPLOY=$DEPLOY
WWW="$WWW"
REPO_NAME="$REPO_NAME"
MONGO_FORMULA=$MONGO_FORMULA
WITH_SEARCH=$WITH_SEARCH
WITH_AI=$WITH_AI
SIDECARS=$SIDECARS
PIPER_MODE=$PIPER_MODE
WITH_MIMIC=$WITH_MIMIC
INSTALL_KIOSK=$INSTALL_KIOSK
KIOSK_URL="$KIOSK_URL"
OFFLINE=$OFFLINE
WITH_AGENTS=$WITH_AGENTS
REMOTE_OBS_HOST="$REMOTE_OBS_HOST"
LOOMA_BOX_NAME="$box_name"
LOOMA_BOX_PUBLIC_IP="$box_public_ip"
LOOMA_BOX_GEO_CITY="$box_geo_city"
LOOMA_BOX_GEO_COUNTRY="$box_geo_country"
LOOMA_OTEL_ENDPOINT=$LOOMA_OTEL_ENDPOINT
LOOMA_OPENSEARCH_URL=$LOOMA_OPENSEARCH_URL
LOOMA_VECTOR_SERVER=$LOOMA_VECTOR_SERVER
LOOMA_OTEL_DISABLED=$otel_disabled
LOOMA_CONTENT_DIR="$WWW/content"
LOOMA_MAPS_DIR="$WWW/maps2018"
LOOMA_EPAATH_DIR="$epaath_dir"
EOF
}

# ===========================================================================
# TTS: Piper voices, Piper binary, Mimic
# ===========================================================================
voice_complete() { [ -s "$1/$2.onnx" ] && [ -s "$1/$2.onnx.json" ]; }

fetch_one_voice() {  # remote_path dest name — atomic: both halves or nothing
  local path="$1" dest="$2" name="$3"
  local t_onnx="$dest/.$name.onnx.part" t_json="$dest/.$name.onnx.json.part"
  rm -f "$t_onnx" "$t_json"
  if curl -fSL --retry 3 --retry-delay 2 "$PIPER_VOICES_BASE/$path.onnx"      -o "$t_onnx" \
  && curl -fSL --retry 3 --retry-delay 2 "$PIPER_VOICES_BASE/$path.onnx.json" -o "$t_json" \
  && [ -s "$t_onnx" ] && [ -s "$t_json" ]; then
    mv -f "$t_onnx" "$dest/$name.onnx" && mv -f "$t_json" "$dest/$name.onnx.json" && return 0
  fi
  rm -f "$t_onnx" "$t_json"
  return 1
}

fetch_piper_voices() {
  local dest="$1" path name
  mkdirs "$dest"
  for path in $PIPER_VOICES; do
    name="$(basename "$path")"
    voice_complete "$dest" "$name" && continue
    rm -f "$dest/$name.onnx" "$dest/$name.onnx.json"
    fetch_one_voice "$path" "$dest" "$name" \
      || warn "the REQUIRED voice $name could not be downloaded — TTS will not speak it"
  done
  for path in $PIPER_EXTRA_VOICES; do
    name="$(basename "$path")"
    voice_complete "$dest" "$name" && continue
    rm -f "$dest/$name.onnx" "$dest/$name.onnx.json"
    fetch_one_voice "$path" "$dest" "$name" && log "  + optional voice $name" \
      || warn "optional voice $name could not be downloaded — skipping it"
  done
  log "voice models in $dest: $(ls -1 "$dest"/*.onnx 2>/dev/null | wc -l | tr -d ' ' || true)"
  return 0
}

piper_asset() {  # the release asset for this Mac's CPU
  case "$(uname -m)" in
    arm64) echo "piper_macos_aarch64.tar.gz" ;;
    *)     echo "piper_macos_x64.tar.gz" ;;
  esac
}

# Does this piper binary actually synthesize? Probed with the same flags
# piper_server.py's workers use. A binary that cannot find its dylibs or its
# espeak-ng-data otherwise only fails when a child presses Speak.
piper_works() {
  local bin="$1" voice="$2" out="$STATE_DIR/piper-probe.wav"
  [ -x "$bin" ] && [ -s "$voice" ] || return 1
  rm -f "$out"
  printf 'Looma\n' | DYLD_LIBRARY_PATH="$(dirname "$bin")" "$bin" --model "$voice" \
      --length_scale 1 --sentence_silence 0.05 --output_file "$out" >/dev/null 2>&1 || true
  [ "$(file_size "$out")" -gt 44 ] || { rm -f "$out"; return 1; }
  rm -f "$out"
}

install_piper_host() {
  local pdir="$WWW/piper" vdir="$WWW/piper/voices" asset tgz
  asset="$(piper_asset)"
  log "installing Piper TTS ($asset)"
  mkdirs "$pdir" "$vdir"
  if [ ! -x "$pdir/piper" ]; then
    if [ -f "$NATIVE_BUNDLE/piper/$asset" ]; then
      tar -xzf "$NATIVE_BUNDLE/piper/$asset" -C "$WWW/"
    elif [ "$OFFLINE" != "1" ]; then
      tgz="$STATE_DIR/piper.tgz"
      if curl -fSL --retry 3 --retry-delay 2 \
           "https://github.com/rhasspy/piper/releases/download/${PIPER_MAC_VERSION}/$asset" -o "$tgz.part" \
         && tar -tzf "$tgz.part" >/dev/null 2>&1; then
        mv -f "$tgz.part" "$tgz"; tar -xzf "$tgz" -C "$WWW/"; rm -f "$tgz"
      else
        rm -f "$tgz.part"; warn "the Piper binary could not be downloaded ($asset) — TTS will not work"
      fi
    else
      warn "no Piper payload in the bundle ($NATIVE_BUNDLE/piper/$asset) and no internet"
    fi
  fi
  # Gatekeeper: a quarantined binary/dylib is refused with a dialog nobody sees.
  xattr -dr com.apple.quarantine "$pdir" 2>/dev/null || true

  [ -d "$NATIVE_BUNDLE/piper/voices" ] && cp -n "$NATIVE_BUNDLE"/piper/voices/* "$vdir/" 2>/dev/null || true
  [ "$OFFLINE" = "1" ] || fetch_piper_voices "$vdir"

  local en_voice="$vdir/en_US-amy-low.onnx"
  if piper_works "$pdir/piper" "$en_voice"; then
    log "Piper synthesizes on this Mac ($pdir/piper)"
  elif [ -x "$pdir/piper" ]; then
    warn "the Piper binary is there but did NOT synthesize a test sentence."
    warn "  try by hand:  echo hi | DYLD_LIBRARY_PATH=$pdir $pdir/piper --model $en_voice --output_file /tmp/t.wav"
    warn "  (a 'Library not loaded' error means the dylibs next to it were not unpacked)"
  else
    warn "NO Piper binary at $pdir/piper — this Mac will have no Piper TTS."
  fi
}

build_mimic_binary() {  # dest_file — needs internet
  local work; work="$(mktemp -d)"
  brew_install automake autoconf libtool pkg-config pcre2 >/dev/null 2>&1 || true
  curl -fsSL --retry 3 "$MIMIC_SRC_URL" | tar -xz --strip-components=1 -C "$work" \
    && ( cd "$work" && ./autogen.sh && ./configure --with-audio=none --disable-shared && make -j2 ) \
    && install -m 755 "$work/mimic" "$1"
  local rc=$?
  rm -rf "$work"
  return $rc
}

fetch_mimic_voices() {
  local voice; mkdirs "$1"
  for voice in $MIMIC_VOICES; do
    [ -s "$1/$voice.flitevox" ] && continue
    curl -fSL --retry 3 "$MIMIC_VOICE_URL/$voice.flitevox" -o "$1/.$voice.part" \
      && mv -f "$1/.$voice.part" "$1/$voice.flitevox" \
      || { rm -f "$1/.$voice.part"; warn "Mimic voice $voice could not be downloaded — skipping it"; }
  done
  return 0
}

# Never fatal: Piper is the default; a Mac without Mimic shows its column locked.
install_mimic() {
  [ "$WITH_MIMIC" = "1" ] || return 0
  local bin="$STATE_DIR/bin/mimic" voices="$WWW/voices"
  if [ ! -x "$bin" ]; then
    if [ -x "$NATIVE_BUNDLE/mimic/mimic" ]; then
      install -m 755 "$NATIVE_BUNDLE/mimic/mimic" "$bin"
    elif [ "$OFFLINE" = "1" ]; then
      warn "Mimic is not in the offline bundle — the Mimic engine will be unavailable"; return 0
    else
      log "compiling Mimic ${MIMIC_VERSION} (a few minutes; --no-mimic skips it)"
      build_mimic_binary "$bin" || { warn "Mimic did not build — the Mimic engine will be unavailable"; return 0; }
    fi
  fi
  mkdirs "$voices"
  [ -d "$NATIVE_BUNDLE/mimic/voices" ] && cp -n "$NATIVE_BUNDLE"/mimic/voices/*.flitevox "$voices/" 2>/dev/null || true
  [ "$OFFLINE" = "1" ] || fetch_mimic_voices "$voices"
  log "Mimic voices available: $(ls -1 "$voices"/*.flitevox 2>/dev/null | wc -l | tr -d ' ' || true)"
  return 0
}

# ===========================================================================
# MongoDB (Homebrew)
# ===========================================================================
mongod_vernum() {
  local v
  v="$(mongod --version 2>/dev/null | sed -n 's/^db version v\([0-9]*\)\.\([0-9]*\).*/\1 \2/p' | head -1 || true)"
  [ -n "$v" ] || { echo 0; return 0; }
  echo $(( ${v%% *} * 100 + ${v##* } ))
}

mongo_ping() {
  mongosh --quiet --eval 'db.runCommand({ping:1})' >/dev/null 2>&1 \
    || mongo --quiet --eval 'db.runCommand({ping:1})' >/dev/null 2>&1
}

wait_mongo() { local i; for i in $(seq 1 30); do mongo_ping && return 0; sleep 2; done; return 1; }

# The MongoDB formula the Mac already runs (any mongodb-community*), if any.
installed_mongo_formula() {
  "$BREW" list --formula 2>/dev/null | grep -E '^mongodb-community(@[0-9.]+)?$' | head -1 || true
}

# Versioned formulae can be keg-only (not linked into $BREW_PREFIX/bin), so put
# the formula's own bin/ first rather than trusting the link.
mongo_on_path() {
  local p; p="$("$BREW" --prefix "${1:-$MONGO_FORMULA}" 2>/dev/null || true)/bin"
  [ -d "$p" ] && export PATH="$p:$PATH"
  return 0
}

install_mongodb() {
  local cur; cur="$(installed_mongo_formula)"
  [ -n "$cur" ] && mongo_on_path "$cur"
  if [ -n "$cur" ] && [ "$(mongod_vernum)" -ge "$MONGO_MIN_VERNUM" ]; then
    MONGO_FORMULA="$cur"
    log "MongoDB is already installed ($cur, $(mongod --version 2>/dev/null | head -1)) — keeping it"
  else
    if [ -n "$cur" ]; then
      # Too old for pymongo 4 and for the 5.0 dump's indexes. Dump it for safety,
      # move its data files aside (a newer mongod cannot open them), replace it.
      local backup="$STATE_DIR/backups/mongo-$(date +%Y%m%d-%H%M%S)"
      warn "MongoDB $cur is too old for Looma (needs >= 4.2) — replacing it with $MONGO_FORMULA"
      if mongo_ping && command -v mongodump >/dev/null 2>&1; then
        mkdir -p "$backup"; mongodump --out "$backup" >/dev/null 2>&1 && log "  old database dumped to $backup" || true
      fi
      "$BREW" services stop "$cur" >/dev/null 2>&1 || true
      "$BREW" unlink "$cur" >/dev/null 2>&1 || true
      [ -d "$BREW_PREFIX/var/mongodb" ] && mv "$BREW_PREFIX/var/mongodb" "$BREW_PREFIX/var/mongodb.incompatible-$(date +%Y%m%d-%H%M%S)"
    fi
    "$BREW" tap mongodb/brew >/dev/null 2>&1 || [ "$OFFLINE" = "1" ] || warn "could not tap mongodb/brew"
    brew_install "$MONGO_FORMULA"
    "$BREW" link --overwrite "$MONGO_FORMULA" >/dev/null 2>&1 || true
    mongo_on_path "$MONGO_FORMULA"
  fi
  brew_install mongodb-database-tools mongosh || warn "the MongoDB tools did not install — the dump cannot be restored"
}

start_mongodb_and_restore() {
  local dbpath="$BREW_PREFIX/var/mongodb" mlog="$BREW_PREFIX/var/log/mongodb/mongo.log" mongo_up=0
  log "starting MongoDB ($MONGO_FORMULA) and restoring the Looma dump"
  "$BREW" services restart "$MONGO_FORMULA" >/dev/null 2>&1 || "$BREW" services start "$MONGO_FORMULA" || true
  wait_mongo && mongo_up=1

  # Data files written by an older MongoDB that this one cannot open: move them
  # aside (the repo dump is restored on top anyway) instead of failing forever.
  if [ "$mongo_up" != "1" ] && [ -d "$dbpath" ] \
     && tail -n 60 "$mlog" 2>/dev/null | grep -q "Failed to start up WiredTiger"; then
    local moved="$dbpath.incompatible-$(date +%Y%m%d-%H%M%S)"
    warn "MongoDB cannot open its data directory — written by an older version; moving it to $moved"
    "$BREW" services stop "$MONGO_FORMULA" >/dev/null 2>&1 || true
    mv "$dbpath" "$moved" && mkdir -p "$dbpath"
    "$BREW" services start "$MONGO_FORMULA" >/dev/null 2>&1 || true
    wait_mongo && mongo_up=1
  fi

  if [ "$mongo_up" != "1" ]; then
    warn "MongoDB is NOT answering on 127.0.0.1:27017 — skipping the restore."
    [ -f "$mlog" ] && { warn "  the last lines of $mlog:"; tail -n 15 "$mlog" | sed 's/^/         /'; }
    warn "  check: $BREW services info $MONGO_FORMULA"
    return 0
  fi
  if [ -d "$SRC_REPO/mongo-dump/dump" ]; then
    warn "MongoDB is restored from the disk's mongo-dump — DB changes made only on this Mac are replaced."
    mongorestore --quiet --drop "$SRC_REPO/mongo-dump/dump" || warn "mongorestore reported an issue (see above)"
  else
    warn "no mongo-dump/dump on the disk — the database will be empty"
  fi
  [ -f "$SRC_REPO/mongo-dump/logins/defaultlogins.json" ] && \
    { mongoimport --quiet --db loomausers --collection logins --mode=upsert \
        --file "$SRC_REPO/mongo-dump/logins/defaultlogins.json" || warn "the login seed import failed"; }
  return 0
}

# ===========================================================================
# PHP + Apache (Homebrew)
# ===========================================================================
php_bin() { echo "$("$BREW" --prefix "$PHP_FORMULA")/bin/php"; }

install_php_mongodb() {
  local php; php="$(php_bin)"
  if "$php" -m 2>/dev/null | grep -qix mongodb; then
    log "PHP already has the mongodb extension ($("$php" -r 'echo phpversion("mongodb");'))"
  else
    local ext_dir scan_dir
    ext_dir="$("$php" -r 'echo ini_get("extension_dir");')"
    if [ -f "$NATIVE_BUNDLE/php-ext/mongodb.so" ]; then
      log "installing the PHP mongodb extension from the bundle"
      mkdir -p "$ext_dir"; install -m 0644 "$NATIVE_BUNDLE/php-ext/mongodb.so" "$ext_dir/mongodb.so"
    elif [ "$OFFLINE" != "1" ]; then
      log "building the PHP mongodb extension ${MONGODB_EXT_VERSION} (pecl)"
      brew_install pkg-config pcre2 openssl@3 >/dev/null 2>&1 || true
      # The classic pecl-on-Homebrew failure: "fatal error: 'pcre2.h' file not found".
      local inc; inc="$("$BREW" --prefix "$PHP_FORMULA")/include/php/ext/pcre"
      [ -f "$inc/pcre2.h" ] || ln -sf "$("$BREW" --prefix pcre2)/include/pcre2.h" "$inc/pcre2.h" 2>/dev/null || true
      local pecl; pecl="$("$BREW" --prefix "$PHP_FORMULA")/bin/pecl"
      printf '\n' | "$pecl" install -f "mongodb-${MONGODB_EXT_VERSION}" \
        || printf '\n' | "$pecl" install -f mongodb \
        || warn "pecl could not build the mongodb extension (see above)"
    fi
    if ! "$php" -m 2>/dev/null | grep -qix mongodb && [ -f "$ext_dir/mongodb.so" ]; then
      scan_dir="$("$php" --ini | sed -n 's/^Scan for additional .ini files in: *//p')"
      [ -n "$scan_dir" ] && echo 'extension="mongodb.so"' > "$scan_dir/ext-mongodb.ini"
    fi
    "$php" -m 2>/dev/null | grep -qix mongodb \
      || warn "PHP still has NO mongodb extension — every Looma page that reads the database will fail"
  fi
  # The settings Looma depends on (from docker_php.ini), without replacing the
  # Mac's own php.ini — that is Homebrew's and carries its own paths.
  local scan; scan="$("$php" --ini | sed -n 's/^Scan for additional .ini files in: *//p')"
  if [ -n "$scan" ]; then
    mkdir -p "$scan"
    cat > "$scan/zz-looma.ini" <<'EOF'
; Generated by deploy/macos/looma-installer.sh (mirrors docker_php.ini)
short_open_tag = Off
max_execution_time = 30
max_input_time = 60
memory_limit = 256M
post_max_size = 80M
upload_max_filesize = 80M
max_file_uploads = 20
display_errors = Off
EOF
  fi
}

LOOMA_MARK_BEGIN="# >>> looma-installer (macOS) >>>"
LOOMA_MARK_END="# <<< looma-installer (macOS) <<<"

configure_httpd() {
  local conf="$BREW_PREFIX/etc/httpd/httpd.conf" extra="$BREW_PREFIX/etc/httpd/extra/httpd-looma.conf"
  local libphp; libphp="$("$BREW" --prefix "$PHP_FORMULA")/lib/httpd/modules/libphp.so"
  local logdir="$BREW_PREFIX/var/log/httpd"
  [ -f "$conf" ] || die "no $conf — did 'brew install httpd' work?"
  [ -f "$libphp" ] || warn "no $libphp — Apache will not run PHP"
  mkdir -p "$logdir" "$(dirname "$extra")"

  local backup="$conf.looma-backup"
  [ -f "$backup" ] || { cp "$conf" "$backup"; log "original httpd.conf kept at $backup"; }
  local before; before="$(mktemp)"; cp "$conf" "$before"

  # Port 80. macOS lets an unprivileged process bind :80 on all interfaces, so
  # httpd can stay a user LaunchAgent. Homebrew's default is Listen 8080: turn
  # that into 80 — unless 80 is already there (two "Listen 80" lines make Apache
  # refuse to start).
  if ! grep -qE '^[[:space:]]*Listen[[:space:]]+(\*:|0\.0\.0\.0:)?80[[:space:]]*$' "$conf"; then
    if grep -qE '^[[:space:]]*Listen[[:space:]]+8080[[:space:]]*$' "$conf"; then
      sed_i -E 's/^[[:space:]]*Listen[[:space:]]+8080[[:space:]]*$/Listen 80/' "$conf"
    else
      echo "Listen 80" >> "$conf"
    fi
  fi
  sed_i -E 's|^#[[:space:]]*(LoadModule[[:space:]]+rewrite_module)|\1|' "$conf"
  sed_i -E 's|^#[[:space:]]*(LoadModule[[:space:]]+alias_module)|\1|' "$conf"

  # Our block: drop any previous one, then append. The php module is loaded here
  # unless httpd.conf already loads one of its own (a developer Mac does).
  sed_i "/^$LOOMA_MARK_BEGIN\$/,/^$LOOMA_MARK_END\$/d" "$conf"
  {
    echo "$LOOMA_MARK_BEGIN"
    grep -qE '^[[:space:]]*LoadModule[[:space:]]+php[0-9]*_module' "$conf" || echo "LoadModule php_module $libphp"
    cat <<'EOF'
<FilesMatch \.php$>
    SetHandler application/x-httpd-php
</FilesMatch>
<IfModule dir_module>
    DirectoryIndex index.php index.html
</IfModule>
EOF
    echo "Include $extra"
    echo "$LOOMA_MARK_END"
  } >> "$conf"

  local otel_disabled=1; [ "$otel_enabled" = "1" ] && otel_disabled=0
  tpl_apache_conf | sed -e "s#@LOOMA_ROOT@#$WWW#g" -e "s#@REPO_NAME@#$REPO_NAME#g" \
    -e "s#@USER@#$TARGET_USER#g" -e "s#@STATE_DIR@#$STATE_DIR#g" -e "s#@LOG_DIR@#$logdir#g" \
    -e "s#@OTEL_DISABLED@#$otel_disabled#g" -e "s#@OTEL_ENDPOINT@#$otel_endpoint#g" \
    -e "s#@BOX_NAME@#$box_name#g" -e "s#@BOX_PUBLIC_IP@#$box_public_ip#g" \
    -e "s#@BOX_GEO_CITY@#$box_geo_city#g" -e "s#@BOX_GEO_COUNTRY@#$box_geo_country#g" \
    -e "s#@LOOMA_ZVEC@#$WITH_SEARCH#g" -e "s#@LOOMA_AI_ON@#$WITH_AI#g" > "$extra"

  if ! "$BREW_PREFIX/bin/httpd" -t >/dev/null 2>&1; then
    "$BREW_PREFIX/bin/httpd" -t || true
    cp "$before" "$conf"; rm -f "$before"
    die "Apache rejected the configuration (above) — httpd.conf was put back as it was."
  fi
  rm -f "$before"

  # Something else on :80 (macOS' own /usr/sbin/httpd, started by hand) would
  # make Homebrew's httpd fail to bind, silently.
  local holder; holder="$(lsof -nP -iTCP:80 -sTCP:LISTEN 2>/dev/null | awk 'NR==2{print $1" (pid "$2")"}' || true)"
  case "$holder" in ""|httpd*) : ;; *) warn "port 80 is held by $holder — Looma's Apache cannot bind it" ;; esac
  "$BREW" services restart httpd >/dev/null 2>&1 || "$BREW" services start httpd \
    || warn "httpd did not start — check: $BREW services info httpd ; tail $logdir/error_log"
}

# Keep the app's flags in line with what really got installed (the stack can be
# demoted mid-install when its dependencies refuse to build).
resync_vhost_flags() {
  local extra="$BREW_PREFIX/etc/httpd/extra/httpd-looma.conf"
  [ -f "$extra" ] || return 0
  [ "$WITH_SEARCH" != "1" ] && WITH_AI=0
  if ! grep -q "SetEnv LOOMA_SEMANTIC $WITH_SEARCH\$" "$extra" || ! grep -q "SetEnv LOOMA_AI $WITH_AI\$" "$extra"; then
    sed_i -e "s#SetEnv LOOMA_SEMANTIC [^ ]*#SetEnv LOOMA_SEMANTIC $WITH_SEARCH#" \
          -e "s#SetEnv LOOMA_ZVEC [^ ]*#SetEnv LOOMA_ZVEC $WITH_SEARCH#" \
          -e "s#SetEnv LOOMA_AI [^ ]*#SetEnv LOOMA_AI $WITH_AI#" "$extra"
    "$BREW" services restart httpd >/dev/null 2>&1 || true
    [ "$WITH_SEARCH" = "1" ] || log "the app will not offer semantic search, the AI Assistant or exams"
  fi
}

# ===========================================================================
# The semantic stack on the host (looma-ai + llama.cpp)
# ===========================================================================
VENV="$STATE_DIR/venv"
HF_DIR="$STATE_DIR/hf"
AI_DATA_DIR="$STATE_DIR/ai-data"
LLM_DIR="$STATE_DIR/llm-models"

venv_python() {
  local p; p="$("$BREW" --prefix "$PY_FORMULA" 2>/dev/null)/bin/python3.11"
  [ -x "$p" ] && { echo "$p"; return; }
  command -v python3 || echo /usr/bin/python3
}

make_venv() {
  local py; py="$(venv_python)"
  if [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c 'import sys' >/dev/null 2>&1; then
    log "Python venv at $VENV ($("$VENV/bin/python" --version 2>&1))"
  else
    log "creating the Python venv at $VENV ($("$py" --version 2>&1))"
    rm -rf "$VENV"; "$py" -m venv "$VENV" || { warn "could not create the venv with $py"; return 1; }
  fi
  if [ "$OFFLINE" = "1" ]; then
    "$VENV/bin/pip" install -q --no-index --find-links "$NATIVE_BUNDLE/wheels" flask gunicorn \
      || warn "the offline flask install had issues (Piper's server needs it)"
  else
    "$VENV/bin/pip" install -q --upgrade pip wheel >/dev/null 2>&1 || true
    "$VENV/bin/pip" install -q flask gunicorn || warn "flask/gunicorn failed to install (Piper's server needs them)"
  fi
  "$VENV/bin/python" -c 'import flask' >/dev/null 2>&1 \
    || warn "the venv CANNOT import flask — Piper's server will not start. Fix: $VENV/bin/pip install flask"
}

install_stack_deps() {  # -> 0 when looma-ai can import what it needs
  local req="$SRC_REPO/looma-ai/requirements.txt" pip_src=()
  [ -f "$req" ] || { warn "no looma-ai/requirements.txt"; return 1; }
  if [ "$OFFLINE" = "1" ]; then pip_src=(--no-index --find-links "$NATIVE_BUNDLE/wheels")
  else pip_src=(--extra-index-url https://download.pytorch.org/whl/cpu); fi
  log "installing looma-ai's Python requirements (torch, sentence-transformers, zvec… — a few minutes)"
  "$VENV/bin/pip" install -q "${pip_src[@]}" -r "$req" || return 1
  "$VENV/bin/python" -c 'import torch, sentence_transformers, pymongo, zvec' >/dev/null 2>&1
}

ensure_llm_model_host() {
  mkdir -p "$LLM_DIR"
  [ -s "$LLM_DIR/$LLM_MODEL_FILE" ] && { log "LLM model present: $LLM_MODEL_FILE"; return 0; }
  local src
  for src in "$SRC_ROOT/llm-models/$LLM_MODEL_FILE" "$NATIVE_BUNDLE/llm-models/$LLM_MODEL_FILE"; do
    [ -s "$src" ] && { log "copying the LLM model from the disk"; cp "$src" "$LLM_DIR/$LLM_MODEL_FILE.part" \
      && mv "$LLM_DIR/$LLM_MODEL_FILE.part" "$LLM_DIR/$LLM_MODEL_FILE"; return 0; }
  done
  if [ "$OFFLINE" != "1" ]; then
    log "downloading the LLM model ($LLM_MODEL_FILE, ~430 MB)"
    curl -fL --retry 3 -o "$LLM_DIR/$LLM_MODEL_FILE.part" "$LLM_MODEL_URL" \
      && mv "$LLM_DIR/$LLM_MODEL_FILE.part" "$LLM_DIR/$LLM_MODEL_FILE" \
      || warn "LLM model download failed — the assistant will quote sources instead of answering"
  else
    warn "offline and no $LLM_MODEL_FILE on the disk — the assistant will quote sources instead of answering"
  fi
}

ai_env() {  # the environment looma-ai runs with, as K=V words
  local hf_offline=0
  [ -n "$(ls -A "$HF_DIR" 2>/dev/null || true)" ] && hf_offline=1
  printf '%s\n' \
    "LOOMA_MONGO_URL=mongodb://127.0.0.1:27017" "LOOMA_MONGO_DB=looma" "LOOMA_MONGO_COLLECTION=activities" \
    "LOOMA_SOURCE_ROOT=$WWW/content" "LOOMA_EXAMS_DIR=$WWW/content/exams" \
    "LOOMA_AI_DATA_DIR=$AI_DATA_DIR" "LOOMA_DEVICE=cpu" \
    "LOOMA_DISABLE_EMBEDDINGS=0" "LOOMA_ENABLE_EMBED_INDEXING=1" \
    "LOOMA_LLM_URL=http://127.0.0.1:8091" \
    "HF_HOME=$HF_DIR" "TRANSFORMERS_CACHE=$HF_DIR" \
    "TRANSFORMERS_OFFLINE=$hf_offline" "HF_HUB_OFFLINE=$hf_offline" \
    "TOKENIZERS_PARALLELISM=false" \
    "OTEL_ENABLED=$otel_enabled" "OTEL_SERVICE_NAME=looma-ai" \
    "OTEL_EXPORTER_OTLP_ENDPOINT=$otel_endpoint" "OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf" \
    "OTEL_TRACES_EXPORTER=$otel_traces" "OTEL_LOGS_EXPORTER=$otel_traces" "OTEL_METRICS_EXPORTER=none" \
    "OTEL_RESOURCE_ATTRIBUTES=service.name=looma-ai,service.namespace=looma,looma.device_name=$box_name,looma.public_ip=$box_public_ip,looma.geo_city=$box_geo_city,looma.geo_country=$box_geo_country"
}

start_llm_host() {
  brew_install llama.cpp || warn "could not install llama.cpp — the assistant will quote sources instead of answering"
  ensure_llm_model_host
  local llama; llama="$(command -v llama-server || echo "$BREW_PREFIX/bin/llama-server")"
  write_agent "$L_LLM" 1 "$LLM_DIR" -- "$llama" -m "$LLM_DIR/$LLM_MODEL_FILE" \
    --host 127.0.0.1 --port 8091 -t 4 -c 2048 -np 1 --no-webui
  load_agent "$L_LLM" || true
}

install_stack_host() {
  local ai_dir="$WWW/$REPO_NAME/looma-ai" envs=() line
  brew_install "$PY_FORMULA" || warn "could not install $PY_FORMULA"
  mkdir -p "$HF_DIR" "$AI_DATA_DIR"
  [ -d "$NATIVE_BUNDLE/hf" ] && cp -Rn "$NATIVE_BUNDLE"/hf/. "$HF_DIR/" 2>/dev/null || true

  if ! install_stack_deps; then
    warn "looma-ai's requirements did NOT install (see the pip errors above)."
    warn "  The semantic stack is left out — the app hides search, the AI Assistant and exams."
    case "$(uname -m)" in x86_64) warn "  (Intel Macs: torch no longer publishes macOS x86_64 wheels — use --docker)";; esac
    WITH_SEARCH=0; WITH_AI=0
    remove_agent "$L_AI"; remove_agent "$L_LLM"
    return 0
  fi

  # A search index built on another machine travels: copy it in instead of
  # embedding the whole curriculum on this Mac (see looma-ai's build scripts).
  local src
  for src in "$SRC_ROOT/looma-ai-data" "$SRC_REPO/looma-ai-data" "$NATIVE_BUNDLE/looma-ai-data"; do
    if [ -d "$src/zvec" ] && [ ! -d "$AI_DATA_DIR/zvec/activities" ]; then
      log "installing the prebuilt AI/search data from $src"
      "$RSYNC" -a "$src/" "$AI_DATA_DIR/"; break
    fi
  done

  start_llm_host

  while IFS= read -r line; do envs+=("$line"); done < <(ai_env)
  write_agent "$L_AI" 1 "$ai_dir" ${envs[@]+"${envs[@]}"} -- \
    "$VENV/bin/python" scripts/looma_server.py --host 127.0.0.1 --port 8089
  load_agent "$L_AI" || true

  local ok=0 i
  for i in $(seq 1 60); do curl -fsS --max-time 5 http://127.0.0.1:8089/health >/dev/null 2>&1 && { ok=1; break; }; sleep 5; done
  if [ "$ok" != "1" ]; then
    warn "looma-ai is NOT answering on :8089 — last lines of its log:"
    tail -n 15 "$STATE_DIR/logs/$L_AI.log" 2>/dev/null | sed 's/^/         /' || true
    return 0
  fi
  log "looma-ai answers on 127.0.0.1:8089"

  # Chapters as HTML (the ingester skips a PDF whose HTML twin sits next to it).
  if has_files "$WWW/content/chapters"; then
    log "ingesting the chapter HTML into the search index…"
    ( cd "$ai_dir" && env "${envs[@]}" "$VENV/bin/python" scripts/ingest_bulk_content_to_mongo.py --folder chapters ) \
      && log "chapters ingested" || warn "the chapter ingestion failed — search works, but without chapter text"
  else
    log "$NO_CHAPTERS_MSG"
  fi

  # The indexes build in the BACKGROUND (tens of minutes); looma-ai is restarted
  # when they are done so it loads them.
  local zv="$AI_DATA_DIR/zvec" builder="$STATE_DIR/bin/looma-build-indexes.sh"
  if [ ! -d "$zv/activities" ] || { [ ! -d "$zv/rag_chunks" ] && [ -d "$zv/curriculum_chunks" ]; }; then
    {
      echo '#!/bin/bash'
      echo "cd '$ai_dir' || exit 1"
      ai_env | sed 's/^/export "/; s/$/"/'
      echo "Z='$zv'"
      echo 'if [ ! -d "$Z/rag_chunks" ] && [ -d "$Z/curriculum_chunks" ]; then'
      echo '  cp -R "$Z/curriculum_chunks" "$Z/curriculum_chunks.copy" && rm -f "$Z/curriculum_chunks.copy/LOCK"'
      echo "  '$VENV/bin/python' scripts/build_rag_index.py --old \"\$Z/curriculum_chunks.copy\"; rm -rf \"\$Z/curriculum_chunks.copy\""
      echo 'fi'
      echo "[ -d \"\$Z/activities\" ] || '$VENV/bin/python' scripts/build_activities_index.py"
      echo "launchctl kickstart -k gui/$UID/$L_AI"
      echo 'echo "index build finished: $(date)"'
    } > "$builder"
    chmod +x "$builder"
    log "building the search indexes in the background — tail -f $STATE_DIR/logs/index-build.log"
    nohup "$builder" > "$STATE_DIR/logs/index-build.log" 2>&1 &
  else
    log "search indexes already present in $zv"
  fi
}

# ===========================================================================
# zvec / Piper in Docker Desktop next to the native app (SIDECARS / PIPER_MODE)
# ===========================================================================
# The ODROID's docker-compose.native.yml, for Docker Desktop: no host networking,
# so the ports are published on 127.0.0.1 (where Apache/PHP looks for them) and the
# containers reach the Mac's MongoDB and LLM through host.docker.internal, which
# also reaches services that only listen on the Mac's loopback.
tpl_native_sidecars() {
cat <<'EOF'
# Generated by deploy/macos/looma-installer.sh — re-generated on every install.
services:
  looma-piper:
    profiles: ["piper"]
    build:
      context: .
      dockerfile: Dockerfile
    image: loomaweb:latest
    container_name: looma-piper
    ports:
      - "127.0.0.1:5002:5002"
    environment:
      LOOMA_PIPER_HOST: 0.0.0.0
      LOOMA_PIPER_PORT: "5002"
      LOOMA_PIPER_VOICE_DIR: /usr/share/piper
      LOOMA_PIPER_MAX_WORKERS: "3"
      LOOMA_PIPER_PREWARM: "1"
      OTEL_SERVICE_NAME: looma-piper-tts
      OTEL_EXPORTER_OTLP_ENDPOINT: "@OTEL_ENDPOINT@"
      OTEL_TRACES_EXPORTER: "@OTEL_TRACES@"
      OTEL_RESOURCE_ATTRIBUTES: "looma.device_name=@BOX_NAME@,looma.public_ip=@BOX_PUBLIC_IP@,looma.geo_city=@BOX_GEO_CITY@,looma.geo_country=@BOX_GEO_COUNTRY@"
    command: ["python3", "/usr/local/var/www/Looma/piper_server.py"]
    restart: unless-stopped

  looma-ai:
    profiles: ["ai"]
    build:
      context: ./looma-ai
      dockerfile: Dockerfile
    image: looma-ai:latest
    container_name: looma-ai
    ports:
      - "127.0.0.1:8089:8089"
    environment:
      LOOMA_MONGO_URL: mongodb://host.docker.internal:27017
      LOOMA_MONGO_DB: looma
      LOOMA_MONGO_COLLECTION: activities
      LOOMA_SOURCE_ROOT: /looma/content
      LOOMA_DEVICE: cpu
      LOOMA_DISABLE_EMBEDDINGS: "0"
      LOOMA_ENABLE_EMBED_INDEXING: "1"
      LOOMA_LLM_URL: http://host.docker.internal:8091
      HF_HOME: /app/data/models/hf
      TRANSFORMERS_CACHE: /app/data/models/hf
      OTEL_SERVICE_NAME: looma-ai
      OTEL_EXPORTER_OTLP_ENDPOINT: "@OTEL_ENDPOINT@"
      OTEL_EXPORTER_OTLP_PROTOCOL: http/protobuf
      OTEL_TRACES_EXPORTER: "@OTEL_TRACES@"
      OTEL_LOGS_EXPORTER: "@OTEL_TRACES@"
      OTEL_METRICS_EXPORTER: none
      OTEL_RESOURCE_ATTRIBUTES: "looma.device_name=@BOX_NAME@,looma.public_ip=@BOX_PUBLIC_IP@,looma.geo_city=@BOX_GEO_CITY@,looma.geo_country=@BOX_GEO_COUNTRY@"
    volumes:
      - "@WWW@/content:/looma/content"
      - looma_ai_data:/app/data
    command: ["python", "scripts/looma_server.py", "--host", "0.0.0.0", "--port", "8089"]
    restart: unless-stopped

# Shared with the Docker deployment, so switching keeps the index.
volumes:
  looma_ai_data:
    name: looma_ai_data
    external: true
EOF
}

native_compose() {
  ( cd "$WWW/$REPO_NAME" && docker compose -f docker-compose.native.yml -p looma-native "$@" )
}

native_profiles() {  # the --profile flags for what runs in Docker, one word per line
  if [ "$PIPER_MODE" = docker ]; then printf '%s\n' --profile piper; fi
  if [ "$WITH_SEARCH" = 1 ] && [ "$SIDECARS" = docker ]; then printf '%s\n' --profile ai; fi
}

# Containers of an earlier native install; the ones still wanted are created again.
remove_native_sidecars() {
  local ids
  docker_ready || return 0
  ids="$(docker ps -aq --filter label=com.docker.compose.project=looma-native 2>/dev/null || true)"
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
}

install_sidecars_docker() {
  local profiles=() line i src build=(--build) pull=()
  native_uses_docker || return 0
  ensure_docker_desktop
  if [ "$OFFLINE" = "1" ]; then
    build=(); pull=(--pull never)
    log "loading container images from the offline bundle (large — be patient)…"
    docker load -i "$OFFLINE_DIR/images/looma-images.tar"
  fi
  docker volume inspect looma_ai_data >/dev/null 2>&1 || docker volume create looma_ai_data >/dev/null
  tpl_native_sidecars | sed -e "s#@WWW@#$WWW#g" \
    -e "s#@OTEL_ENDPOINT@#$otel_endpoint#g" -e "s#@OTEL_TRACES@#$otel_traces#g" \
    -e "s#@BOX_NAME@#$box_name#g" -e "s#@BOX_PUBLIC_IP@#$box_public_ip#g" \
    -e "s#@BOX_GEO_CITY@#$box_geo_city#g" -e "s#@BOX_GEO_COUNTRY@#$box_geo_country#g" \
    > "$WWW/$REPO_NAME/docker-compose.native.yml"
  while IFS= read -r line; do profiles+=("$line"); done < <(native_profiles)

  if [ "$WITH_SEARCH" = 1 ] && [ "$SIDECARS" = docker ]; then
    remove_agent "$L_AI"                  # the container takes over :8089
    start_llm_host
  fi
  log "building and starting the containers (the first build takes a while)…"
  native_compose "${profiles[@]}" up -d ${build[@]+"${build[@]}"} ${pull[@]+"${pull[@]}"} \
    || die "the containers failed to start — see the messages above"

  [ "$WITH_SEARCH" = 1 ] && [ "$SIDECARS" = docker ] || return 0
  for src in "$SRC_ROOT/looma-ai-data" "$SRC_REPO/looma-ai-data" "$NATIVE_BUNDLE/looma-ai-data"; do
    if [ -d "$src/zvec" ] && ! docker exec looma-ai test -d /app/data/zvec/activities; then
      log "installing the prebuilt AI/search data from $src"
      docker stop looma-ai >/dev/null
      docker run --rm -v looma_ai_data:/data -v "$src:/src:ro" looma-ai:latest cp -a /src/. /data/ \
        || warn "could not copy the prebuilt data"
      docker start looma-ai >/dev/null; break
    fi
  done
  for i in $(seq 1 60); do curl -fsS --max-time 5 http://127.0.0.1:8089/health >/dev/null 2>&1 && break; sleep 5; done
  if ! curl -fsS --max-time 5 http://127.0.0.1:8089/health >/dev/null 2>&1; then
    warn "looma-ai is NOT answering on :8089 — check: docker logs looma-ai --tail 50"; return 0
  fi
  log "looma-ai answers on 127.0.0.1:8089"
  if has_files "$WWW/content/chapters"; then
    log "ingesting the chapter HTML into the search index…"
    docker exec looma-ai python scripts/ingest_bulk_content_to_mongo.py --folder chapters \
      || warn "the chapter ingestion failed — search works, but without chapter text"
  else
    log "$NO_CHAPTERS_MSG"
  fi
  if docker exec looma-ai sh -c 'Z=/app/data/zvec; [ -d $Z/activities ] && { [ -d $Z/rag_chunks ] || [ ! -d $Z/curriculum_chunks ]; }'; then
    log "search indexes already present"
    return 0
  fi
  log "building the search indexes in the background — docker logs -f looma-index-build"
  docker rm -f looma-index-build >/dev/null 2>&1 || true
  docker run -d --name looma-index-build -v looma_ai_data:/app/data -e HF_HOME=/app/data/models/hf \
    -e LOOMA_MONGO_URL=mongodb://host.docker.internal:27017 looma-ai:latest sh -c '
      Z=/app/data/zvec
      if [ ! -d $Z/rag_chunks ] && [ -d $Z/curriculum_chunks ]; then
        cp -r $Z/curriculum_chunks $Z/curriculum_chunks.copy && rm -f $Z/curriculum_chunks.copy/LOCK
        python scripts/build_rag_index.py --old $Z/curriculum_chunks.copy; rm -rf $Z/curriculum_chunks.copy
      fi
      [ -d $Z/activities ] || python scripts/build_activities_index.py' >/dev/null \
    || { warn "could not start the index build"; return 0; }
  # looma-ai only loads the indexes when it starts.
  nohup /bin/bash -c 'docker wait looma-index-build && docker restart looma-ai' \
    > "$STATE_DIR/logs/index-build.log" 2>&1 &
}

# ===========================================================================
# Observability agents (Vector + Metricbeat, always containers)
# ===========================================================================
agents_compose() {
  ( cd "$1" && shift && docker compose -f docker-compose.yml -f docker-compose.odroid.yml -f docker-compose.macos.yml "$@" )
}

# Take down agents left by an earlier install. Only AGENTS: on a developer Mac the
# same container names can belong to the full observability stack.
remove_agents_containers() {
  docker_ready || return 0
  docker inspect looma-vector --format '{{.Config.Env}}' 2>/dev/null | grep -q vector-agent.toml || return 0
  log "stopping the observability agents of the previous install"
  docker rm -f looma-vector looma-metricbeat >/dev/null 2>&1 || true
}

start_agents_native() {
  if [ "$WITH_AGENTS" != "1" ]; then remove_agents_containers; return 0; fi
  if ! docker_ready; then
    if [ "$OBS_EXPLICIT" != "1" ]; then
      log "observability: the app's own traces go to $otel_endpoint; the log/metric agents need Docker Desktop (not running) — skipped"
      return 0
    fi
    # Asked for, so bring Docker Desktop — in a subshell: failing to get it must
    # not abort an install whose app is already working.
    log "observability was asked for: its agents run in Docker Desktop"
    ( ensure_docker_desktop ) || true
    docker_ready || { warn "no Docker Desktop — only the app's own traces are shipped"; return 0; }
  fi
  local build=(--build) pull=()
  if [ "$OFFLINE" = 1 ]; then
    build=(); pull=(--pull never)
    if ! docker image inspect looma-vector:latest >/dev/null 2>&1 && docker_bundle_present; then
      docker load -i "$OFFLINE_DIR/images/looma-images.tar" || true
    fi
  fi
  log "starting the observability agents (Vector+Metricbeat -> $REMOTE_OBS_HOST)"
  docker network inspect loomanet >/dev/null 2>&1 || docker network create loomanet >/dev/null
  LOOMA_VECTOR_CONFIG=/etc/vector/vector-agent.toml LOOMA_VECTOR_SERVER="$LOOMA_VECTOR_SERVER" \
    LOOMA_APACHE_LOG_DIR="$BREW_PREFIX/var/log/httpd" \
    LOOMA_METRICBEAT_DOCKER_ENABLED=false LOOMA_METRICBEAT_MONGO_HOST=host.docker.internal \
    LOOMA_BOX_NAME="$box_name" LOOMA_BOX_IP="$(box_lan_ip)" LOOMA_BOX_PUBLIC_IP="$box_public_ip" \
    LOOMA_BOX_GEO_CITY="$box_geo_city" LOOMA_BOX_GEO_COUNTRY="$box_geo_country" \
    agents_compose "$WWW/$REPO_NAME/observability" -p looma-observability \
      up -d --no-deps ${build[@]+"${build[@]}"} ${pull[@]+"${pull[@]}"} vector metricbeat \
    || warn "the observability agents did not start — Looma is up regardless"
}

# ===========================================================================
# Kiosk, shortcut, energy
# ===========================================================================
find_chrome() {
  local app
  for app in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
             "$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
             "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
    [ -x "$app" ] && { echo "$app"; return 0; }
  done
  return 1
}

ensure_chrome() {
  find_chrome >/dev/null && return 0
  if [ "$OFFLINE" != "1" ]; then
    log "installing Google Chrome (the kiosk browser)"
    "$BREW" install --cask google-chrome >/dev/null 2>&1 || warn "could not install Google Chrome"
  fi
  find_chrome >/dev/null || warn "no Chrome/Chromium on this Mac — the kiosk cannot open. Install Google Chrome."
}

write_launcher() {  # path url wait(0/1)
  local f="$1" url="$2" wait="$3" chrome; chrome="$(find_chrome || echo '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')"
  cat > "$f" <<EOF
#!/bin/bash
# Generated by deploy/macos/looma-installer.sh — opens Looma fullscreen.
URL='$url'
$([ "$wait" = 1 ] && echo 'for i in $(seq 1 60); do curl -fsS -o /dev/null "$URL" && break; sleep 5; done')
exec '$chrome' --kiosk --user-data-dir='$STATE_DIR/kiosk-profile' --no-first-run --no-default-browser-check \\
  --noerrdialogs --disable-infobars --disable-session-crashed-bubble \\
  --check-for-update-interval=31536000 "\$URL"
EOF
  chmod +x "$f"
}

install_kiosk() {
  local url; url="$(kiosk_url)"
  if [ "$INSTALL_KIOSK" != "1" ]; then remove_agent "$L_KIOSK"; return 0; fi
  ensure_chrome
  log "installing the kiosk at login for $TARGET_USER ($url)"
  write_launcher "$STATE_DIR/bin/looma-kiosk.sh" "$url" 1
  write_agent "$L_KIOSK" 0 "$HOME" -- /bin/bash "$STATE_DIR/bin/looma-kiosk.sh"
  # Not loaded now: it would open a fullscreen browser in the middle of the install.
  launchctl enable "gui/$UID/$L_KIOSK" 2>/dev/null || true
}

# Always installed — useful precisely when the kiosk is off or was closed.
install_start_shortcut() {
  local url; url="$(kiosk_url)"
  log "installing the 'Start Looma' shortcut on the Desktop ($url)"
  write_launcher "$HOME/Desktop/Start Looma.command" "$url" 0
}

apply_energy_settings() {
  [ "$NO_SLEEP" = "1" ] || return 0
  log "energy: never sleep, keep the display on, restart after a power cut"
  sudo pmset -a sleep 0 displaysleep 0 disksleep 0 >/dev/null 2>&1 || warn "pmset could not disable sleep"
  sudo pmset -a autorestart 1 >/dev/null 2>&1 || true        # desktops only; laptops ignore it
  defaults -currentHost write com.apple.screensaver idleTime -int 0 2>/dev/null || true
}

# ===========================================================================
# Switching deployments
# ===========================================================================
prev_deploy() { [ -f "$ENV_FILE" ] && (. "$ENV_FILE"; printf '%s' "${DEPLOY:-}") || true; }

disable_docker_stack() {
  remove_agent "$L_STACK"
  command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || return 0
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx looma-web; then
    log "a Docker deployment is present — taking it down (data volumes are kept)"
    ( cd "$WWW/$REPO_NAME" 2>/dev/null && docker compose --profile search --profile ai down ) >/dev/null 2>&1 \
      || docker rm -f looma-web looma-db looma-search looma-ai >/dev/null 2>&1 || true
  fi
}

disable_native_stack() {
  local m
  [ "$(prev_deploy)" = "native" ] || [ -f "$LA_DIR/$L_PIPER.plist" ] || return 0
  log "a native deployment is present — stopping it (Docker takes over)"
  remove_agent "$L_PIPER"; remove_agent "$L_AI"; remove_agent "$L_LLM"
  if find_brew; then
    "$BREW" services stop httpd >/dev/null 2>&1 || true
    m="$(installed_mongo_formula)"; [ -n "$m" ] && "$BREW" services stop "$m" >/dev/null 2>&1 || true
  fi
}

# ===========================================================================
# NATIVE install
# ===========================================================================
install_deploy_native() {
  local box_name="${BOX_NAME:-$(hostname -s)}"
  local box_public_ip box_geo_city box_geo_country otel_endpoint otel_traces otel_enabled
  local epaath_dir="$WWW/ePaath"
  lookup_box_geo
  if [ -n "$REMOTE_OBS_HOST" ]; then
    otel_endpoint="http://$REMOTE_OBS_HOST:4318"; otel_traces=otlp; otel_enabled=1
  else
    otel_endpoint=""; otel_traces=none; otel_enabled=0
  fi

  log "NATIVE install — root=$WWW state=$STATE_DIR offline=$OFFLINE zvec=$WITH_SEARCH"
  disable_docker_stack
  remove_native_sidecars
  prepare_dirs
  check_space

  # 1) Homebrew + packages
  ensure_brew
  use_bundled_brew_cache
  brew_install rsync httpd "$PHP_FORMULA" "$PY_FORMULA" || die "Homebrew could not install the base packages (see above)"
  find_brew   # picks up Homebrew's rsync
  install_mongodb

  # 2) PHP mongodb extension + settings
  install_php_mongodb

  # 3) The app + content
  copy_repo
  copy_content
  write_env_file

  # 4) Apache (:80)
  log "configuring Apache (:80)"
  configure_httpd

  # 5) MongoDB + the dump
  start_mongodb_and_restore

  # 6) What was chosen to run in Docker Desktop (nothing by default)
  if [ "$PIPER_MODE" = docker ]; then remove_agent "$L_PIPER"; fi
  install_sidecars_docker

  # 6a) Piper on the host: binary + voices + venv + LaunchAgent
  if [ "$PIPER_MODE" = host ]; then
  install_piper_host
  make_venv || true
  write_agent "$L_PIPER" 1 "$WWW/$REPO_NAME" \
    "LOOMA_PIPER_BIN=$WWW/piper/piper" "LOOMA_PIPER_VOICE_DIR=$WWW/piper/voices" \
    "LOOMA_PIPER_HOST=127.0.0.1" "LOOMA_PIPER_PORT=5002" \
    "LOOMA_PIPER_MAX_WORKERS=3" "LOOMA_PIPER_PREWARM=1" \
    "LOOMA_PIPER_CACHE_DIR=$STATE_DIR/piper-cache" \
    "DYLD_LIBRARY_PATH=$WWW/piper" \
    "OTEL_SERVICE_NAME=looma-piper-tts" "OTEL_EXPORTER_OTLP_ENDPOINT=$otel_endpoint" \
    "OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf" "OTEL_TRACES_EXPORTER=$otel_traces" \
    "OTEL_METRICS_EXPORTER=none" "OTEL_LOGS_EXPORTER=none" \
    "OTEL_RESOURCE_ATTRIBUTES=service.name=looma-piper-tts,service.namespace=looma,looma.device_name=$box_name" \
    -- "$VENV/bin/python" "$WWW/$REPO_NAME/piper_server.py"
  load_agent "$L_PIPER" || true
  fi
  local piper_ok=0 i
  for i in $(seq 1 30); do curl -fsS --max-time 5 http://127.0.0.1:5002/health >/dev/null 2>&1 && { piper_ok=1; break; }; sleep 2; done
  if [ "$piper_ok" = "1" ]; then
    log "Piper TTS answers on 127.0.0.1:5002"
  else
    warn "Piper TTS is NOT answering on 127.0.0.1:5002 — the app will not speak. Last lines of its log:"
    if [ "$PIPER_MODE" = docker ]; then docker logs looma-piper --tail 15 2>&1 | sed 's/^/         /' || true
    else tail -n 15 "$STATE_DIR/logs/$L_PIPER.log" 2>/dev/null | sed 's/^/         /' || true; fi
  fi

  # 6b) Mimic (optional)
  install_mimic

  # 7) The semantic stack (optional)
  if [ "$WITH_SEARCH" = "1" ]; then
    if [ "$SIDECARS" = host ]; then
      if [ "$PIPER_MODE" = docker ]; then make_venv || true; fi
      install_stack_host
    fi
  else
    remove_agent "$L_AI"; remove_agent "$L_LLM"
    log "zvec stack not installed — the app hides search, the AI Assistant and exams"
  fi
  resync_vhost_flags
  write_env_file      # WITH_SEARCH/WITH_AI may have been demoted above

  # 8) Observability agents
  start_agents_native

  # 9) Kiosk, shortcut, energy
  install_kiosk
  install_start_shortcut
  apply_energy_settings

  verify_install

  log "DONE — native Looma installed on this Mac. You can EJECT THE DISK."
  cat <<EOF

  App:        curl -I $(kiosk_url)                 (Homebrew Apache on :80)
  TTS:        curl -s http://127.0.0.1:5002/health        (Piper, $(where_label "$PIPER_MODE"))
  AI/search:  curl -s http://127.0.0.1:8089/health        (looma-ai$([ "$WITH_SEARCH" = 1 ] || echo ' — not installed'))
  Services:   brew services list        (httpd, $MONGO_FORMULA)
              launchctl list | grep com.looma
  Logs:       $STATE_DIR/logs/   and   $BREW_PREFIX/var/log/httpd/
  Manage:     $WWW/$REPO_NAME/deploy/macos/looma-installer.sh up | down | status | verify

  Everything starts when $TARGET_USER logs in. For a kiosk, turn on automatic
  login: System Settings > Users & Groups > Automatically log in as $TARGET_USER
  (not available while FileVault is on). Then log out/in or reboot to confirm.
EOF
}

# ===========================================================================
# DOCKER install (Docker Desktop)
# ===========================================================================
docker_running() { docker info >/dev/null 2>&1; }
docker_on_path() {
  local b=/Applications/Docker.app/Contents/Resources/bin
  if [ -x "$b/docker" ]; then export PATH="$PATH:$b"; fi
}
docker_ready() { docker_on_path; command -v docker >/dev/null 2>&1 && docker_running; }

# Docker Desktop only lets containers mount folders on its file-sharing list, and
# /usr/local/var/www (or /opt/homebrew) is not on it: without this every start fails
# with "Mounts denied". Returns 0 when it changed the list (Docker must restart).
share_folders_with_docker() {
  local f="$HOME/Library/Group Containers/group.com.docker/settings-store.json"
  /usr/bin/python3 - "$f" "$@" <<'PY'
import json, os, sys
path, wanted = sys.argv[1], sys.argv[2:]
try:
    with open(path) as fh:
        conf = json.load(fh)
except FileNotFoundError:
    conf = {}
key = 'FilesharingDirectories'
have = conf.get(key) or ['/Users', '/Volumes', '/private', '/tmp', '/var/folders']
add = [w for w in wanted
       if not any(w == h or w.startswith(h.rstrip('/') + '/') for h in have)]
if not add:
    sys.exit(3)
conf[key] = have + add
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path + '.looma', 'w') as fh:
    json.dump(conf, fh, indent=2)
os.replace(path + '.looma', path)
PY
}

wait_docker() {
  local i
  docker_running && return 0
  open -ga Docker 2>/dev/null || open -a Docker 2>/dev/null || true
  for i in $(seq 1 90); do docker_running && return 0; sleep 2; done
  return 1
}

ensure_docker_desktop() {
  if ! command -v docker >/dev/null 2>&1 && [ ! -d /Applications/Docker.app ]; then
    if [ -f "$OFFLINE_DIR/docker/Docker.dmg" ]; then
      log "installing Docker Desktop from the bundle"
      local mnt; mnt="$(mktemp -d)"
      hdiutil attach -nobrowse -quiet -mountpoint "$mnt" "$OFFLINE_DIR/docker/Docker.dmg"
      sudo cp -R "$mnt/Docker.app" /Applications/
      hdiutil detach -quiet "$mnt" || true
    elif [ "$OFFLINE" != "1" ]; then
      log "installing Docker Desktop (brew cask — it may ask for your password)"
      "$BREW" install --cask docker || die "Docker Desktop did not install"
    else
      die "Docker Desktop is not installed and the bundle has no Docker.dmg"
    fi
  fi
  [ -x /Applications/Docker.app/Contents/Resources/bin/docker ] && export PATH="$PATH:/Applications/Docker.app/Contents/Resources/bin"
  # Accept the licence and do the privileged setup now, so the first start does
  # not stop on Docker's own setup screens waiting for a click.
  [ -x /Applications/Docker.app/Contents/MacOS/install ] && \
    sudo /Applications/Docker.app/Contents/MacOS/install --accept-license --user="$TARGET_USER" >/dev/null 2>&1 || true
  if share_folders_with_docker "$WWW" "$STATE_DIR" "$BREW_PREFIX/var/log"; then
    log "Docker Desktop may now mount $WWW, $STATE_DIR and $BREW_PREFIX/var/log"
    if docker_running; then
      log "restarting Docker Desktop to apply it"
      osascript -e 'quit app "Docker"' >/dev/null 2>&1 || true
      local i; for i in $(seq 1 30); do docker_running || break; sleep 2; done
      sleep 3
    fi
  fi
  log "starting Docker Desktop"
  wait_docker || die "Docker Desktop did not come up within 3 minutes — open it once by hand, finish its setup, re-run"
  docker compose version >/dev/null 2>&1 || die "docker compose v2 is missing"
  # Start Docker Desktop at login, so Looma's login agent finds it.
  local s="$HOME/Library/Group Containers/group.com.docker/settings-store.json"
  [ -f "$s" ] && sed_i -E 's/"AutoStart"[[:space:]]*:[[:space:]]*false/"AutoStart": true/' "$s" 2>/dev/null || true
}

install_deploy_docker() {
  local repo_dest="$WWW/$REPO_NAME" box_name="${BOX_NAME:-$(hostname -s)}" i
  local box_public_ip box_geo_city box_geo_country epaath_dir
  [ -f "$SRC_REPO/docker-compose.yml" ] || die "no docker-compose.yml in $SRC_REPO"
  lookup_box_geo
  log "DOCKER install — root=$WWW offline=$OFFLINE zvec=$WITH_SEARCH agents=$WITH_AGENTS"

  ensure_brew
  use_bundled_brew_cache
  brew_install rsync || true
  find_brew
  ensure_docker_desktop
  prepare_dirs
  check_space
  disable_native_stack
  remove_native_sidecars
  [ "$WITH_AGENTS" = "1" ] || remove_agents_containers

  # The repo is the whole build context. Never copy the rest of its parent folder:
  # for a repo cloned into the home folder, that is the user's entire home.
  copy_repo
  copy_content
  epaath_dir="$WWW/content/epaath"
  [ -f "$WWW/ePaath/index.html" ] && epaath_dir="$WWW/ePaath"
  write_env_file

  docker network inspect loomanet >/dev/null 2>&1 || docker network create loomanet >/dev/null
  docker volume inspect looma_apache_logs >/dev/null 2>&1 || docker volume create looma_apache_logs >/dev/null

  if [ "$OFFLINE" = "1" ]; then
    log "loading container images from the offline bundle (large — be patient)…"
    docker load -i "$OFFLINE_DIR/images/looma-images.tar"
  fi

  # Login agent FIRST, so a failed first start still comes back at the next login.
  ensure_chrome_if_kiosk
  write_agent "$L_STACK" 0 "$repo_dest" "LOOMA_STATE_DIR=$STATE_DIR" -- \
    /bin/bash "$repo_dest/deploy/macos/looma-installer.sh" up
  launchctl enable "gui/$UID/$L_STACK" 2>/dev/null || true
  install_kiosk
  install_start_shortcut
  apply_energy_settings

  if [ "$OFFLINE" = "1" ]; then
    log "starting Looma from the pre-loaded images (no build, no pull)…"
    LOOMA_STATE_DIR="$STATE_DIR" "$repo_dest/deploy/macos/looma-installer.sh" up
  else
    log "building and starting Looma… (the first build takes a while)"
    LOOMA_STATE_DIR="$STATE_DIR" "$repo_dest/deploy/macos/looma-installer.sh" up --build
  fi

  if [ "$WITH_SEARCH" = "1" ]; then
    # A prebuilt index on the disk (build-search-artifacts.sh) goes straight into the volume.
    if [ -d "$SRC_REPO/search-index" ]; then
      log "installing the prebuilt search index into the looma_search_index volume"
      docker run --rm -v looma_search_index:/data -v "$SRC_REPO/search-index:/src:ro" \
        loomaweb:latest sh -c 'mkdir -p /data/search-index && cp -a /src/. /data/search-index/' \
        && docker restart looma-search >/dev/null 2>&1 || warn "could not copy the prebuilt index"
    fi
    for i in $(seq 1 90); do curl -fsS http://localhost:46333/health >/dev/null 2>&1 && break; sleep 5; done
    if ! has_files "$WWW/content/chapters"; then
      log "$NO_CHAPTERS_MSG"
    elif docker ps --format '{{.Names}}' | grep -qx looma-ai; then
      log "ingesting the chapter HTML into the search index…"
      docker exec looma-ai python scripts/ingest_bulk_content_to_mongo.py --folder chapters \
        || warn "the chapter ingestion failed — search works, but without chapter text"
    fi
    if ! curl -fsS http://localhost:46333/health 2>/dev/null | grep -qE '"doc_count":[[:space:]]*[1-9]'; then
      log "building the search index (first build; please wait)…"
      curl -fsS -X POST --max-time 60 http://localhost:46333/rebuild >/dev/null 2>&1 || warn "the search service did not accept the rebuild"
      for i in $(seq 1 180); do
        curl -fsS http://localhost:46333/health 2>/dev/null | grep -qE '"doc_count":[[:space:]]*[1-9]' && break; sleep 10
      done
    fi
  fi

  verify_install
  log "DONE — Looma runs in Docker Desktop from $WWW. You can EJECT THE DISK."
  cat <<EOF

  App:        curl -I $(kiosk_url)
  Search:     curl -s http://localhost:46333/health
  Autostart:  launchctl print gui/$UID/$L_STACK   (runs 'up' at login; Docker Desktop starts at login)
  Manage:     $repo_dest/deploy/macos/looma-installer.sh up | down | status | verify
EOF
}

ensure_chrome_if_kiosk() { [ "$INSTALL_KIOSK" = "1" ] && ensure_chrome || true; }

# ===========================================================================
# VERIFY — does this Mac actually work?
# ===========================================================================
V_OK=0; V_WARN=0; V_FAIL=0
v_ok()   { V_OK=$((V_OK+1));     printf '  \033[1;32m[ ok ]\033[0m  %s\n' "$*"; }
v_warn() { V_WARN=$((V_WARN+1)); printf '  \033[1;33m[warn]\033[0m  %s\n' "$*"; }
v_fail() { V_FAIL=$((V_FAIL+1)); printf '  \033[1;31m[FAIL]\033[0m  %s\n' "$*"; }

app_base_url() { [ "$DEPLOY" = "native" ] && echo "http://127.0.0.1" || echo "http://127.0.0.1:48080"; }

v_wait_for_app() {
  local i
  for i in $(seq 1 30); do
    curl -fsS -o /dev/null --max-time 5 "$1/looma-home.php" 2>/dev/null && return 0; sleep 2
  done
  return 1
}

verify_app() {
  local code; code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$1/looma-home.php" || echo 000)"
  case "$code" in
    200|302) v_ok "the app answers on $1 (HTTP $code)" ;;
    000)     v_fail "nothing answers on $1 — $([ "$DEPLOY" = native ] && echo "brew services info httpd" || echo 'docker logs looma-web')" ;;
    *)       v_fail "the app returned HTTP $code on $1" ;;
  esac
}

verify_content() {
  local base="$1" dir="$WWW/content" gb probe rel code
  # Installed without content (or not copied yet): a warning, not a failure — the
  # app itself works. A PARTIAL copy (some content, too little) still fails below.
  if [ ! -d "$dir" ] || [ "$(du -sk "$dir" 2>/dev/null | awk '{print $1}')" -lt 1024 ]; then
    v_warn "no school content at $dir — Looma runs without books/media; copy content/ there (or re-run the install with it on the disk)"
    return 0
  fi
  gb=$(du -sk "$dir" 2>/dev/null | awk '{print int($1/1024/1024)}')
  if [ "${gb:-0}" -lt "$CONTENT_MIN_GB" ]; then
    v_fail "content is only ~${gb} GB at $dir (expected >= ${CONTENT_MIN_GB} GB) — the copy did not finish. Re-run (rsync resumes)"
  else
    v_ok "content ~${gb} GB at $dir"
  fi
  has_files "$WWW/maps2018" && v_ok "maps2018 present" || v_warn "no maps2018 at $WWW/maps2018 — the map activities will not open"
  if has_files "$WWW/ePaath" || has_files "$dir/epaath"; then v_ok "ePaath present"; else v_warn "no ePaath — the ePaath lessons will not open"; fi
  probe="$(find "$dir" -maxdepth 3 -type f \( -name '*.htm' -o -name '*.html' -o -name '*.jpg' \) ! -name '* *' -print 2>/dev/null | head -1 || true)"
  if [ -n "$probe" ]; then
    rel="${probe#"$dir"/}"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$base/content/$rel" || echo 000)"
    [ "$code" = 200 ] && v_ok "the web server serves /content (200 on $(basename "$rel"))" \
      || v_fail "the web server returned $code for /content/$rel — check the /content alias"
  fi
}

v_tts_probe() {
  local base="$1" lang="$2" text="$3" label="$4" out resp code secs kb
  out="$STATE_DIR/tts-verify-$lang.wav"
  resp="$(curl -s -G -o "$out" -w '%{http_code} %{time_total}' --max-time 90 "$base/looma-TTS.php" \
          --data-urlencode "text=$text" --data-urlencode "lang=$lang" 2>/dev/null || echo "000 0")"
  code="${resp%% *}"; secs="${resp##* }"
  if [ "$code" != "200" ]; then v_fail "$label TTS returned HTTP $code — $(head -c 200 "$out" 2>/dev/null)"; rm -f "$out"; return 0; fi
  if [ "$(head -c 4 "$out" 2>/dev/null)" != "RIFF" ]; then v_fail "$label TTS did not return audio — $(head -c 200 "$out" 2>/dev/null)"; rm -f "$out"; return 0; fi
  kb=$(( $(file_size "$out") / 1024 ))
  if awk "BEGIN{exit !($secs > 2.0)}"; then v_warn "$label TTS speaks (${kb} KB) but took ${secs}s — slower than the ~1s target"
  else v_ok "$label TTS speaks (${kb} KB in ${secs}s)"; fi
  rm -f "$out"
}

verify_tts() {
  local base="$1" health h_flat voices en_n ne_n where
  health="$(curl -fsS --max-time 10 http://127.0.0.1:5002/health 2>/dev/null || true)"
  if [ "$DEPLOY" = native ]; then
    where="ls -1 $WWW/piper/voices"
    if [ -z "$health" ]; then
      v_fail "Piper is not answering on :5002 — $([ "$PIPER_MODE" = docker ] && echo 'docker logs looma-piper' || echo "tail $STATE_DIR/logs/$L_PIPER.log")"; return 0
    fi
    v_ok "Piper is up"
    h_flat="$(printf '%s' "$health" | tr -d ' \n\t')"
    case "$h_flat" in *'"en":true'*) : ;; *) v_fail "the default ENGLISH voice model is missing — check: $where" ;; esac
    case "$h_flat" in *'"ne":true'*) : ;; *) v_fail "the default NEPALI voice model is missing — check: $where" ;; esac
  fi
  voices="$(curl -fsS --max-time 15 "$base/looma-TTS-voices.php" 2>/dev/null || true)"
  if [ -n "$voices" ]; then
    en_n=$(printf '%s' "$voices" | grep -o '"language": *"en"' | wc -l | tr -d ' ' || true)
    ne_n=$(printf '%s' "$voices" | grep -o '"language": *"ne"' | wc -l | tr -d ' ' || true)
    if [ "${en_n:-0}" -ge 2 ] && [ "${ne_n:-0}" -ge 2 ]; then v_ok "voices offered: $en_n English, $ne_n Nepali"
    else v_warn "only $en_n English / $ne_n Nepali voice(s) offered — the extra models did not install"; fi
  else
    v_warn "looma-TTS-voices.php did not answer — the Reading Settings page will show only the built-in voices"
  fi
  v_tts_probe "$base" en "Looma is ready to read." "English (first)"
  v_tts_probe "$base" en "The sun rises over the hills of Nepal." "English"
  v_tts_probe "$base" ne "नमस्ते, यो लूमा हो।" "Nepali"
}

verify_services() {
  local base="$1" out flags
  if [ "$DEPLOY" = native ]; then
    if mongo_ping; then v_ok "MongoDB answers on 127.0.0.1:27017 ($(mongod --version 2>/dev/null | head -1))"
    else v_fail "MongoDB is NOT answering on 127.0.0.1:27017 — tail -n 20 ${BREW_PREFIX:-/opt/homebrew}/var/log/mongodb/mongo.log"; fi
    if [ "$WITH_AI" = "1" ]; then
      out="$(curl -fsS --max-time 10 http://127.0.0.1:8089/health 2>/dev/null || true)"
      [ -n "$out" ] && v_ok "looma-ai (search + assistant) is up" || v_warn "looma-ai is not answering on :8089 — $([ "$SIDECARS" = docker ] && echo 'docker logs looma-ai' || echo "tail $STATE_DIR/logs/$L_AI.log")"
      curl -fsS --max-time 5 http://127.0.0.1:8091/health >/dev/null 2>&1 \
        && v_ok "the local LLM is up" || v_warn "the local LLM is not answering on :8091 — tail $STATE_DIR/logs/$L_LLM.log"
      pgrep -f looma-build-indexes >/dev/null 2>&1 && v_warn "the search indexes are still building — tail -f $STATE_DIR/logs/index-build.log"
    else
      v_ok "zvec stack not installed — no semantic search, AI Assistant or exams (as chosen)"
    fi
    # The boot path: each piece has to come back by itself at the next login.
    local s
    for s in httpd "$MONGO_FORMULA"; do
      "$BREW" services list 2>/dev/null | awk -v n="$s" '$1==n{print $2}' | grep -qE 'started|scheduled' \
        && v_ok "$s starts at login (brew services)" || v_fail "$s is not registered to start at login — $BREW services start $s"
    done
    if [ "$PIPER_MODE" = docker ]; then
      v_ok "Piper starts with Docker Desktop (container looma-piper)"
    else
      [ -f "$LA_DIR/$L_PIPER.plist" ] && agent_loaded "$L_PIPER" \
        && v_ok "Piper starts at login ($L_PIPER)" || v_fail "Piper's LaunchAgent is not loaded — launchctl bootstrap gui/$UID $LA_DIR/$L_PIPER.plist"
    fi
  else
    if [ "$WITH_SEARCH" = "1" ]; then
      out="$(curl -fsS --max-time 10 http://127.0.0.1:46333/health 2>/dev/null || true)"
      if [ -z "$out" ]; then v_warn "search is not answering on :46333 — docker logs looma-search --tail 50"
      elif printf '%s' "$out" | grep -qE '"doc_count":[[:space:]]*0[,}]'; then v_fail "search is up but its index is EMPTY — curl -X POST http://127.0.0.1:46333/rebuild"
      else v_ok "search is up ($(printf '%s' "$out" | sed -n 's/.*"doc_count":[[:space:]]*\([0-9]*\).*/\1/p') documents indexed)"; fi
    else
      v_ok "zvec stack not installed (as chosen)"
    fi
    [ -f "$LA_DIR/$L_STACK.plist" ] && v_ok "Looma starts at login ($L_STACK)" || v_fail "no login agent ($L_STACK) — Looma will not start by itself"
  fi
  flags="$(curl -fsS --max-time 10 "$base/looma-home.php" 2>/dev/null | grep -o '"zvec":[a-z]*' | head -1 || true)"
  case "$flags" in
    '"zvec":true')  [ "$WITH_SEARCH" = "1" ] && v_ok "the app offers semantic search, the AI Assistant and exams" \
                      || v_fail "the app still offers search/AI/exams but the stack was NOT installed — check LOOMA_SEMANTIC" ;;
    '"zvec":false') [ "$WITH_SEARCH" = "1" ] && v_fail "the app hides search/AI/exams although the stack WAS installed — check LOOMA_SEMANTIC" \
                      || v_ok "the app correctly hides search, the AI Assistant and exams" ;;
  esac
  if [ "$INSTALL_KIOSK" = "1" ]; then
    [ -f "$LA_DIR/$L_KIOSK.plist" ] && v_ok "the kiosk opens at login for $TARGET_USER" || v_warn "no kiosk at login"
    find_chrome >/dev/null && v_ok "kiosk browser: $(basename "$(find_chrome)")" || v_warn "no Chrome/Chromium — the kiosk cannot open"
  fi
  local auto; auto="$(sudo -n defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || true)"
  [ "$auto" = "$TARGET_USER" ] && v_ok "automatic login as $TARGET_USER is on" \
    || v_warn "automatic login is off — Looma starts only after someone logs in (System Settings > Users & Groups)"
}

verify_install() {
  local base; base="$(app_base_url)"
  V_OK=0; V_WARN=0; V_FAIL=0
  log "checking that this Mac actually works ($base)"
  v_wait_for_app "$base" || true
  verify_app "$base"
  verify_content "$base"
  verify_tts "$base"
  verify_services "$base"
  echo
  if [ "$V_FAIL" -gt 0 ]; then
    warn "$V_OK ok, $V_WARN warning(s), $V_FAIL FAILURE(S) — Looma is NOT fully working yet (see the [FAIL] lines above)"
  elif [ "$V_WARN" -gt 0 ]; then
    log "$V_OK ok, $V_WARN warning(s), no failures — Looma works; the warnings are worth a look"
  else
    log "$V_OK checks passed — content and TTS are working"
  fi
  return 0
}

# ===========================================================================
# up / down / status — the runtime commands
# ===========================================================================
load_env() {
  # shellcheck disable=SC1090
  [ -f "$ENV_FILE" ] && . "$ENV_FILE"
  return 0
}

cmd_up() {
  set +e; trap - ERR      # best-effort: the app must come up even if a side piece fails
  load_env
  find_brew >/dev/null 2>&1
  if [ "$DEPLOY" = "native" ]; then
    echo "[looma-up] native: $MONGO_FORMULA, httpd, Piper$([ "${WITH_SEARCH:-0}" = 1 ] && echo ', looma-ai, LLM')…"
    "$BREW" services start "$MONGO_FORMULA" >/dev/null 2>&1
    "$BREW" services start httpd >/dev/null 2>&1
    local l
    for l in "$L_PIPER" "$L_AI" "$L_LLM"; do
      [ -f "$LA_DIR/$l.plist" ] || continue
      if agent_loaded "$l"; then launchctl kickstart "gui/$UID/$l" >/dev/null 2>&1; else load_agent "$l"; fi
    done
    if native_uses_docker; then
      docker_on_path
      local prof=() line
      while IFS= read -r line; do prof+=("$line"); done < <(native_profiles)
      wait_docker && native_compose "${prof[@]}" up -d --no-build \
        || echo "[looma-up] WARN: the containers (Piper/zvec) did not start" >&2
    fi
    echo "[looma-up] done."
    return 0
  fi

  # Docker deployment.
  [ -x /Applications/Docker.app/Contents/Resources/bin/docker ] && export PATH="$PATH:/Applications/Docker.app/Contents/Resources/bin"
  wait_docker || { echo "[looma-up] ERROR: Docker Desktop is not running" >&2; exit 1; }
  export LOOMA_CONTENT_DIR LOOMA_MAPS_DIR LOOMA_EPAATH_DIR LOOMA_OTEL_ENDPOINT LOOMA_OPENSEARCH_URL \
         LOOMA_VECTOR_SERVER LOOMA_OTEL_DISABLED LOOMA_BOX_PUBLIC_IP LOOMA_BOX_GEO_CITY LOOMA_BOX_GEO_COUNTRY
  LOOMA_BOX_NAME="${LOOMA_BOX_NAME:-$(hostname -s)}"; LOOMA_BOX_IP="$(box_lan_ip)"
  LOOMA_ZVEC="${WITH_SEARCH:-0}"; LOOMA_SEMANTIC="$LOOMA_ZVEC"; LOOMA_AI="${WITH_AI:-0}"
  export LOOMA_BOX_NAME LOOMA_BOX_IP LOOMA_ZVEC LOOMA_SEMANTIC LOOMA_AI

  local profiles=() build=() pull=()
  [ "${WITH_SEARCH:-0}" = "1" ] && profiles+=(--profile search --profile ai)
  [ "${1:-}" = "--build" ] && build=(--build)
  [ "${OFFLINE:-0}" = "1" ] && { build=(); pull=(--pull never); }
  docker network inspect loomanet >/dev/null 2>&1 || docker network create loomanet >/dev/null
  docker volume inspect looma_apache_logs >/dev/null 2>&1 || docker volume create looma_apache_logs >/dev/null
  echo "[looma-up] app…"
  if ! ( cd "$SRC_REPO" && docker compose ${profiles[@]+"${profiles[@]}"} up -d ${build[@]+"${build[@]}"} ${pull[@]+"${pull[@]}"} ); then
    echo "[looma-up] ERROR: the app stack failed to start" >&2; exit 1
  fi
  if [ "${WITH_AGENTS:-0}" = "1" ]; then
    echo "[looma-up] agents (Vector+Metricbeat -> $LOOMA_VECTOR_SERVER)…"
    LOOMA_VECTOR_CONFIG=/etc/vector/vector-agent.toml LOOMA_METRICBEAT_DOCKER_ENABLED=true \
      LOOMA_APACHE_LOG_DIR="$STATE_DIR/logs" agents_compose "$OBS_DIR" up -d --no-deps \
        ${build[@]+"${build[@]}"} ${pull[@]+"${pull[@]}"} vector metricbeat \
      || echo "[looma-up] WARN: the agents did not start — the app is up regardless." >&2
  fi
  echo "[looma-up] done."
}

cmd_down() {
  load_env
  find_brew >/dev/null 2>&1 || true
  if [ "$DEPLOY" = "native" ]; then
    echo "[looma-down] native: Piper, looma-ai, LLM, httpd, $MONGO_FORMULA…"
    local l; for l in "$L_PIPER" "$L_AI" "$L_LLM"; do launchctl bootout "gui/$UID/$l" >/dev/null 2>&1 || true; done
    [ -n "$BREW" ] && { "$BREW" services stop httpd >/dev/null 2>&1; "$BREW" services stop "$MONGO_FORMULA" >/dev/null 2>&1; } || true
    if native_uses_docker && docker_ready; then
      native_compose --profile piper --profile ai stop >/dev/null 2>&1 || true
    fi
    echo "[looma-down] done. (run 'up' to start it again)"
    return 0
  fi
  local extra=(); [ "${1:-}" = "--volumes" ] && extra+=(--volumes)
  [ -x /Applications/Docker.app/Contents/Resources/bin/docker ] && export PATH="$PATH:/Applications/Docker.app/Contents/Resources/bin"
  ( cd "$SRC_REPO" && docker compose --profile search --profile ai down ${extra[@]+"${extra[@]}"} ) || true
  LOOMA_APACHE_LOG_DIR="$STATE_DIR/logs" agents_compose "$OBS_DIR" down ${extra[@]+"${extra[@]}"} >/dev/null 2>&1 || true
  echo "[looma-down] done."
}

cmd_status() {
  load_env
  find_brew >/dev/null 2>&1 || true
  echo "deployment: $DEPLOY   (env: $ENV_FILE)"
  if [ "$DEPLOY" = native ]; then
    [ -n "$BREW" ] && "$BREW" services list | grep -E '^(Name|httpd|mongodb)' || true
    launchctl list | grep -E 'com\.looma\.' || echo "(no Looma LaunchAgents loaded)"
  else
    docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null || echo "(Docker Desktop is not running)"
  fi
  local p
  for p in 80 48080 27017 5002 8089 8091 46333; do
    lsof -nP -iTCP:$p -sTCP:LISTEN 2>/dev/null | awk -v p=$p 'NR==2{printf "  :%-6s %s (pid %s)\n", p, $1, $2}'
  done
}

# ===========================================================================
# build-bundle — the OFFLINE payload. Run on a Mac WITH internet and the same
# CPU as the target Macs (bottles, wheels and images are arch-specific).
# ===========================================================================
build_bundle_native() {
  local f pyb
  ensure_brew
  log "native bundle for $(uname -m), macOS $(sw_vers -productVersion) -> $NATIVE_BUNDLE"
  warn "bottles are per macOS version: target Macs should run the SAME macOS major version as this one"
  mkdirs "$NATIVE_BUNDLE"/{brew-cache,wheels,piper/voices,hf,php-ext,taps/mongodb,llm-models}

  log "downloading the Homebrew bottles (+ dependencies)"
  "$BREW" tap mongodb/brew >/dev/null 2>&1 || true
  local formulae=(rsync httpd "$PHP_FORMULA" "$PY_FORMULA" "$MONGO_FORMULA" mongodb-database-tools mongosh llama.cpp pkg-config pcre2 openssl@3)
  HOMEBREW_CACHE="$NATIVE_BUNDLE/brew-cache" "$BREW" fetch --deps "${formulae[@]}" \
    || warn "some bottles did not download (see above)"
  # The formula API cache, so brew can resolve names offline.
  [ -d "$("$BREW" --cache)/api" ] && cp -R "$("$BREW" --cache)/api" "$NATIVE_BUNDLE/brew-cache/" 2>/dev/null || true
  rm -rf "$NATIVE_BUNDLE/taps/mongodb/homebrew-brew"
  cp -R "$("$BREW" --repository)/Library/Taps/mongodb/homebrew-brew" "$NATIVE_BUNDLE/taps/mongodb/" 2>/dev/null \
    || warn "could not copy the mongodb tap"

  log "downloading Piper (macOS arm64 + x64) and the voice models"
  for f in piper_macos_aarch64.tar.gz piper_macos_x64.tar.gz; do
    curl -fSL --retry 3 "https://github.com/rhasspy/piper/releases/download/${PIPER_MAC_VERSION}/$f" \
      -o "$NATIVE_BUNDLE/piper/$f" || warn "could not download $f"
  done
  fetch_piper_voices "$NATIVE_BUNDLE/piper/voices"

  log "downloading the Python wheels (flask, gunicorn, looma-ai requirements)"
  brew_install "$PY_FORMULA"
  pyb="$(venv_python)"
  "$pyb" -m pip download -q flask gunicorn -d "$NATIVE_BUNDLE/wheels" || warn "the flask/gunicorn wheels failed"
  [ -f "$SRC_REPO/looma-ai/requirements.txt" ] && \
    { "$pyb" -m pip download -q -r "$SRC_REPO/looma-ai/requirements.txt" -d "$NATIVE_BUNDLE/wheels" \
        --extra-index-url https://download.pytorch.org/whl/cpu || warn "some looma-ai wheels failed to download"; }

  # The PHP extension: only reusable for the same PHP minor version.
  brew_install "$PHP_FORMULA"
  local php ext; php="$(php_bin)"; ext="$("$php" -r 'echo ini_get("extension_dir");')/mongodb.so"
  if [ ! -f "$ext" ]; then OFFLINE=0; install_php_mongodb; fi
  [ -f "$ext" ] && { cp "$ext" "$NATIVE_BUNDLE/php-ext/mongodb.so"; "$php" -r 'echo PHP_VERSION;' > "$NATIVE_BUNDLE/php-ext/PHP_VERSION"; } \
    || warn "no mongodb.so to bundle — target Macs will need internet for pecl"

  if [ "$WITH_MIMIC" = "1" ]; then
    mkdirs "$NATIVE_BUNDLE/mimic/voices"
    [ -x "$NATIVE_BUNDLE/mimic/mimic" ] || build_mimic_binary "$NATIVE_BUNDLE/mimic/mimic" || warn "Mimic did not build"
    fetch_mimic_voices "$NATIVE_BUNDLE/mimic/voices"
  fi

  log "LLM model + HuggingFace models (best-effort)"
  [ -s "$NATIVE_BUNDLE/llm-models/$LLM_MODEL_FILE" ] || curl -fL --retry 3 -o "$NATIVE_BUNDLE/llm-models/$LLM_MODEL_FILE" "$LLM_MODEL_URL" \
    || warn "the LLM model did not download"
  [ -f "$SRC_REPO/load_models.py" ] && \
    { ( export HF_HOME="$NATIVE_BUNDLE/hf"; "$pyb" "$SRC_REPO/load_models.py" ) \
      || warn "load_models.py failed — the first AI run may need internet for the embedding model"; }

  cat > "$NATIVE_BUNDLE/VERSIONS" <<EOF
OS=macOS $(sw_vers -productVersion) $(uname -m)
MONGO=$MONGO_FORMULA
PHP=$(cat "$NATIVE_BUNDLE/php-ext/PHP_VERSION" 2>/dev/null || echo ?)
PIPER=$PIPER_MAC_VERSION
BUILT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
  log "native bundle ready: $NATIVE_BUNDLE ($(du -sh "$NATIVE_BUNDLE" | awk '{print $1}'))"
}

build_bundle_docker() {
  command -v docker >/dev/null 2>&1 && docker_running || die "Docker Desktop must be running on the BUILD Mac"
  mkdirs "$OFFLINE_DIR/docker" "$OFFLINE_DIR/images"
  local arch=arm64; [ "$(uname -m)" = arm64 ] || arch=amd64
  log "downloading Docker Desktop ($arch)"
  curl -fSL "https://desktop.docker.com/mac/main/$arch/Docker.dmg" -o "$OFFLINE_DIR/docker/Docker.dmg" \
    || warn "Docker.dmg did not download — target Macs will need Docker Desktop installed by hand"
  log "building the app images"
  ( cd "$SRC_REPO" && docker compose --profile search --profile ai build )
  ( cd "$OBS_DIR" && docker compose -f docker-compose.yml -f docker-compose.odroid.yml build vector metricbeat ) \
    || warn "the agent images failed to build (continuing)"
  local present=() img
  while IFS= read -r img; do
    [ -n "$img" ] || continue
    docker image inspect "$img" >/dev/null 2>&1 && present+=("$img") || warn "not present locally, skipping: $img"
  done < <( { ( cd "$SRC_REPO" && docker compose --profile search --profile ai config --images ); \
              printf '%s\n' looma-vector:latest looma-metricbeat:latest; } | sort -u )
  [ "${#present[@]}" -gt 0 ] || die "no images to save — did the builds fail?"
  log "saving ${#present[@]} images -> images/looma-images.tar (large; be patient)"
  docker save "${present[@]}" -o "$OFFLINE_DIR/images/looma-images.tar"
  printf '%s\n' "${present[@]}" > "$OFFLINE_DIR/images/IMAGES.saved"
  log "Docker offline payload ready: $OFFLINE_DIR"
}

cmd_build_bundle() {
  local what=all
  while [ $# -gt 0 ]; do case "$1" in
    docker|native|all) what="$1"; shift;;
    --bundle-dir) BUNDLE_ROOT="$2"; set_bundle_paths; shift 2;;
    --no-mimic) WITH_MIMIC=0; shift;;
    -h|--help) usage; exit 0;;
    *) die "build-bundle takes: native | docker | all  [--bundle-dir PATH]";;
  esac; done
  [ "$(id -u)" -ne 0 ] || die "do not run build-bundle with sudo (Homebrew refuses root)"
  OFFLINE=0
  log "bundle destination: $BUNDLE_ROOT"
  case "$what" in
    native) build_bundle_native ;;
    docker) build_bundle_docker ;;
    all)    build_bundle_native; build_bundle_docker ;;
  esac
  echo
  echo "  Next: take the disk (repo + content/ + this bundle) to the target Mac and run:"
  echo "    /Volumes/<DISK>/Looma/$REPO_NAME/deploy/macos/looma-installer.sh"
}

# ===========================================================================
# install — the form (or the flags), then the chosen deployment
# ===========================================================================
cmd_install() {
  local WANT_FORM=0
  while [ $# -gt 0 ]; do case "$1" in
    --docker) DEPLOY=docker; shift;;
    --native) DEPLOY=native; shift;;
    --offline) OFFLINE=1; OFFLINE_EXPLICIT=1; shift;;
    --online) OFFLINE=0; OFFLINE_EXPLICIT=1; shift;;
    --www) WWW="$2"; shift 2;;
    --kiosk-url) KIOSK_URL="$2"; shift 2;;
    --no-kiosk) INSTALL_KIOSK=0; shift;;
    --no-mimic) WITH_MIMIC=0; shift;;
    --no-energy) NO_SLEEP=0; shift;;
    --search) WITH_SEARCH=1; shift;;
    --no-search) WITH_SEARCH=0; shift;;
    --no-observability) WITH_AGENTS=0; REMOTE_OBS_HOST=""; OBS_EXPLICIT=1; shift;;
    --remote-obs) WITH_AGENTS=1; REMOTE_OBS_HOST="$2"; OBS_EXPLICIT=1; shift 2;;
    --box-name) BOX_NAME="$2"; shift 2;;
    --bundle-dir) BUNDLE_ROOT="$2"; set_bundle_paths; shift 2;;
    --form) WANT_FORM=1; shift;;
    --sidecars) SIDECARS="$2"; shift 2;;
    --piper) PIPER_MODE="$2"; shift 2;;
    --content) WITH_CONTENT=1; shift;;
    --no-content) WITH_CONTENT=0; shift;;
    # ODROID-only flags: accepted so a shared install command does not die on them.
    --swap-gb|--cpu-max-freq|--user) warn "$1 does not apply on macOS — ignored"; shift 2;;
    --swap|--no-swap) warn "$1 does not apply on macOS (it manages swap itself) — ignored"; shift;;
    --ai|--no-ai) warn "$1 is obsolete: the assistant is part of the zvec stack (--search / --no-search)"; shift;;
    -h|--help) usage; exit 0;;
    *) die "unknown option: $1 (see --help)";;
  esac; done

  settle_observability
  # UNATTENDED: no questions, the defaults (and any flags) decide. The form only
  # opens when asked for with --form.
  if [ "$WANT_FORM" = "1" ]; then
    [ -t 0 ] || die "--form needs a terminal"
    settle_form_ui
    run_form
  fi
  case "$SIDECARS"   in docker|host) ;; *) die "--sidecars must be 'host' or 'docker' (got: $SIDECARS)";; esac
  case "$PIPER_MODE" in docker|host) ;; *) die "--piper must be 'host' or 'docker' (got: $PIPER_MODE)";; esac
  case "$DEPLOY" in native|docker) ;; *) die "unknown deployment: $DEPLOY" ;; esac
  settle_cpu
  settle_stack_flags
  resolve_obs_endpoints
  preflight "install"
  settle_install_source

  local u; u="$(kiosk_url)"
  case "$DEPLOY" in
    docker) case "$u" in *:48080|*:48080/*) ;; *) warn "the kiosk URL is $u, but the Docker app listens on :48080";; esac ;;
    native) case "$u" in *:48080|*:48080/*|*:8080|*:8080/*) warn "the kiosk URL is $u, but the native app listens on :80";; esac ;;
  esac
  log "starting the install:"; summary

  case "$DEPLOY" in
    docker) install_deploy_docker ;;
    native) install_deploy_native ;;
  esac
}

cmd_verify() {
  while [ $# -gt 0 ]; do case "$1" in
    --www) WWW="$2"; shift 2;;
    -h|--help) usage; exit 0;;
    *) die "unknown option for verify: $1";;
  esac; done
  load_env
  find_brew >/dev/null 2>&1 && mongo_on_path || true
  [ "$DEPLOY" = docker ] && [ -x /Applications/Docker.app/Contents/Resources/bin/docker ] \
    && export PATH="$PATH:/Applications/Docker.app/Contents/Resources/bin"
  log "verifying a $DEPLOY install at $WWW"
  verify_install
  [ "$V_FAIL" -eq 0 ] || exit 1
}

# ===========================================================================
main() {
  local cmd="${1:-install}"
  [ $# -gt 0 ] && shift
  case "$cmd" in
    up)           cmd_up "$@" ;;
    down)         cmd_down "$@" ;;
    status)       cmd_status ;;
    verify)       cmd_verify "$@" ;;
    build-bundle) cmd_build_bundle "$@" ;;
    install)      cmd_install "$@" ;;
    -h|--help)    usage ;;
    -*)           cmd_install "$cmd" "$@" ;;
    *)            die "unknown command: $cmd (see --help)" ;;
  esac
}
main "$@"
