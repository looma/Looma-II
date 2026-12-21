# Features and user processes

This document describes each feature of the web application: the pages, the files, the data and the steps.
For the common architecture, see [web-application.md](web-application.md).
"DBU" means `looma-database-utilities.php`.

## 1. Textbooks and chapters

### 1.1 Home (`looma-home.php`, `js/looma-home.js`)

1. The page shows grade buttons 1–12. A grade is active only if `textbooks` has that class.
2. The user selects a grade. The page calls DBU `textBookList` and shows the subjects.
3. The user selects a subject. The page opens `chapters?class=&grade=&subject=&prefix=`.

### 1.2 Chapters (`looma-chapters.php`, `js/looma-chapters.js`)

The page reads the textbook and all chapters whose `_id` starts with the prefix. For each chapter, it shows an English column and a Nepali column:

| Button | Source | Opens |
|---|---|---|
| Chapter | `../content/chapters/<Class>/<Subject>/<en\|np>/<ch_id>.html` if it exists, else the textbook PDF at page `pn` with length `len` | HTML viewer or PDF viewer |
| Lesson | activities `{ch_id, ft:'lesson'}` | `lesson?id=` (one lesson) or `looma-lessons.php?ch_id=` (more lessons) |
| Resources | – | `activities?ch=&chdn=&chndn=&grade=&subject=&chapter_lang=` |
| Exams | looma-ai (if AI is on) | `looma-exams-list.php` |

### 1.3 Resources of a chapter (`looma-activities.php`, `js/looma-activities.js`)

The page shows:

1. **Teacher Aids** → `looma-teacher-aids.php` (teacher guide PDF from `TG` and other aids).
2. **Key Vocabulary** game, if the file `<ch_id>[-np].keywords` exists in the chapter folder.
3. **New Vocabulary** flashcards (`looma-vocab-flashcard.php`), if the dictionary has 3 or more words for the chapter.
4. Vocabulary games: **Visual Vocabulary** (picture game, grade 4 or lower), **Spoken** and **Translate** (higher grades). On this branch, the page does not check if the chapter has words with pictures. On `master`, the page shows the game only when 4 or more words have pictures.
5. All activities with this `ch_id` or `nch_id`. Users with level `exec` also see activities with `ai_ch_id`.

A video activity with `play-captions: false` opens without subtitles.

### 1.4 Other chapter pages

- `looma-book.php` (`book`): activities of one book (`book_id`).
- `looma-lessons.php`: all lessons of a chapter.
- `looma-teacher-aids.php`: teacher guides.

## 2. Library and search

### 2.1 Library (`looma-library.php`, `js/looma-library.js`)

1. The page reads `?fp=` (default `../content/`). The real path must contain `content`.
2. At the top level, it adds virtual folders: Wikipedia, ePaath 2019, ePaath 2022, CEHRD, Khan.
3. It lists the sub-folders. It skips hidden folders and folders that contain a `hidden.txt` file. Display names come from `folders`.
4. Some folders are virtual and come from the database: edited videos, ePaath, slideshows, lessons, timelines, maps.
5. It shows only files that are registered in `activities`.
6. The browser shows 24 buttons on each page.
7. The scroll position is kept in the session.

To add a file to the library, register it. See [content-processes.md](content-processes.md), section 2.

### 2.2 Search (`looma-library-search.php`, `includes/looma-search.php`, `js/looma-search.js`, `js/looma-library-search.js`)

1. The user types a word and selects filters: types, sources, keywords (tree from `tags`), book and chapter, language.
2. The form sends DBU `cmd=search` (or `searchChapters` in chapter mode).
3. DBU searches `dn` and `ndn` with a regular expression, with the filters.
4. If semantic search is on, DBU also asks the semantic search backend. See [ai-and-search.md](ai-and-search.md), section 4.1.
5. DBU searches `looma` and `loomalocal`. It shows semantic results first, sorted by score.
6. If there are no results, DBU asks for a "did you mean" word.

Reusable search panel: the editors include `includes/looma-search.php` to find activities.

## 3. Viewers

