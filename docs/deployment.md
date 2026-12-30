# Deployment and environments

This document describes where Looma runs and how to install each environment.
For updates and releases, see [release-and-updates.md](release-and-updates.md).
For the observability stack, see [observability.md](observability.md).

## 1. Deployment targets

### 1.1 Server identification

`includes/header.php` finds the server from `$_SERVER['SERVER_NAME']` and sets `$LOOMA_SERVER`:

| SERVER_NAME | `$LOOMA_SERVER` | PHP errors shown |
|---|---|---|
| `learning.cehrd.edu.np`, `nepal.looma.website`, `54.213.0.169` | `CEHRD` | No |
| `looma.website` | `looma` | No |
| `india.looma.website`, `india.looma` | `INDIA` | No |
| `test.looma.website` | `test` | Yes |
| `looma-laptop` | `looma-laptop` | Yes |
| all other names (Docker, boxes, localhost) | `looma local` | Yes |

This value selects:

- the theme stylesheet `css/looma-theme-<server>.css`
- the time zone: Asia/Kathmandu for CEHRD, Asia/Kolkata for India, America/Los_Angeles for all others
- the CEHRD title and logo
- content filtering: `CEHRDfilter()` in `includes/mongo-connect.php` hides `../content/CEHRD/*` on all servers except CEHRD. Thus all servers can use one database.

The value is stored in the `source` and `theme` cookies. The first request to a page only sets the cookies and reloads (`Refresh: 0`).

### 1.2 MongoDB connection (`includes/mongo-connect.php`)

| Condition | Host | Version |
|---|---|---|
| `DOCKER=1` (set in the Dockerfile) | `mongodb://looma-db:27017` | 4.4.3 (fixed value) |
| other | `mongodb://localhost:27017` | from `mongod --version` (Windows: `C:\xampp\bin\mongod`) |

PHP 8.1 or later uses `vendorPHP8/autoload.php`. Older PHP uses `vendor/autoload.php`.

### 1.3 Targets

| Target | Platform | Web root | Configuration |
|---|---|---|---|
| Docker (development) | Docker Compose | `/usr/local/var/www/Looma` | `docker-compose.yml`, `docker_httpd.conf` |
| Developer Mac | Homebrew Apache + PHP | `${document_root}/Looma` | `Looma System Files/looma MAC/httpd.conf` |
| Windows school PC | XAMPP (`C:\xampp`) + WSL | `${DOCUMENTROOT}/Looma` | `Looma System Files/looma PC/httpd.conf` |
| Looma box, old (ODROID, Ubuntu) | apache2 | `/var/www/html/Looma` | `Looma System Files/looma box/apache2.conf` |
| Looma box, current (ODROID) | native or Docker | `/var/www/html/Looma` | `deploy/odroid/looma-installer.sh` |
| Looma Mac (school/kiosk) | Homebrew native, or Docker Desktop | `/usr/local/var/www/Looma` | `deploy/macos/looma-installer.sh` |
| Linux PC/server (any distribution, amd64/arm64) | Docker Engine | `/opt/looma/Looma` | `deploy/linux/looma-installer.sh` |
| Windows PC (10/11, amd64/arm64) | Docker Desktop (WSL 2) | `C:\Looma\Looma` | `deploy/windows/install-looma.cmd` |
| looma.website | AWS, Bitnami | `/opt/bitnami/apache/htdocs/Looma` | `Looma System Files/looma AWS/` |
| learning.cehrd.edu.np | Debian apache2 | `/var/www/html/Looma` | `Looma System Files/looma CEHRD/` |
| India, test | – | – | Only names in `header.php`. No configuration in the repository. |

In all targets, `content/`, `ePaath/` and `maps2018/` are folders next to `Looma/`. Apache serves them with `Alias /content/`, `/ePaath/` and `/maps2018/`.

## 2. Architecture of one installation

```
                         ┌──────────────── Looma box / server ────────────────┐
 Browser (kiosk) ──HTTP──► Apache + PHP (Looma/)                               │
     │                   │   ├── MongoDB (looma, loomalocal, activitylog, loomausers)
     │                   │   ├── Piper TTS :5002 ── voices                     │
     │                   │   └── search backend (looma-ai :8089 or looma-search :46333)
     └──CORS :8089───────► looma-ai ── SQLite + zvec ── looma-llm :8091          │
                         │ Aliases: /content  /ePaath  /maps2018 (media files)  │
                         │ Agents: Vector + Metricbeat ──► data server          │
                         └─────────────────────────────────────────────────────┘
```

