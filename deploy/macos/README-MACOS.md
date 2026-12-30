# Looma on macOS — one installer, one script

This is the macOS version of [`deploy/odroid/`](../odroid/README-ODROID.md), and it works the
same way. Everything the Mac needs is in **`looma-installer.sh`**: the interactive form,
the native install, the Docker install, the offline install, the start/stop at login,
the checks after install, and the offline-bundle builders.

The **disk is the installer**. Run the script from the disk, on the Mac. When it
finishes, the Mac does not need the disk. **Eject it** and use it for the next Mac.

```bash
/Volumes/<DISK>/Looma/Looma/deploy/macos/looma-installer.sh
```

> **Do not run it with `sudo`.** Homebrew does not run as root. Run the script as the
> desktop user, the account that will use Looma. It asks for your password once and
> uses `sudo` only for the steps that need it: creating `/usr/local/var/www` and
> changing the energy settings.

The install is **unattended**: once it runs it asks nothing more (apart from your
password, once) and uses the defaults, changed by any flags. If the Xcode Command
Line Tools are missing, it opens Apple's installer and waits for it to finish. Docker
Desktop's licence is accepted for you. To choose the options in a menu instead, add
`--form`: the same navigable menu as the ODROID's. If the Mac has Homebrew, the form
offers to install the menu program (`newt`); otherwise it is shown as plain text.
`../install.sh` runs this script on its own when it detects a Mac. It works on
**Apple Silicon (arm64) and Intel (x86_64)**. On an Intel Mac, the zvec stack always
runs in Docker Desktop, because torch and zvec publish no macOS x86_64 wheels. The
rest of a native install stays native:

```
=== Looma macOS installer ===
   1) Deployment ............ native
   2) Observability ......... none
   3) Box name (obs tag) .... looma-mac (this Mac's hostname)
   4) zvec .................. off  (search + AI + exams)
   5) zvec deploy ........... (turn zvec on first)
   6) piper deploy .......... on the Mac
   7) Mimic TTS ............. on  (optional, English only)
   8) School content ........ not on the disk — install without it
   9) Kiosk at login ........ on
  10) Kiosk URL ............. http://localhost/home
  11) Never sleep ........... yes  (restart after power loss)
  12) Install root .......... /usr/local/var/www
  13) ==> Review and install
  14) Quit without changing anything
```

**`content/` is optional.** Without it next to the repo (for example, a plain `git
clone`), Looma installs and runs without books, PDFs, videos and ePaath. `--no-content`
skips the copy even when the disk has it. To add the content later, copy it to
`/usr/local/var/www/content`, or run the installer again with it on the disk (this also
adds the chapter text to the semantic search).

## What is the same as the ODROID, and what is different

The steps are the same: the form or the flags, then the install source is detected
(the disk bundle if there is one, otherwise the internet), then the install, then
`verify`. Running the installer again is always safe. Only the parts that depend on
the operating system are different:

| ODROID | macOS | Why |
|---|---|---|
| `sudo ./looma-installer.sh` | `./looma-installer.sh` (no sudo) | Homebrew does not run as root |
| apt, focal `.deb` files | Homebrew | |
| systemd units (`looma-piper.service`, …) | LaunchAgents in `~/Library/LaunchAgents/com.looma.*` | They start when the user logs in |
| `/etc/looma-odroid.env` | `/usr/local/var/looma/looma-macos.env` | |
| `/var/www/html` | `/usr/local/var/www` | The same root as the developer Macs and `../content` in the code |
| Apache `sites-available/looma.conf` | `$(brew --prefix)/etc/httpd/extra/httpd-looma.conf`, added to `httpd.conf` between two marker lines | `httpd.conf` is backed up to `httpd.conf.looma-backup` |
| MongoDB 5.0 / 4.4 | `mongodb-community@7.0` | No ARMv8.2 limit on a Mac |
| PHP 7.4 + `vendor/` | Homebrew PHP 8.x + `vendorPHP8/`, `pecl` mongodb **2.1.x** | `vendorPHP8` needs `ext-mongodb ^2.1` |
| Piper in Docker by default | Piper **on the host** by default (`piper_macos_*` from rhasspy/piper `2023.11.14-2`); `--piper docker` for the container | No VM in the audio path |
| zvec stack in Docker by default | zvec stack **on the host** by default: venv with Python 3.11 + `llama.cpp` from Homebrew; `--sidecars docker` for the container (always used on Intel) | torch installs on an Apple Silicon Mac. In Docker, every request goes through a VM |
| Containers use host networking | Ports published on `127.0.0.1`; containers reach the Mac through `host.docker.internal`. The local LLM always runs on the Mac | Docker Desktop has no host networking by default |
| Swapfile | — | macOS manages swap itself |
| CPU frequency cap | **Never sleep** (`pmset`: no sleep, no display sleep, restart after a power cut) | A Mac does not have the ODROID's power problem. A kiosk Mac must not go to sleep |
| `.desktop` kiosk + Desktop icon | `com.looma.kiosk` (Chrome `--kiosk` at login) + `~/Desktop/Start Looma.command` | |

