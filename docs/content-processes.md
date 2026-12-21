# Content and data preparation processes

This document describes how content and metadata get into Looma outside the normal editors.
Most scripts are in `looma shell scripts/` (in this document: **LSS**).

Other processes have their own documents:

- Video subtitles: [video-subtitles.md](video-subtitles.md)
- PDF chapters to HTML: `looma shell scripts/README-pdf2chapterhtml.md`
- AI index and search index: [ai-and-search.md](ai-and-search.md)

## 1. General rules for the scripts

### 1.1 How to run a mongo script

Most `.js` files and files without an extension are scripts for the **legacy `mongo` shell**. They use `cat()`, `listFiles()`, `md5sumFile()`, `passwordPrompt()` and the old `insert`, `update`, `remove` and `save` functions. Many do not work in `mongosh` without changes.

1. Go to the folder of the script. The scripts read their input files from the current folder.

   ```bash
   cd "looma shell scripts"
   ```

2. Start the shell on the `looma` database:

   ```bash
   mongo looma
   ```

3. Set the run mode, then load the script:

   ```javascript
   var param = 'dryrun'; load('importMetadataNEWresources.js')
   ```

4. Read the output. If it is correct, run the script again with `var param = 'run'`.

### 1.2 The `param` variable

| Test in the script | Effect | Scripts |
|---|---|---|
| `param === 'run'` | Writes only when `param` is exactly `run` | `importMetadata*.js`, `removeCH_IDs.js`, `removeBADCh_ids.js`, `CH_IDsGeneric`, `fixCH_IDs`, `duplicates*`, `importGames.js` |
| `param !== 'dryrun'` | Writes for **all values except** `dryrun`. A typing error such as `'dry'` writes to the database. | `importCH_IDs`, `importNCH_IDs`, `importChapters`, `importNChapters`, `importChapterLen`, `importCH_IDsForEpaath`, `importEpaathKeywords`, `registerlessons` |
| no test | Writes immediately | many one-time fix scripts (see each process) |

If `param` is not set, the scripts stop with an error.

### 1.3 Before a script writes

1. Make a backup of the collection:

   ```bash
   mongodump --db looma --collection activities --out ~/backup-$(date +%Y%m%d)
   ```

2. Do a dry run if the script has one.
3. Do the real run.
4. Examine some changed documents in `mongosh`.

### 1.4 Chapter ID (ch_id)

A chapter ID has this format: grade + subject code + 2-digit chapter number + optional `.NN` section.
Examples: `6M05.05`, `10EN11`, `1SF01.06`. A textbook prefix is grade + subject, for example `8SS`.

| Location | Pattern |
|---|---|
| PHP, `includes/looma-utilities.php` line 22 | `/^([1-9]\|10\|11\|12)(M\|N\|S\|SF\|SS\|EN\|H\|V)([0-9][0-9])(\.[0-9][0-9])?$/` |
| JS, `js/looma-utilities.js` (`LOOMA.CH_IDregex`) | `([1-9]\|10\|11\|12)(EN\|ENa\|Sa\|S\|SF\|Ma\|M\|SSa\|SS\|N\|H\|V\|CS)[0-9]{2}(\.[0-9]{2})?` |

**Note:** On `master`, the pattern is in one file, `includes/looma-ch_id.php`. This branch does not have that file yet.

- `chapters._id` is the ch_id.
- In `activities`, `ch_id` (English chapters) and `nch_id` (Nepali chapters) are **arrays**.

### 1.5 Activity metadata fields

`dn`, `ndn`, `fn`, `nfn`, `fp`, `nfp`, `ft`, `src`, `thumb`, `ch_id[]`, `nch_id[]`, `cl_lo`, `cl_hi`, `lang`, `key1`–`key4`, `lot`, `date`, `created_date`, `modified_date`, `mongoID`, `oleID`, `version`, `youtube`.

**Note:** The TSV importers write `cl_lo` and `cl_hi` as strings. Other scripts write numbers. Run `fixCL_LOandCL_HI.js` after an import.

### 1.6 Spreadsheet export

1. Run `exportActivities`. It exports the activities (not quiz, text and chapter) to `activities.csv`.
2. Open the CSV in Numbers. Numbers keeps the Nepali text correct.
3. Edit the data. Export it as UTF-8 TSV.

## 2. Register media files as activities (in the app)

**Page:** `looma-import-content.php` (login level `exec`). Backend: `looma-library-utilities.php`.