## 3. Docker (development)

### 3.1 Requirements

1. Docker with Compose v2.
2. The content folders next to the repository: `../content`, `../maps2018`. ePaath is in `../content/epaath` by default.
3. The repository folder must be named `Looma` to build `looma-search` (see 3.6).

### 3.2 Services (`docker-compose.yml`)

| Service | Image (build) | Ports | Volumes | Profile |
|---|---|---|---|---|
| `looma-web` | `loomaweb:latest` (`./Dockerfile`) | 48080→8080 | content, maps2018, ePaath (read-only), `looma_apache_logs` | – |
| `looma-db` | `loomadb:latest` (`./mongo-dump/Dockerfile`) | 47017→27017 | none | – |
| `looma-ai` | `looma-ai:latest` (`./looma-ai/Dockerfile`) | 8089 | `looma_content:/looma/content` (read/write), `looma_ai_data:/app/data` | `ai` |
| `looma-search` | `loomasearch:latest` (`search-service/Dockerfile`) | 46333 | `looma_search_index`, `looma_search_hf` | `search` |

`docker-compose.override.yml` loads automatically. It:

- mounts `${LOOMA_CONTENT_DIR:-../content}`, `${LOOMA_MAPS_DIR:-../maps2018}` and `${LOOMA_EPAATH_DIR:-../content/epaath}` read-only into `looma-web`
- puts `looma-ai` in the profile `ai` and `looma-search` in the profile `search`
- sets `LOOMA_SEMANTIC`, `LOOMA_AI`, `OTEL_DISABLED` and the OTLP endpoint

Thus `docker compose up` starts only `looma-web` and `looma-db`.

**looma-db:** the image is `mongo:5.0.27-focal` with `mongo-dump/dump` inside. `mongorestore.sh` restores the dump only when the container starts for the first time. The data is in the container layer, not in a volume.

**looma-web image (`Dockerfile`):**

1. A build stage compiles Mimic 1.3.0.1 with 6 voices.
2. The main stage is `php:7.4.33-apache` with the PECL `mongodb-1.15.0` extension.
3. It installs Python, CPU torch and sentence-transformers, and runs `load_models.py`.
4. It copies `docker_httpd.conf`, `docker_php.ini` and the repository.
5. It installs Piper v1.2.0 with the voices `ne_NP-google-x_low` and `en_US-amy-low`. `PIPER_EXTRA_VOICES` adds more English voices.
6. It sets `DOCKER=1` and starts `/bin/launch.sh`.

### 3.3 Procedure

1. Create the external network and volume one time. The observability stack usually creates them:

   ```bash
   docker network create loomanet
   docker volume create looma_apache_logs
   ```

2. Build and start the base services:

   ```bash
   docker compose up -d --build
   ```

3. To also start the AI and search services, add the profiles:

   ```bash
   docker compose --profile ai --profile search up -d --build
   ```

4. Open `http://localhost:48080/`.
5. To connect to the database, use `localhost:47017`.

### 3.4 Makefile and `looma` script

| Command | Effect |
|---|---|
| `make all` | Builds `loomadb` and `loomaweb` |
| `make publish-db`, `make publish-web` | Push the images to `ghcr.io/looma/<image>:latest` |
| `./looma build` | `make all` |
| `./looma run` | `docker compose -f docker-compose.yml up --detach` |
| `./looma shutdown` | `docker compose down --volumes` |

**Note:** `./looma run` gives only `docker-compose.yml`. It does not load the override file, so the content folders are not mounted. Use `docker compose up` (step 2 of 3.3) instead.

### 3.5 Development on the Mac without Docker

See `CLAUDE.md`. Apache serves the repository directly at `http://localhost/`. The Apache configuration is outside the repository.

### 3.6 Known problems of the Docker setup