| Page (clean URL) | Content | Notes |
|---|---|---|
| `looma-play-video.php` (`video`) | Video | Adds `<name>.vtt` (English) and `<name>_np.vtt` (Nepali) subtitles. See [video-subtitles.md](video-subtitles.md). |
| `looma-play-image.php` (`image`) | Image | |
| `looma-play-audio.php` (`audio`) | Audio | |
| `looma-play-pdf.php` (`pdf`) | PDF | pdf.js. Parameters `fp`, `fn`, `page`, `len`, `zoom`. HTML chapters have priority over PDF. |
| `looma-html.php` (`html`) | HTML pages (Wikipedia, PhET, chapters) | In an iframe |
| `looma-epaath.php` (`epaath`) | ePaath activities | Versions 2015, 2019 (`ePaath/start.html?id=…`), 2022 (`ePaath/ePaath2022/start.html?…`). In an iframe named `looma-frame`, so the keyboard can write into it. |
| `looma-play-text.php` (`text`) | Text file | `id` or `dn`, `db`, `lang` |
| `looma-play-slideshow.php` (`slideshow`) | Slideshow | |
| `looma-play-lesson.php` (`lesson`) | Lesson | See 4.2 |
| `looma-play-edited-video.php` | Edited video | Master video with overlays |
| `looma-play-map.php` (`map`) | Map | See 7 |
| `looma-history.php` (`history`) | Timeline | See 6 |
| `looma-game.php` (`game`) | Game | See 5 |
| `looma-play-exercise.php`, `looma-play-exam.php` | AI exercises and exams | See [ai-and-search.md](ai-and-search.md) |

Each viewer calls `logFiletypeHit()`.

## 4. Lessons, slideshows and text files

### 4.1 Common file menu (`includes/looma-filecommands.php`, `js/looma-filecommands.js`)

All editors use the same File menu: New, Open, Save, Save As, Rename, Delete, New Chapter Lesson, Import (`exec`), template commands (`admin`), Quit.

| Operation | DBU command |
|---|---|
| Open | `search`, then `openByID` |
| Save, Save As | `save` (with `activity='true'`) |
| Rename | `rename` (also changes the activity name) |
| Delete | `delete` (also deletes the activities with this `mongoID`) |
| Name check | `exists` (both databases) |

- A user can save only his or her own files, with some exceptions (see [web-application.md](web-application.md), section 9.3). For other files, use Save As.
- New files go to `loomalocal`.
- The user must be logged in. If not, the save does nothing.

### 4.2 Lessons

**Editor** (`looma-edit-lesson.php`, `js/looma-edit-lesson.js`):

1. Log in.
2. Open the lesson editor from Settings.
3. Use the search panel to find activities. Drag them to the timeline.
4. To add text, make an inline text item. To translate it, use the text translator.
5. Save the lesson.
6. To make a lesson for a chapter, use **New Chapter Lesson**. The editor copies the `Master` lesson and sets the ch_id.
7. To link a lesson to more chapters, use `looma-lesson-register-to-chapter.php`.

**Player** (`looma-play-lesson.php`, `js/looma-play-lesson.js`):

1. The page reads the lesson (`?id=&db=&lang=`) from `lessons` or `loomalocal.lessons`.
2. It makes one button for each `data[]` item: inline text, activity or chapter.
3. When the user pushes a button, `play()` opens the correct viewer in `#viewer`.

### 4.3 Slideshows

- Editor: `looma-edit-slideshow.php`, `js/looma-edit-slideshow.js`. Saves into `slideshows`.
- Player: `looma-play-slideshow.php` (`slideshow?id=&db=`).

### 4.4 Text files

- Editor: `looma-edit-text.php`, `js/looma-edit-text.js`. Saves into `text_files`. Paste is blocked except for `exec` users and team `management`.
- Translator: `looma-text-translator.php`. Saves the `nepali` field and the `translator` name.
- Player: `looma-play-text.php`.
- Review: `looma-text-scan.php` shows the text files one by one.

### 4.5 Edited videos

- Editor: `looma-edit-video.php`, `js/looma-edit-video.js`. Saves into `edited_videos` (database `looma`). The link on the Settings page is disabled.
- Player: `looma-play-edited-video.php?id=&dn=`.

## 5. Games

