# Release and update processes

This document describes how to make a Looma release and how deployed boxes and PCs get it.
For the installation of a new box, see [deployment.md](deployment.md).

## 1. Overview

```
Developer Mac                         rsync.net                  Deployed systems
-------------                         ---------                  ----------------
1. version + CHANGE LOG
2. loomaarchive release ──rsync──►  Looma/        ◄──rsync──  Looma box  (loomaupdate)
   (mongodump, timestamp)            content/      ◄──rsync──  Windows PC (AutoUpdateLoomaWin.cmd)
                                     preview/Looma             USB stick  (loomaUSB) ──► box without internet
3. sync-to-external-disk.sh ─────────────────────────────────► installer disk ──► new ODROID box
```

The release is a copy of the `Looma/` folder (code and database dump) and of `content/`.
The file `archivetimestamp.txt` tells a box if a new release exists.

## 2. Make a release

1. Write the new version in `includes/looma-version`. This is one line, for example `Release 7.4 AUG 2026`. The page `/info` shows it.
2. Add an entry at the top of `CHANGE LOG`. Use the format `YYYY MM - version X.Y`, then one line for each change.
3. Commit the changes.
4. On the developer Mac, run:

   ```bash
   loomaarchive release          # or: loomaarchive preview
   loomaarchive release dryrun   # to see what changes, without a copy
   ```

   The script `looma shell scripts/loomaarchive` does these steps:

   1. It sets the release date in MongoDB: `version_number {_id:'revisionDate'}.date` (`loomaMongoSetDate`).
   2. It moves the old dump to `~/Desktop/LoomaMongoDumps/dump_<date>`.
   3. It runs `mongodump --db looma` into `Looma/mongo-dump/dump`.
   4. It writes the current time (epoch seconds) to `Looma/archivetimestamp.txt`.
   5. It copies `Looma/` to rsync.net (`Looma`, or `preview/Looma` for a preview).
   6. Optionally, it copies `content/` to rsync.net.

5. If the release goes to new ODROID boxes, update the installer disk (see section 5).
6. To publish the Docker images, run `make publish-db` and `make publish-web`.

The script assumes the Mac layout `/usr/local/var/www/{Looma,content}`.
`loomaarchiveS3` is an old version for AWS S3. Do not use it.

## 3. Update a Looma box

### 3.1 With the `loomaupdate` command

`loomaupdate` is in `/usr/local/bin`. It loads `/var/www/html/Looma/looma shell scripts/loomaupdater`.

1. Open a terminal on the box.
2. Run:

   ```bash
   loomaupdate            # or: loomaupdate dryrun, loomaupdate preview
   ```

3. Select the source:
   - `U` — a USB stick with the name `LOOMA` and a folder `loomaupdate/` (FAT32 or exFAT)
   - `I` — the internet (rsync.net)
4. Optionally, do the speed test.

The script then does these steps:

1. It compares the local and remote `archivetimestamp.txt` for `Looma` and for `content`. It copies only a folder that has a newer time.
2. It copies the files with `rsync`. It does not copy `vendor/` and `composer*` files. For content, it compares only file sizes (`--size-only`).
3. It restores the database: `mongorestore --drop --db looma Looma/mongo-dump/dump/looma/`.
4. It imports the default logins (`mongoimport loomausers.logins --mode upsert`) from `defaultlogins.json`, then deletes that file.
5. It clears the Chromium cache.

**Warning:** `mongorestore --drop` replaces the `looma` database. Changes made on the box in `looma` are lost. Changes in `loomalocal` stay.

### 3.2 With a USB stick

1. On a computer with internet, run `loomaUSB` (or `loomaUSBer`). The script copies the release from rsync.net to the USB stick.
2. Put the stick into the box.
3. Run `loomaupdate` and select `U`.

### 3.3 With the web page (does not work)

`looma-update.php` (login level `exec`) calls `looma-updater.php`. This page does not work at this time. See section 7.

## 4. Update a Windows school PC

Run `Looma System Files/looma PC/AutoUpdateLoomaWin.cmd`.

1. Select what to update in the menu. Defaults: content YES, Looma YES, maps NO, ePaath NO, Apache NO.
2. The script runs these steps:
   1. `wsl --update`.
   2. `update_looma.sh` (rsync of `Looma/`).
   3. It makes a backup of the scripts in `C:\xampp\Linux\` and copies the new scripts.
   4. Optionally, it copies the new `httpd.conf`. You must restart Apache yourself.
   5. It updates the content with `update_content-d.sh` if `D:\Looma\content\` exists, else with `update_content-c.sh`.
   6. It runs the ePaath and maps scripts if they are selected.
   7. It runs `update_database.cmd`: it drops the `looma` database, restores the dump and imports the logins.
   8. It clears the Chrome and Edge caches.
3. If a step fails, the script tries again 4 times, with 900 seconds between tries.
4. The log is in `%TEMP%\_AutoUpdateLoomaWin.Log`.

## 5. Update the installer disk for ODROID boxes

1. Connect the external disk.
2. Run:

   ```bash
   deploy/sync-to-external-disk.sh
   ```

   The script looks for the disk in `/run/media/$USER` and `/media/$USER`. It finds the repository copy by the file `looma-TTS.php`, else it uses `<disk>/Looma/Looma`. `LOOMA_DISK_TARGET` sets a different target. It does not write into a folder that is not empty and is not a Looma folder.

3. Optionally, build new search artifacts with `deploy/odroid/build-search-artifacts.sh` (see [ai-and-search.md](ai-and-search.md)).
4. Optionally, make new offline bundles with `looma-installer.sh build-bundle all`.

To run step 2 automatically after each commit, enable the git hook one time:

```bash
git config core.hooksPath .githooks
```

The hook writes its log to `.git/sync-to-external-disk.log`.

## 6. Update the Docker database

The `looma-db` image contains `mongo-dump/dump`. The container restores it only at the first start.

1. Make a new dump, or get it from the release.
2. Build the image again: `docker compose build looma-db`.
3. Remove and create the container again: `docker compose up -d --force-recreate looma-db`.

The data is in the container, not in a volume. Step 3 deletes all changes in the old container.

## 7. Known problems

| # | Problem |
|---|---|
| 1 | The version numbers do not agree. `includes/looma-version` says 7.4, the newest `CHANGE LOG` entry is 7.33, and the commit messages say 7.33c and 7.5. |
| 2 | Release notes PDFs exist only up to version 5.6. |
| 3 | `looma-updater.php` does not work: the rsync address has user and host in the wrong order, the code stops with `exit` after the code update, and the "content" branch copies `Looma/` again. |
| 4 | The rsync.net passwords and account details are in the update scripts in plain text (`update_*.sh`, `loomaupdater`, `looma-updater.php`). Move them out of the repository and change them. |
| 5 | `loomaupdater` does not copy `vendor/` and `composer*`. Changes to PHP libraries do not reach the boxes. |
| 6 | The repository contains old copies of the update scripts (`loomaupdater copy`, `OLD`, `SILENT`, `20251002`, `looma PC/old versions/`). |