1. Copy the new files into a folder under `../content/`.
2. Open `looma-import-content.php`.
3. Go to the folder. The page shows which files are registered (same `fn` and `fp`).
4. Select the files that are not registered.
5. Edit the display names. Select the source (`khan`, `w4s`, `ted`, `CEHRD`, `PhET`, …).
6. Push **Register**. The page inserts `{fn, fp, ft, dn, src}` into `activities`.
7. Add the chapters, grades and keywords with process 3.

**Note:** The library page shows only registered files. A file that you copy into `content` is not visible until you register it.

## 3. Import metadata and chapter links from a TSV file

This is the main process for new resources.

### 3.1 TSV layout (17 or 18 columns)

| Column | 0 | 1 | 2–6 | 7 | 8 | 9 | 10–13 | 14 | 15 | 16 | 17 (optional) |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Field | `dn` | `ndn` | `ch_id1`–`ch_id5` | `cl_lo` | `cl_hi` | `lang` | `key1`–`key4` | `fn` | `nfn` | `ft` | `lot` |

- `lang` is `en`, `np` (or `ne`) or `both`.
- `ft` becomes lower case, except `ep`, which becomes `EP`.

### 3.2 Scripts

| Script | Finds the activity by | Input file | Use |
|---|---|---|---|
| `importMetadataNEWresources.js` | `fn` (or `nfn`) + `ft` | `data files/metadataNEWToImport.tsv` | New files. Writes `lot` and `date`. |
| `importMetadataEXISTINGresources.js` | `dn` (or `ndn`) + `ft` | `data files/metadataEXISTINGToImport.tsv` | Resources that are already in the database |
| `yojana/importMetadata.js` | `fn` → `nfn` → `fn` from a `url` column → `dn` → `ndn` (not case sensitive) | `infile`, default `data files/metadataToImport_New.tsv` | Newest. Updates, or inserts when no match is found (`allowInsert`). |
| `importMetadataForWorksheets.js` | `fn` + `ft='worksheet'` | `data files/metadataToImportforWorksheets.tsv` | Worksheets. Replaces `ch_id`. Checks the ch_id in `chapters`. |
| `importMetadata.js` | `fn` + `ft` | `metadataToImport.tsv` | Old. Do not use. |

Rules:

- The scripts add new ch_ids to the existing list. They do not add a ch_id two times.
- A cell that is not empty replaces the old value. An empty cell keeps the old value.
- The `importMetadata*` scripts do not check the ch_ids against `chapters`. Run `removeBADCh_ids.js` after the import (see 4).

### 3.3 Procedure

1. Export the spreadsheet as UTF-8 TSV with the columns of 3.1.
2. Copy the file to the input path of the script.
3. Do a dry run:

   ```javascript
   var param = 'dryrun'; load('importMetadataNEWresources.js')
   ```

4. Read the output. Correct the rows with "NOT FOUND" or "duplicate". The header row always gives one "NOT FOUND" line.
5. Do the real run with `var param = 'run'`.
6. Run `fixCL_LOandCL_HI.js`.
7. If the display names have quotes or spaces, run `fixDisplayNamesTrim` and `fixQuotedNDNs`.

### 3.4 Many files at one time

`batchYojana.js` runs the importer for each `.tsv` file in `tsv_dir`, and sets `lot` to the file name.

```javascript
var param = 'dryrun'; var tsv_dir = '<folder>'; load('batchYojana.js')
```

**Note:** `batchYojana.js` loads `importMetadata_New.js`. That file does not exist. Copy `yojana/importMetadata.js` to `importMetadata_New.js` first.

## 4. Add or remove chapter links

### 4.1 Add chapter links

| Script | Input | Columns | Effect |
|---|---|---|---|
| `importCH_IDs` | `ch_idsToImport.tsv` | `dn`, `src`, comma-separated ch_ids | Adds the ch_ids to all activities with this `dn` and `src`. Checks each ch_id. |
| `importNCH_IDs` | `nch_idsToImport.tsv` | `fn`, `dn`, ch_id list | **Replaces** `nch_id`. Remove quotes and spaces from the list first. |
| `importCH_IDsForEpaath` | `ch_idsToImportforEpaath.txt` | `dn`, version, `fn`, `oleID`, `cl_lo`, `cl_hi`, `ch_id`, `nch_id` | Replaces both lists for ePaath activities |
| `importNCH_IDSforEPaath` | `epaathch_idsToImport.tsv` | `oleID`, nch_ids | Nepali chapters of ePaath activities |
| `importCL_LO_CL_HI` | `cl_lo_hi_ToImport.txt` | `fn`, `dn`, `cl_lo`, `cl_hi` | Grade range |