| Page | Function |
|---|---|
| `looma-games.php` (`games`) | Select a grade and a subject (`gameSubjectList`) |
| `looma-game-list.php` (`game-list`) | Games for the grade range (`cl_lo`–`cl_hi`), from both databases |
| `looma-game.php` (`game`) | Plays a game. `?id=&db=` for a stored game, or `?type=keywords\|speak\|translate\|picture&class&subject&ch_id&lang` for a generated game. |
| `looma-edit-game.php` | Game editor |

Game types (`presentation_type`): multiple choice, vocabulary, matching, picture, concentration, spoken, map, yes/no, timeline.

Generated vocabulary games get their words from the dictionary (`LOOMA.wordlist`, `LOOMA.picturewordlist`) or from the chapter `.keywords` file (DBU `getKeyVocabulary`).

The game sends the score to `looma-telemetry.php` (`score` event).

Other games and tools: `looma-vocab*.php`, `looma-sort-game.php`, `looma-connect4.php`, `looma-bagh-chal.php`, `looma-arith*.php`, `looma-word-recognition.php`, `looma-calculator.php`, `looma-clock*.php`, `looma-paint.php`, `looma-blockly.php`.

## 6. Histories (timelines)

- List: `looma-histories.php` (`histories`), from both databases.
- Viewer: `looma-history.php` (`history?id` or `?title`).
- Editor: `looma-edit-history.php` (`admin` or `exec`).

## 7. Maps

- List: `looma-maps.php` (`maps`).
- Viewer: `looma-play-map.php` (`map?id`) with `js/looma-map.js` and Leaflet 1.7.1.
  1. The page reads the map document from `maps` (`openByID`).
  2. It loads the GeoJSON layers from `/content/maps/json/<file>`.
  3. It loads country facts from `country_facts_restcountries.json`.
- Map games: `looma-map-games.php`, `looma-map-worldgame.php`, `looma-map-asiacountrygame.php`.
- Nepal roads: `looma-roads-nepal.php` (data in `data/`).

## 8. Dictionary

- Page: `looma-dictionary.php` (`dictionary`), `js/looma-dictionary.js`.
  1. The user types an English or Nepali word.
  2. `LOOMA.define` calls `looma-dictionary-utilities.php?cmd=lookup`.
  3. The page shows the definition, the picture (if it exists) and the sign language video (if it exists).
  4. The user can listen to the word (`LOOMA.speak`).
- Editor: `looma-edit-dictionary.php` (`admin` or `exec`).
- Words for a chapter: `cmd=list` with `ch_id`, `count` (maximum 250) and `picturesonly`.

## 9. Text to speech

```
LOOMA.speak(text) ──► engine?
   ├── piper (default) ──► looma-TTS.php ──► Piper server :5002 /tts ──► WAV
   ├── mimic (English only) ──► looma-TTS.php ──► includes/looma-mimic.php
   └── browser ──► speechSynthesis (no server)
```

- `looma-TTS.php?text&voice&engine&lang&rate`. The language comes from `lang`, else from the script of the text (Devanagari → Nepali).
- `looma-TTS-voices.php` gives the list of voices.
- The Piper server is `piper_server.py`: `POST /tts`, `GET /voices`, `GET /health`. It keeps warm workers and a WAV cache (`X-Looma-TTS-Cache` header).
- Variables: `LOOMA_PIPER_URL`, `LOOMA_PIPER_VOICE_EN`, `LOOMA_PIPER_VOICE_NE`, `LOOMA_PIPER_MAX_WORKERS`, `LOOMA_PIPER_DEFAULT_RATE`, `LOOMA_PIPER_PREWARM`.
- Cookies: `tts-rate-en`, `tts-rate-np`, `voice`. The user changes them on the Reading Settings page (`looma-test-speech.php`, `exec`).
- Each speech sends a `tts_speak` event to the telemetry.

Installation: [PIPER-INSTALLATION-AND-STARTUP.md](PIPER-INSTALLATION-AND-STARTUP.md) (old `piper_http_server.py` setup) and the ODROID installer. Diagnosis: `deploy/odroid/diagnose-piper.sh`.

## 10. AI tools

- `looma-ai.php` (`admin` or `exec`, AI must be on): make summaries, keywords, lessons, teacher guides, quizzes and vocabulary exercises for a chapter. Publish or delete the results. Replace a chapter PDF.
- The assistant button (`includes/looma-assistant-modal.php`, `js/looma-assistant-button.js`) asks questions to `/rag_query`.
- Exams: `looma-exams-list.php`, `looma-play-exam.php`.