| # | Problem |
|---|---|
| 1 | `docker_httpd.conf` redirects `/content` to `https://looma.website/content` and has no alias for `/content`, `/maps2018` and `/ePaath`. Media files do not come from the local disk. |
| 2 | Fixed (December 2026): `launch.sh` now starts `piper_server.py` on 127.0.0.1:5002 and starts it again if it stops. Without an OTel collector, Piper writes "Failed to resolve 'looma-otel-collector'" warnings to the log. These warnings do not stop the speech. |
| 3 | Fixed (December 2026): `looma-search` is built from `./search-service`, so the repository folder can have any name and the parent folder (with `content/`) is no longer sent to Docker. |
| 4 | `loomanet` and `looma_apache_logs` are external. `docker compose up` fails if they do not exist. |
| 5 | The `./looma status` command and the Makefile `shell-*` and `logs-*` targets use the names `loomadb` and `loomaweb`. The containers are `looma-db` and `looma-web`. |
| 6 | `BUILD_NOTES.md` refers to `loomarun.sh` (does not exist) and port 8080. |
| 7 | `looma-db` does not import the default logins. |
| 8 | On Windows, a clone made before `.gitattributes` existed can have CRLF line endings in `*.sh` files. Then `launch.sh` fails (`: not found`), `looma-web` restarts again and again, and `mongorestore.sh` does not restore the database. See 3.7. |

### 3.7 Repair a Windows clone with CRLF scripts

1. Find the shell scripts with CRLF endings:

   ```bash
   git ls-files --eol | grep "w/crlf" | grep "eol=lf"
   ```

2. For each file, delete it and get it again from git. Git then writes LF endings:

   ```bash
   git ls-files --eol | grep "w/crlf" | grep "eol=lf" | cut -f2 | while IFS= read -r f; do rm -- "$f"; git checkout -- "$f"; done
   ```

3. Build the images again:

   ```bash
   docker compose build
   ```

4. Remove the database container **and its anonymous volume**. If you keep the volume, MongoDB does not run the restore script again:

   ```bash
   docker compose rm -sfv looma-db
   ```

5. Start the stack:

   ```bash
   docker compose up -d
   ```

## 4. ODROID box (`deploy/odroid/looma-installer.sh`)

The full guide is [deploy/odroid/README-ODROID.md](../deploy/odroid/README-ODROID.md). This section gives a summary and the differences found in the code.

### 4.1 External disk layout

```
<DISK>/Looma/            content/, maps2018/, Dockerfile.piper, llm-models/ (optional)
<DISK>/Looma/Looma/      this repository (installer, mongo-dump/dump/, search-index/)
```

Offline bundles:

- `deploy/odroid/offline/` — Docker binaries and `images/looma-images.tar`
- `deploy/odroid/native-bundle/` — `deb`, `php-ext`, `wheels`, `piper`, `mimic`, `hf`

To make the bundles, run `looma-installer.sh build-bundle docker|native|all` on a machine with internet.

To copy the repository to the disk, run `deploy/sync-to-external-disk.sh`. The git hook `.githooks/post-commit` runs it after each commit, if `core.hooksPath` is set to `.githooks`.

### 4.2 Commands

| Command | Function |
|---|---|
| `looma-installer.sh` or `install` | Install with a form (whiptail, or text) |
| `install [flags]` | Install without the form |
| `up [--build]`, `down [--volumes]` | Start and stop the Docker stack (used by `looma.service`) |
| `verify [--docker\|--native]` | Check the installation |
| `build-bundle docker\|native\|all` | Make the offline bundles |

Main flags: `--docker`, `--native`, `--offline`, `--online`, `--www`, `--user`, `--kiosk-url`, `--no-kiosk`, `--swap-gb N`, `--no-swap`, `--no-mimic`, `--no-search`, `--sidecars docker|host`, `--piper docker|host`, `--cpu-max-freq kHz`, `--box-name NAME`, `--remote-obs IP`, `--no-observability`, `--bundle-dir`.

Defaults: native install, sidecars in Docker, Piper in Docker, search on, web root `/var/www/html`, user `odroid`, swap 8 GB, CPU maximum 1.8 GHz.

### 4.3 Prerequisites

1. Run the installer as root.
2. The desktop user must exist.
3. `content/` must be next to the repository on the disk.
4. Do not run the installer from the installed copy (`/var/www/html/Looma`).

### 4.4 Install procedure (common part)

1. If the box has a network, the installer enables the observability agents (see [observability.md](observability.md)).
2. It shows the form if you gave no flags.
3. It finds the install source: the disk bundle, else the network. If it finds neither, it stops.
4. It goes to the Docker install or the native install.

### 4.5 Docker install

