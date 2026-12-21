# Known issues

This document collects the most important problems found during the documentation work (December 2026).
Each topic document has its own detailed list. This list gives the problems with the highest risk first.

## 1. Security

| # | Problem | Location | Action |
|---|---|---|---|
| S1 | Passwords, API keys and tokens are in the source code: Gmail SMTP account, ipinfo.io and freegeoip tokens, RapidAPI keys, rsync.net accounts. | DBU `sendmail`, `includes/looma-log-user-activity.php`, `js/looma-extract-from-PDF.js`, `looma shell scripts/dictionary/newWordToDictionary`, `getLatLongFrmIPWithCurl`, `looma-updater.php`, `loomaupdater`, `Looma System Files/looma PC/update_*.sh` | Change all these secrets. Move them to environment variables or files that git ignores. Remove them from the git history. |
| S2 | All access checks use cookies (`login`, `login-level`). The browser can set these cookies. | `includes/looma-isloggedin.php` | Use PHP sessions on the server. |
| S3 | Many pages send a redirect to the login page but do not stop. The page still runs. | `looma-register-user.php`, `looma-import-content.php`, `looma-update.php`, `looma-updater.php`, `looma-edit-*.php`, `looma-content-request.php` | Add `exit` after each `header('Location: …')`. |
| S4 | Passwords use `sha256(password + salt)`. | `includes/looma-utilities.php` `encrypt()` | Use `password_hash()` and `password_verify()`. |
| S5 | The password change does not check the old password. | `looma-change-password.php` | Check the old password first. |
| S6 | `looma-library-utilities.php` has no login check. It lists any folder (`fp`) and can insert activities. | `looma-library-utilities.php` | Add a login check. Limit `fp` to `../content`. |
| S7 | Any logged-in user can change any field of any collection (`updateByID`, `deleteField`). | DBU | Limit the collections and fields. |
| S8 | User input goes into regular expressions and HTML without escape. | dictionary lookup, `looma-play-map.php` | Escape the input. |
| S9 | The observability backend has no authentication. Grafana uses `admin`/`admin`. | `observability/` | Keep the data server on the LAN only. Change the Grafana password. |
| S10 | `looma-admin-chapters.php` sends form data to an external server. | `looma-admin-chapters.php` | Delete the file. |

## 2. Functions that do not work

| # | Problem | Details |
|---|---|---|
| F1 | Game editor and history editor do not save | [features.md](features.md), 14 |
| F2 | Web updater (`looma-updater.php`) | [release-and-updates.md](release-and-updates.md), 7 |
| F3 | Media files in Docker (Piper fixed in December 2026) | [deployment.md](deployment.md), 3.6 |
| F4 | "Did you mean" on boxes; no LLM in Docker | [ai-and-search.md](ai-and-search.md), 9 |
| F5 | AI feedback loop | [ai-and-search.md](ai-and-search.md), 7.2 |
| F6 | `lang_switch` telemetry events refused | [observability.md](observability.md), 6 |
| F7 | Theme selection is lost | [features.md](features.md), 14 |
| F8 | File upload page | [features.md](features.md), 14 |

## 3. Documentation and configuration that do not agree with the code

| # | Problem | Details |
|---|---|---|
| D1 | README-ODROID.md and the installer | [deployment.md](deployment.md), 4.9 |
| D2 | Search backend: looma-ai on boxes, looma-search in Docker | [ai-and-search.md](ai-and-search.md), 1.2 |
| D3 | Version numbers (7.33, 7.4, 7.5) | [release-and-updates.md](release-and-updates.md), 7 |
| D4 | `looma-ai/README.md`, `README-ZVEC.txt`, `observability/README.md`, `RESTORE.md` | [ai-and-search.md](ai-and-search.md), 9; [observability.md](observability.md), 6 |
| D5 | `BUILD_NOTES.md`, `./looma` script, Makefile | [deployment.md](deployment.md), 3.6 |
| D6 | The comment at the top of `generate_subtitles.py` says that Whisper translates Nepali speech. The code uses NLLB. | [video-subtitles.md](video-subtitles.md) |

## 4. Old and duplicate files

- Drafts: `*NEW.php`, `*GOOD*`, `*SKIP*`, `*OLD*`, `includes/looma-search copy.php`, `includes/headerNEW.php`, `includes/mongo-connectNEW.php`.
- `observability/looma-led-status copy/` (identical copy), `observability/clickhouse/`, `observability/coroot/`.
- `looma-game-utilities.php`, `looma-mapgames.php`, root `header.php`, `search.py`, `load_models.py`.
- Root clutter: `docker` (empty file), `nohup.out`, `looma-observability-stack-backup-2026-05-15.zip`, several `composer*` files, `vendorPHP7/`.
- `looma shell scripts/` and `looma shell scripts/dictionary/` contain the same scripts.

Before you delete a file, search for references to it (`include`, `require`, `<script src>`).