### 4.2 Remove chapter links

| Script | Input | Effect |
|---|---|---|
| `removeCH_IDs.js` | `ch_idsToRemove.tsv` (`dn`, `ch_id1`–`ch_id5`, header row) | Removes the ch_ids from the **first** activity with this `dn` or `ndn` |
| `deleteCH_IDs.js` | `ch_idsToDelete.tsv` (`ndn`, `ch_id`) | Same, for Nepali resources (matches `ndn` only) |
| `removeBADCh_ids.js` | – | Removes all `ch_id` and `nch_id` values that do not exist in `chapters` |

**Warning:** These scripts find resources by display name. Two resources with the same name can be changed by mistake. There is no log, only the console output. Save the output.

## 5. Add a new textbook or edition

Do these steps in this order:

1. **Load the chapters.**
   - `importChapters` reads `chaptersToImport.csv` (comma-separated): `_id, pn, len, npn, nlen, ft, dn, ndn, key1–key4`.
   - `importNChapters` reads `nchaptersToImport.csv`: `_id, npn, nlen, ft, dn, ndn, key1–key4`.
   - Both scripts insert into `chapters` and skip IDs that exist.
   - A comma in `dn` or `ndn` breaks the CSV. A TSV file (for example `data files/Math123678.tsv`) must be converted to CSV first.
2. **Set page numbers and lengths.**
   - `importChapterLen` reads `chapterLenToImport.txt` (TSV; column 2 = `len`, column 4 = `nlen`).
   - `fixPageNumbers.js` reads `12SS new page numbers.txt` (`ch_id`, `npn`, `nlen`). The file name is fixed in the script.
   - `fixENpagenumbers.js` reads `pagenumberfixes.txt` (`ch_id pn`). No dry run.
3. **Convert the numbers.** Run `fixDictionaryLenTypes`. It converts `len`, `nlen`, `pn` and `npn` in `chapters` to integers. (The name of the script is wrong. It does not change the dictionary.)
4. **Add chapter keywords.** `tagchapters.js` reads `chapterkeywords.csv` (`ch_id, key1, key2, key3, key4`).
5. **Correct names.** `fixNDNs.js` reads `ndnsToFix.txt`. `displaynamefixes.js` reads `newdisplaynames.txt` (old and new name) and also renames lessons.
6. **Add the textbook document** to `textbooks` (`class`, `subject`, `prefix`, `dn`, `ndn`, `fn`, `nfn`, `fp`). The home page shows a grade only if `textbooks` has that class.
7. **Retire the old edition** (optional):
   - `CH_IDsGeneric` reads `prefixes.txt` (one prefix on each line, for example `1EN`). It adds `x` before the old ch_ids in activities (`1EN01.02` → `x1EN01.02`).
   - `removeChapterAttachments` adds `y` before the ch_ids of the books in the array `deletedbooks`. Edit the array first.
   - The old IDs stay, so you can find the resources and link them again.
   - **Do not** run `removeBADCh_ids.js` after this step unless you want to delete these old IDs.
8. **Correct the data types** (safe to run again): `fixCH_IDs`, `fixCHIDsToArray`, `fixCL_LOandCL_HI.js`.

To check a ch_id in the app, use `looma-chapterIDs.php` (login required).

**Do not run** `importChaptersToActivities` again. It makes duplicate activities.

## 6. ePaath (OLE Nepal) metadata

1. Run `importOLEePaath.js` with Node in the folder `www/ePaath/ePaath2022`. It reads `config/mainconfig.json` and prints a CSV: `dn, ndn, grade, subject, src, ft, version, id, OLE ID, subId, type, thumb`. For the Nepali activities, use `importOLEePaathNepali` (legacy mongo shell).
2. Edit the CSV in Numbers.
3. Import the activities and the chapter links with the scripts in 3 and 4.1.
4. Add keywords: `importEpaathKeywords` reads `new keywords for nepali epaaths.csv` (`oleID, key3, key4`).
5. Correct thumbnails: `fixEpaathWithNewThumbs` reads `ePaathThumbsCorrected.csv` (`oleID, thumb`).

**Note:** In `importOLEePaath.js`, `prefix` is not set. The OLE ID column shows `undefined<id>01`. Correct this before the import.

## 7. Games