## Installing a Mac, step by step

### 1. Prepare the disk (once)

The layout is the same as for the ODROID:

```
<DISK>/Looma/                 <- content/, maps2018/, ePaath/, llm-models/ (optional)
<DISK>/Looma/Looma/           <- the repo: this installer, mongo-dump/, search-index/
```

> **Disk format:** use **exFAT** or **APFS**. macOS can only read **NTFS**, not
> write to it. It cannot open **ext4**, the ODROID's usual format, at all. A disk
> that only works on the ODROID will not work here.

Optional: to install AI search without building the index on each Mac, put a
`looma-ai-data/` folder (with `zvec/` inside it) next to `content/`. You can copy it
from a Mac or a PC that has already built the index. The installer copies it in
automatically.

### 2. Run the installer on the Mac

1. Plug in the disk. If macOS asks whether Terminal can access a removable volume,
   click **Allow**.
2. If the Mac does not have the Xcode Command Line Tools, the installer opens the
   installation window and stops. Finish that installation and run the installer
   again.
3. Run it:

```bash
/Volumes/<DISK>/Looma/Looma/deploy/macos/looma-installer.sh
```

Without flags it installs with the defaults. With options:

```bash
./looma-installer.sh install --native                # app + TTS only (default)
./looma-installer.sh install --native --search       # + semantic search, AI Assistant, exams
./looma-installer.sh install --docker                # everything in Docker Desktop
```

### 3. What the native install does

1. Installs Homebrew if it is missing (only with internet). Then installs `httpd`,
   `php`, `python@3.11`, `rsync`, `mongodb-community@7.0`, `mongodb-database-tools`
   and `mongosh`. Formulae that are already installed are not upgraded.
2. Builds the PHP `mongodb` extension 2.1.x with `pecl`. This includes the fix for
   the common `pcre2.h not found` error. Writes `conf.d/zz-looma.ini` with the
   values from `docker_php.ini`. The Mac's own `php.ini` is not changed.
3. Copies the repo to `/usr/local/var/www/Looma`, and copies `content/`,
   `maps2018/` and `ePaath/` **in place** (`rsync --size-only`, so it does not
   copy 80 GB again). Adds `.metadata_never_index`, so Spotlight does not index
   the content.
4. Configures Apache on **:80**. macOS lets a normal user listen on port 80, so
   `httpd` stays a user LaunchAgent (`brew services`). The vhost is the same as the
   ODROID's: RewriteRules, `/content`, `/maps2018`, `/ePaath`, and
   `LOOMA_SEMANTIC`/`LOOMA_AI`. Before restarting, it runs `httpd -t`. If Apache
   rejects the configuration, the installer **restores `httpd.conf`** and stops.
5. Starts MongoDB and restores `mongo-dump/dump` (`--drop`) and the default
   logins (`--mode=upsert`). A MongoDB older than 4.2 is replaced, and its database
   is dumped first to `/usr/local/var/looma/backups/`. A data directory that an
   older MongoDB wrote is moved to `…/mongodb.incompatible-<date>`.
6. **Piper**: binary + voices (the same quick voices as on the ODROID) + venv with
   Flask + LaunchAgent `com.looma.piper`. The installer first synthesizes a test
   sentence with the binary. A binary that does not speak is reported during the
   install, not later in a classroom.