1. Install Docker (from the bundle or from get.docker.com).
2. Make the swap file. Make sure there is space for the content plus 8 GB.
3. Copy the repository to `/var/www/html/Looma` and the content with `rsync --size-only`.
4. Write `/etc/looma-odroid.env` (box name, location, switches, endpoints, content paths).
5. Create `loomanet` and `looma_apache_logs`. Load the images if offline.
6. Free the ports 48080, 47017, 46333 and 8089.
7. Install and enable `/etc/systemd/system/looma.service`. It runs `looma-installer.sh up` at boot.
8. Install the kiosk: `~/.config/autostart/looma-kiosk.desktop` starts Chromium in kiosk mode. A desktop shortcut "Start Looma" is also made.
9. Start the stack. If search is on, ingest the chapters and rebuild the search index.
10. Run `verify`.

### 4.6 Native install

1. Install the CPU limit unit `looma-cpu-cap.service`.
2. Install Apache, PHP 7.4 and MongoDB (5.0, or 4.4 on ARMv8.0 CPUs). If an old MongoDB exists, the installer makes a dump in `/var/backups/` and replaces it.
3. Install the PHP `mongodb.so` extension and the Apache modules `php7.4`, `rewrite`, `alias` and `dir`.
4. Copy the repository and the content.
5. Write `/etc/apache2/sites-available/looma.conf` and disable `000-default`.
6. Start MongoDB. Restore `mongo-dump/dump` (`mongorestore --drop`). Import the default logins from `mongo-dump/logins/defaultlogins.json`.
7. Install Piper and its voices. Optionally install Mimic.
8. Make a Python 3.9+ virtual environment in `/opt/looma/venv`.
9. Start the sidecars: looma-ai, looma-search, looma-llm and Piper. In Docker mode, they are in `docker-compose.native.yml` (project `looma-native`, host network). In host mode, they are systemd units.
10. Get the LLM model (from `llm-models/` on the disk, or download it).
11. Build the zvec indexes in background containers (`looma-rag-build`, `looma-act-build`).
12. Start the observability agents.

### 4.7 Verification and diagnosis

- `looma-installer.sh verify` checks the app, the content (on disk and through HTTP), maps, ePaath, Piper (health, voices, English and Nepali speech time) and the autostart unit.
- `deploy/odroid/diagnose-piper.sh [--fix]` checks the full TTS chain: browser → `looma-TTS.php` → port 5002 → Piper binary.

### 4.8 Ports on a box

| Service | Port |
|---|---|
| App (native) | 80 |
| App (Docker) | 48080 |
| MongoDB (Docker) | 47017 |
| Piper | 5002 |
| looma-search | 46333 |
| looma-ai | 8089 |
| looma-llm | 8091 |

### 4.9 Differences between README-ODROID.md and the installer

| README says | Code does |
|---|---|
| A `--search` flag exists | The flag is refused ("unknown option") |
| zvec is off and Piper is on the host by default | `WITH_SEARCH=1` and `PIPER_MODE=docker` |
| The installer copies a prebuilt `search-index/` | The installer always sends `POST /rebuild` |
| `up` and `down` refuse when `DEPLOY=native` | There is no such check |
| `core.hooksPath` is already set | It is not set in a new clone |
| `Dockerfile.piper` is next to the repository | The file is not in the repository |

### 4.x macOS (`deploy/macos/looma-installer.sh`)

This is the same installer for a Mac: the same flags, optional `--form`, source
detection, `verify` and `build-bundle`. It works on Apple Silicon and Intel. The full guide is
[deploy/macos/README-MACOS.md](../deploy/macos/README-MACOS.md). The differences come
from the operating system:

- Run it as the desktop user, without `sudo`, because Homebrew does not run as root.
- It uses launchd LaunchAgents (`com.looma.*`) instead of systemd.
- Piper and the semantic stack run on the host by default (`--piper docker` /
  `--sidecars docker` move them to Docker Desktop, as on the ODROID).
- There is no swapfile and no CPU cap. A "never sleep" energy setting is used
  instead.

### 4.y One installer for every machine (`deploy/install.sh`)

`deploy/install.sh` looks at the OS and the CPU and runs the matching installer.
Every installer is **unattended**: once it runs it asks nothing and uses the
defaults, changed by any flags. The ODROID and Mac installers keep their menu
behind `--form`.