The browser calls looma-ai directly on port 8089. See [ai-and-search.md](ai-and-search.md).

## 11. Content management in the app

| Page | Level | Function |
|---|---|---|
| `looma-import-content.php` | `exec` | Register files as activities ([content-processes.md](content-processes.md), section 2) |
| `looma-edit-activities.php` | `admin` | Edit activities: name, source, grades, language, keywords, chapters (DBU `editActivity`) |
| `looma-activity-register-to-chapter.php` | login | Add or remove chapter links of one activity |
| `looma-lesson-register-to-chapter.php` | login | Add or remove chapter links of one lesson |
| `looma-edit-keywords.php` | login | Show the keyword tree |
| `looma-chapterIDs.php` | login | Check a chapter ID |
| `looma-content-request.php` | `admin` | Request a new resource (saves into `new_content` and sends an email) |
| `looma-upload-file.php` | login | Upload a file to `../content/<YEAR>/<login>/` |
| `looma-video-recorder.php` | login | Record a video to `../content/recorded videos/` |
| `looma-dictionary-admin.php` | login | Set new random values for the dictionary |
| `looma-database-admin.php` | login | Create the database indexes |

## 12. Settings, information and updates

- `looma-settings.php` (`settings`): user manuals, login, logout, password, editors by level, theme, reading settings.
- `looma-info.php` (`info`): version (`includes/looma-version`), credits, volunteers, MongoDB, PHP and PDF.js versions, screen size, IP.
- `looma-update.php` (`exec`): update from rsync.net. See [release-and-updates.md](release-and-updates.md).
- `looma-log-viewer.php` (`activity`): usage charts.

## 13. Worksheets

1. Open worksheets from the toolbar (`looma-worksheets.php`).
2. Select a grade and a subject.
3. `looma-worksheet-list.php` shows the activities `{ft:'worksheet'}` for this subject and grade range.
4. The worksheet opens in the PDF viewer.

## 14. Known problems

| # | Problem | Location |
|---|---|---|
| 1 | The game editor and the history editor do not save. DBU `save` has no branch for `games` and `histories`. | DBU, `js/looma-edit-game.js`, `js/looma-edit-history.js` |
| 2 | The theme selection is lost at the next page. `header.php` sets the `theme` cookie again. | `includes/header.php` |
| 3 | The "Import Content" button on Settings opens the update page (same id `update`). | `looma-settings.php`, `js/looma-settings.js` |
| 4 | Learning events are not written to MongoDB for users who are not logged in (`events` is not a log collection). | `includes/mongo-connect.php` |
| 5 | `looma-upload-file.php` stops with a PHP error (function declared two times). It stores `ch_id` as a string. | `looma-upload-file.php`, DBU |
| 6 | The video editor checks a wrong field after a save and always shows an error. | `js/looma-edit-video.js` |
| 7 | Some editors read `mongoID.$id` (old driver format). | `js/looma-edit-slideshow.js`, `js/looma-edit-video.js`, `js/looma-activity-register-to-chapter.js`, `js/looma-play-edited-video.js` |
| 8 | The chapters page opens lessons without `db`. Lessons in `loomalocal` do not open from there. | `js/looma-chapters.js` |
| 9 | `LOOMA.onlineLookup` calls `cmd=onlinelookup`, which does not exist. | `js/looma-utilities.js` |
| 10 | `looma-extract-from-PDF.php` calls functions that do not exist. | `js/looma-extract-from-PDF.js` |
| 11 | `LOOMA.playMedia` has two `case "map"`. The second is never used. | `js/looma-utilities.js` |
| 12 | `getFPandFN()` and `getFP()` always refuse access (wrong test). | `includes/looma-utilities.php` |
| 13 | `mongoCreateIndex` gives wrong arguments to the driver. | `includes/mongo-connect.php` |
| 14 | Two language cookies with different values: `language` (`english`/`native`) and `lang` (`en`/`np`). | `js/looma.js`, exams button |
| 15 | Many pages are not linked from the interface (editors, admin pages, upload). Users must type the URL. | – |

For security problems, see [known-issues.md](known-issues.md).