7. **Mimic** (optional): compiled on the Mac.
8. **zvec** (if on): `pip install` of the `looma-ai` requirements, local LLM
   (`llama-server` on :8091), `com.looma.ai` on :8089, chapter ingestion, and the
   indexes are **built in the background**. When the build finishes, `looma-ai`
   restarts. If the requirements fail to install, the stack is removed and the app
   hides the three features (as on the ODROID). With `--sidecars docker`, `looma-ai`
   is a container instead (`docker-compose.native.yml`, project `looma-native`).
9. Kiosk at login, a `Start Looma` shortcut on the Desktop, energy settings, and
   `verify`.

### 4. Check that it works, then eject the disk

`verify` runs automatically at the end. You can run it again at any time:

```bash
/usr/local/var/www/Looma/deploy/macos/looma-installer.sh verify
```

It checks the app, the content (on disk **and** over HTTP), maps2018, ePaath,
MongoDB, Piper (English and Nepali voices, a real synthesis with its latency),
looma-ai and the LLM (if installed), and whether each component **starts at login**.

### 5. Automatic login (kiosk)

Everything starts **when the user logs in**: LaunchAgents and `brew services`.
For a classroom Mac, turn on *System Settings → Users & Groups → Automatically log in
as …*. This option is **not available while FileVault is on**. `verify` warns you if
automatic login is off.

## Commands

| Command | What it does |
|---|---|
| `./looma-installer.sh` | Unattended install with the defaults |
| `./looma-installer.sh install [flags]` | Unattended install; flags change the defaults. `--form` opens the menu |
| `./looma-installer.sh up [--build]` | Starts Looma. **Native**: `brew services start` + LaunchAgents. **Docker**: `docker compose up` (what `com.looma.stack` runs at login) |
| `./looma-installer.sh down [--volumes]` | Stops Looma. `--volumes` only applies to Docker, and it **deletes** the data |
| `./looma-installer.sh status` | Services, agents, containers, and who is using each port |
| `./looma-installer.sh verify` | The checks above. Returns non-zero if something failed |
| `./looma-installer.sh build-bundle native\|docker\|all` | Builds the **offline** payload, on a Mac **with internet** and the **same CPU** |

Unlike on the ODROID, `up`/`down` work for **both** deployments. On native they
start and stop the Homebrew services and the LaunchAgents. So there is no unit that
can turn off Piper by mistake. This was the cause of the "mute box" problem on the
ODROID.

### Install flags

| Flag | Effect |
|---|---|
| `--native` / `--docker` | **native is the default** |
| `--search` / `--no-search` | Semantic stack (search + AI Assistant + exams). **Off by default** |
| `--sidecars host\|docker` | Native only: where the zvec stack runs (default `host`) |
| `--piper host\|docker` | Native only: where Piper runs (default `host`) |
| `--no-content` | Do not copy `content/`, even if it is on the disk |
| `--offline` / `--online` | Sets the install source. Normally it is detected automatically |
| `--www PATH` | Install root (`/usr/local/var/www`) |
| `--kiosk-url URL` / `--no-kiosk` | Kiosk at login |
| `--no-mimic` | Do not install Mimic |
| `--no-energy` | Do not change the sleep settings (for a personal laptop) |
| `--remote-obs IP` / `--no-observability` | Telemetry. Turned on automatically when the data server answers on `:4318`. The app's traces need nothing else; the log/metric agents (Vector, Metricbeat) are containers, so choosing `--remote-obs` (or "remote" in the form) installs Docker Desktop if it is missing |
| `--box-name NAME` | The Mac's name in the observability data |
| `--bundle-dir PATH` | Where the offline bundle is |

ODROID-only flags (`--swap*`, `--cpu-max-freq`, `--user`)
are accepted and ignored with a warning, so you can use the same commands on both.

The state directory is `/usr/local/var/looma`. To change it, set
`LOOMA_STATE_DIR=/other/path` in the environment.

## Mac layout after install

```
/usr/local/var/www/Looma/          <- repo (this script is in deploy/macos/)
/usr/local/var/www/content/        <- content
/usr/local/var/www/maps2018/  /ePaath/
/usr/local/var/www/piper/          <- Piper binary + dylibs + voices/
/usr/local/var/www/voices/         <- Mimic voices
/usr/local/var/looma/
    looma-macos.env                <- what was installed (read by up/down/verify)
    venv/  hf/  ai-data/  llm-models/
    bin/   (mimic, looma-kiosk.sh, looma-build-indexes.sh)
    logs/  (one log per LaunchAgent + index-build.log)
~/Library/LaunchAgents/com.looma.{piper,ai,llm,kiosk,stack}.plist
$(brew --prefix)/etc/httpd/extra/httpd-looma.conf
```