| Machine | CPU | Installer | How Looma runs |
|---|---|---|---|
| Mac | arm64, x86_64 | `deploy/macos/looma-installer.sh` | Homebrew native (default) or Docker Desktop. On Intel, the semantic stack always runs in Docker. |
| ODROID | arm64 | `deploy/odroid/looma-installer.sh` | native (default) or Docker |
| Other Linux | amd64, arm64 | `deploy/linux/looma-installer.sh` | Docker Engine, installed if missing (`get.docker.com`, or the distribution's packages on Arch, openSUSE and Alpine) |
| Windows 10 2004+ / 11 | amd64, arm64 | `deploy\windows\install-looma.cmd` (double-click) | Docker Desktop on WSL 2. Enables WSL, restarts, and continues by itself after logon |

All Docker images build natively on both CPUs: the base images are multi-arch, and
Piper, torch and zvec publish Linux builds for amd64 and arm64. MongoDB is the one
exception. 5.0 needs ARMv8.2-A, so on an arm64 CPU without `asimdhp` in
`/proc/cpuinfo` (Raspberry Pi 4, ODROID-N2) the installers build `looma-db` from
`mongo:4.4.29-focal` (`LOOMA_MONGO_IMAGE`, a build argument of
`mongo-dump/Dockerfile`).

The Linux and Windows installers write their settings into the installed repo's
`.env` (`COMPOSE_PROFILES`, content paths, `LOOMA_MONGO_IMAGE`, feature flags).
Docker Compose reads that file on its own, so `docker compose up -d` in the
installed folder always starts Looma the same way. Looma starts at boot
(`looma.service` on Linux) or at logon (Docker Desktop autostart plus the `Looma`
scheduled task on Windows), on `http://localhost:48080/home`.

Offline: `deploy/linux/looma-installer.sh build-bundle` saves the images for its
CPU into `deploy/linux/offline/looma-images-<arch>.tar`. The Windows installer
uses the same file name under `deploy\windows\offline\`, plus
`DockerDesktopInstaller-<arch>.exe`. When an installer finds the file, it loads it
instead of building.

## 5. Apache configuration

### 5.1 Clean URLs

All configurations have the same list of rewrite rules (`[NC,L]`). The installer template says "Keep this list in step with docker_httpd.conf".

| URL | Page |
|---|---|
| `home` | `looma-home.php` |
| `library` | `looma-library.php` |
| `search` | `looma-library-search.php` |
| `chapters`, `activities`, `dictionary` | `looma-<name>.php` |
| `video`, `image`, `pdf`, `text`, `audio` | `looma-play-<name>.php` |
| `lesson`, `slideshow`, `map` | `looma-play-<name>.php` |
| `html`, `epaath`, `wikipedia`, `web`, `book` | `looma-<name>.php` |
| `game`, `games`, `game-list` | `looma-<name>.php` |
| `histories`, `history`, `calculator`, `info`, `settings`, `maps`, `paint`, `clock` | `looma-<name>.php` |
| `activity` | `looma-log-viewer.php` |

A new page needs a new rule in each configuration, or a link to `looma-<name>.php`.

### 5.2 Common settings

- `DocumentRoot <root>/Looma`
- `Alias /content/`, `/ePaath/`, `/maps2018/` to the folders next to `Looma/`
- `DirectoryIndex index.php index.html`
- `ErrorDocument 404 /looma-404.php`
- `ServerTokens ProductOnly`

### 5.3 Differences

| Target | Differences |
|---|---|
| Docker (`docker_httpd.conf`) | Listens on 8080, 80, 443. Redirects `/content` to looma.website. No content aliases. |
| ODROID native (installer template) | `<VirtualHost *:80>`, `AllowOverride All`. `SetEnv` for search, AI, OTLP and box identity. `/ePaath` points to `${LOOMA_ROOT}/ePaath`. |
| AWS | Bitnami. HTTPS redirect, redirect from `www`, Let's Encrypt. |
| CEHRD | Simple virtual host without rewrite rules and without content aliases. |
| Mac | Homebrew paths. Listens on 80, 8080, 443. |

On the developer Mac, `AllowOverride None` is set, so `.htaccess` files have no effect.

## 6. Known problems

| # | Problem |
|---|---|
| 1 | Some configurations in `Looma System Files/` are not correct: `apache-looma-specific-settings.conf` uses `${SRVROOT}` and example paths. `looma box/apache2(for looma c2).conf` uses Mac paths. `looma box/httpd for looma box.conf` is a Mac configuration. |
| 2 | The root `php.ini` is the AWS/Bitnami file, not a general file. |
| 3 | `header.php` contains fixed IP addresses for CEHRD and for the time zone. |
| 4 | The repository root contains files that are not used: `docker` (empty file), `nohup.out`, `looma-observability-stack-backup-2026-05-15.zip`, several `composer*` files, `vendorPHP7/`. |