1. Put the game JSON files in `data files/games/` (for example `8SS03.04_न्यायपालिका.json`).
2. Do a dry run:

   ```javascript
   var param = 'dryrun'; load('importGames.js')
   ```

   The script checks that each file has `title` and a known `presentation_type`. It skips titles that exist.
3. Do the real run. The script inserts each game into `games`, and an activity `{dn, mongoID, ft:'game', thumb:'images/games.png', ch_id:[…], lang, date}` into `activities`.
4. To change the metadata, run `importGameMetadata.js` with `gameMetadataToImport.tsv` (`title, ch_id, cl_lo, cl_hi`).

To find and remove duplicates: `duplicatesFind.js`, `duplicatesRemove.js` (activities), `duplicateGamesRemove.js` (games).

## 8. Dictionary

### 8.1 Collections

| Collection | Contents |
|---|---|
| `dictionary` | Words: `en`, `np`, `def`, `part`, `rw`, `plural`, `meanings`, `rand`, `ch_id` (object by subject prefix) |
| `dictionaryV2` | Migration target of 2022 (`meanings: [{part, def}]`) |
| database `staging` | Words before review |

Pictures are in `../content/dictionary images/<en>.jpg`. Sign language videos are in `../content/sign language/<En>.mp4`.

### 8.2 Checks (read only, safe)

| Script | Check |
|---|---|
| `dictionaryverify`, `dictionaryVerifyRequired` | Required fields `en`, `np`, `def`, `part`, and a valid part of speech |
| `dictionaryPrintDuplicates` | Duplicate words |
| `dictionaryFindMissingRoots` | Root words that are not in the dictionary |
| `dictionaryListWords`, `printDictionary.js` | Word lists |
| `dictionary/dictionaryCheckWordsIncluded.js` | Words from `../data files/dictionaryWordsToCheck.tsv`. Run it from `LSS/dictionary/`. |
| `checkPicturesExist` | Pictures for each word |
| `dictionaryManagementCommands`, `dictionary/dictionaryListWordsWithPictures` | Words without a picture (`ls`, `mongoexport`, `comm`) |

### 8.3 Changes

- In the app: `looma-edit-dictionary.php` (login level `admin` or `exec`).
- After many changes, open `looma-dictionary-admin.php`. It sets a new random `rand` value on all words. The games use this value to select random words.
- `dictionaryRemoveNullFields` removes empty fields.
- **Do not use** `dictionaryDeleteDuplicates` and `dictionaryDeleteExactDuplicates`. They use an invalid update operator.

## 9. Keywords (tags)

1. Write the keyword tree in Word with multilevel numbering (`1.2.3.4 Name`). Export it as text to `keywords.txt`.
2. Run `tagimport.js`. It builds the `tags` collection.
3. Run `tag-translate.js` with `keyword-translations.txt` (`english,nepali`). It sets `tags.ndn`.

**Note:** `tag-translate.js` does not translate the child keywords. The page `looma-edit-keywords.php` can only show keywords. Its "add" function is not implemented.

## 10. Find missing and duplicate files

| Script | Function |
|---|---|
| `FindActivtiesWithFileNotFound.js` | Lists activities whose file does not exist. Run it from the `Looma/` folder. Read only. |
| `textscan`, `textclean`, `textfileverify`, `textfilesUsed.js`, `textfilesWithoutActivities.js` | Check text activities against `text_files` |
| `lessonChecker`, `lessonverify` | Check lessons |
| `textfileDELETEunused` | **Deletes** unused text files. It cannot be undone. |
| `duplicatesFind`, `duplicatesFindMongoCommand.cmd` | Find activities with the same `dn` |

In the app, `looma-text-scan.php` shows the text files one by one for a review.

## 11. Maps

### 11.1 Country data

`enrich_country_geojson.py` adds missing country data (capital, population, highest point, time zone, GDP 2023) to the map GeoJSON files.

1. Make a backup of `../content/maps/json` and `../maps2018/json`.
2. Do a dry run:

   ```bash
   python "looma shell scripts/enrich_country_geojson.py" --dry-run
   ```

3. Write the changes:

   ```bash
   python "looma shell scripts/enrich_country_geojson.py" --write
   ```

Use `--maps-root` for a different folder. The script changes only missing properties.

### 11.2 Nepal data (`data/`)

| File | Used by |
|---|---|
| `nepal-provinces.min.json`, `nepal-roads.geojson` | `looma-roads-nepal.php` |
| `pokhara-supplement.geojson` | `js/looma-map.js` (adds Pokhara to the city layers) |