## Docker install

`--docker` uses the repo's `docker-compose.yml` with **Docker Desktop**. Piper runs
inside `looma-web`, as on the ODROID's Docker deployment. The installer:

1. installs Docker Desktop (from the bundle's `Docker.dmg`, or with `brew install
   --cask docker`), adds the install root to its file-sharing list (it restarts Docker
   Desktop if it was already running), starts it, and sets it to start at login;
2. stops a previous native deployment (LaunchAgents, `httpd`, MongoDB);
3. copies the repo and, if present, `content/`, `maps2018/` and `ePaath/`, then writes
   the env file;
4. registers `com.looma.stack` (runs `up` at login) **before** the first start, so a
   failed first start recovers at the next login;
5. `up --build`, then the prebuilt `search-index/` (if it is on the disk) goes into
   the `looma_search_index` volume, then chapter ingestion, `rebuild`, and `verify`.

App on `http://localhost:48080/home`.

## Offline install

As on the ODROID, there are two phases. **Phase 1**, on a Mac with internet, with the
**same CPU** (Apple Silicon or Intel) and, for native, the **same major macOS
version** as the target Macs, because Homebrew bottles depend on the macOS version:

```bash
./looma-installer.sh build-bundle native     # bottles + MongoDB tap + piper + voices + wheels + mongodb.so + LLM + HF
./looma-installer.sh build-bundle docker     # Docker.dmg + images/looma-images.tar
```

**Phase 2**: on the target Mac, the bundle is detected and used without asking.

> **Limits of the native offline install.** **Homebrew itself must already be
> installed**: it cannot be installed without internet. Also, the bundled
> `mongodb.so` only works with the **same PHP minor version** it was built for. Use
> the Docker install if you need a Mac that has never been online.

## Health endpoints

| Service | Endpoint | Native | Docker |
|---|---|---|---|
| App | `http://localhost/home` · `http://localhost:48080/home` | :80 | :48080 |
| Piper TTS | `http://127.0.0.1:5002/health` | ✓ | inside `looma-web` |
| looma-ai (search + assistant) | `http://127.0.0.1:8089/health` | ✓ | ✓ |
| Local LLM | `http://127.0.0.1:8091/health` | ✓ | — |
| Search (Docker) | `http://127.0.0.1:46333/health` | — | ✓ |

## Troubleshooting

- **The page does not open on `:80`**: `./looma-installer.sh status` shows who is
  using the port. A `httpd` from macOS itself (`/usr/sbin/httpd`, started by hand)
  blocks Homebrew's: `sudo apachectl stop`. Apache's logs are in
  `$(brew --prefix)/var/log/httpd/`.
- **Pages show a database error**: PHP does not have the extension, or it has the
  wrong version. Check with `php -m | grep mongodb` and
  `php -r 'echo phpversion("mongodb");'` (it must be 2.1.x or later).
- **Piper does not speak**: `tail /usr/local/var/looma/logs/com.looma.piper.log`.
  To test the binary by hand:
  `echo hi | DYLD_LIBRARY_PATH=/usr/local/var/www/piper /usr/local/var/www/piper/piper --model /usr/local/var/www/piper/voices/en_US-amy-low.onnx --output_file /tmp/t.wav`.
  `Library not loaded` means the dylibs next to the binary are missing. A Gatekeeper
  dialog means the quarantine flag is set: `xattr -dr com.apple.quarantine /usr/local/var/www/piper`.
- **Search answers nothing just after the install**: the indexes are building in the
  background (`tail -f /usr/local/var/looma/logs/index-build.log`).
- **Nothing starts after a reboot**: nobody logged in. Turn on automatic login (see
  step 5).
- **Restoring the original Apache**: `cp $(brew --prefix)/etc/httpd/httpd.conf.looma-backup $(brew --prefix)/etc/httpd/httpd.conf && brew services restart httpd`.