The repository does not record how these files were made.

### 11.3 Schools

```bash
mongoimport --db looma --collection schools --file schools.csv --type csv --headerline --useArrayIndexFields
```

Header: `name, nepali, address, district, lat, long, partner, color, geometry.coordinates.0, geometry.coordinates.1, geometry.type`.
Example file: `data files/Looma Schools only lat-long 2024 0203.csv`.

## 12. PDF processing

- **PDF chapters to HTML:** see `looma shell scripts/README-pdf2chapterhtml.md`. Note: `preeti.py` has a fixed path to `looma.js` on one developer PC. The generator of `jobs.json` is not in the repository.
- **OCR:** use OCRmyPDF with English and Nepali:

  ```bash
  find . -name '*.pdf' -exec ocrmypdf --force-ocr --rotate-pages --output-type pdf --optimize 2 -l eng+nep '{}' '{}.ocr.pdf' ';'
  ```

  Rename each `*.pdf.ocr.pdf` file to the original name after the run.
  **Note:** The file `OcrMyPdf multiple files command.txt` has a wrong dash in `–optimize`. Use the command above.

## 13. Historical one-time imports

These processes were done one time. Do not run the scripts again without changes. They contain fixed paths of one developer computer and they make duplicates.

| Process | Scripts | Notes |
|---|---|---|
| Khan Academy videos | `khannavigate`, `khanextract`, `looma-library-utilities.php?cmd=khanimport`, `khanfix`, `duplicatesRemove` | Paths under `/Users/skip/`. The import endpoint has no login check. |
| Wikipedia for Schools (2013) | `W4Snavigate`, `looma-library-utilities.php?cmd=w4simport`, `wikifixtags`, `wikiremoveduplicates`, `wikicorrectlessons`, `wikiremoveoldfiles`, `W4Sfix` | `W4Sextract` is not complete |
| W4S de-duplication (2026-11-09, on the box as root) | `w4s_find_duplicates.py`, then `w4s_dedupe.py /tmp/w4s_final.json [--apply]` | Makes a backup in `/home/odroid/`. Lessons that point to a deleted activity are not updated. |
| YouTube video quizzes (2023) | `YouTubeVideoToQuiz.sh` (external service qtubeai.com), `YouTubeQuizJSONToText.sh`, `YouTubeVideoQuizRenameFiles.sh`, `YouTubeDeleteActivitiesNoTranscript.js` | Quiz files `[<youtubeID>]<DN>.quiz` in `../content/quizzes/`. `Run` and `Spelling` in LSS are quiz data files, not scripts. |
| Dictionary migration (2022) | `copyDictionaryOldToNew`, `dictionaryCheckForLeadingBlankInCH_ID`, `dictionaryCompare`, `dictionaryFixParticiples` | |
| Usage log locations | `getLogIPs` → `getLatLongFrmIPWithCurl` → `fixLatLongFromIP` | Updates `activitylog.users` |
| Other | `registerhistories`, `registerloomapages`, `registermaps`, `lesson*` scripts, `importUserLogins`, `importVolunteerNames` | Not safe to run again |

## 14. Known problems

| # | Problem |
|---|---|
| 1 | Most scripts need the legacy `mongo` shell. |
| 2 | Scripts with `param !== 'dryrun'` write to the database after a typing error. |
| 3 | `importMetadata.js`, `deleteCH_IDs.js` and `importGameMetadata.js` use `cursor.length`. The duplicate check never works. |
| 4 | The PHP and JS ch_id patterns do not agree (`ENa`, `Sa`, `Ma`, `SSa`, `CS`). |
| 5 | `looma-library-utilities.php` has no login check. `new_activities`, `khanimport` and `w4simport` can insert data. |
| 6 | `LSS/` and `LSS/dictionary/` contain copies of the same scripts. |
| 7 | API keys and tokens are in the source: `dictionary/newWordToDictionary` (RapidAPI) and `getLatLongFrmIPWithCurl` (ipinfo.io, freegeoip). Remove and change them. |
| 8 | Many scripts contain fixed paths: `/Users/skip/…`, `/usr/local/var/www/…`, `/var/www/html/content`, `d:\Vasco\…`. |
| 9 | The admin pages `looma-admin-textbooks.php` and `looma-admin-chapters.php` do not work. `looma-admin-chapters.php` sends data to an external server. Delete them. |
