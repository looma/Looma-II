# Web application architecture

This document describes the PHP application: how a page is built, the data model, authentication and the AJAX endpoints.
For the features one by one, see [features.md](features.md).

## 1. Overview

Looma is a server-rendered PHP application with jQuery in the browser and MongoDB as the database.
There is no build step, no bundler and no `package.json`.

```
Browser
  │  page request (clean URL)            AJAX (?cmd=…)
  ▼                                      ▼
Apache (RewriteRules) ──► looma-<page>.php     looma-*-utilities.php (switch on cmd)
                              │                    │
                              ├─ includes/header.php (server, cookies, theme, translations, DB)
                              ├─ includes/toolbar.php
                              ├─ includes/js-includes.php (jQuery, LOOMA utilities, keyboard, telemetry)
                              └─ js/looma-<page>.js, css/looma-<page>.css
                                                   │
                              includes/mongo-connect.php (the only database layer)
                                                   │
                              MongoDB: looma, loomalocal, activitylog, loomausers
Media files: ../content, ../ePaath, ../maps2018 (Apache aliases)
```

Each feature has three files: `looma-foo.php` (markup and server data), `js/looma-foo.js` (behavior) and `css/looma-foo.css` (style).

## 2. Page request

### 2.1 Page skeleton

`looma-template.php` is the model. Copy it to make a new page.

1. Set `$page_title`.
2. `require_once('includes/header.php')`.
3. Add the page CSS. Close `</head>`, open `<body>`.
4. Put the content in `#main-container-horizontal > #fullscreen`. Many pages also include `includes/looma-control-buttons.php`.
5. Include `includes/toolbar.php`.
6. Include `includes/js-includes.php`.
7. Add `<script src="js/looma-<page>.js">`.

There is no shared footer. Each page closes `</body>`.

### 2.2 `includes/header.php`

The header does these steps on each request:

1. It sends `Cache-Control: no-cache`.
2. It sets `$LOOMA_SERVER` from the server name and sets the PHP error level. See [deployment.md](deployment.md), section 1.1.
3. **Cookie bootstrap.** If the `source` or `theme` cookie is not equal to `$LOOMA_SERVER`, it sets both cookies, sends `Refresh: 0` and stops. Thus the first response to a page is empty. To test with `curl`, send the cookies:

   ```bash
   curl -s -b "source=looma-laptop;theme=looma-laptop" "http://localhost/looma-home.php"
   ```

4. It loads `includes/otel.php` and starts the page trace.
5. It sets `$ENV_OS`, `$ENV_WINDOWS`, `$ENV_CPU` and `$ENV_IP` (with `ifconfig` and `uname`).
6. It writes `<!DOCTYPE>`, `<title>`, the favicon and the meta tags.
7. It loads `includes/looma-translate.php` (with the `$TKW` translation table) and `includes/looma-log-user-activity.php`. The second file loads `includes/mongo-connect.php`. This is how each page gets the database.
8. It writes `window.LOOMA_FEATURES` (feature switches from `includes/looma-features.php`).
9. It loads the common CSS and the theme `css/looma-theme-<theme>.css`.
10. It sets the time zone.

### 2.3 Toolbar (`includes/toolbar.php`)

Buttons: language flag, home, library, search, dictionary, paint, clock, maps, histories, games, calculator, worksheets, settings (tools), info, back.
The toolbar also shows the server IP (not on looma.website), the date and time, the logo, and the login state (padlock).
To hide the toolbar, add `?toolbar=no` to the URL.

### 2.4 JavaScript on each page (`includes/js-includes.php`)

| File | Function |
|---|---|
| `js/jquery3.6.0.min.js` | jQuery |
| `js/looma-utilities.js` | The `LOOMA` namespace: AJAX wrappers, popups, TTS, storage, buttons, file paths |
| `js/looma.js` | Language switch, clock, toolbar, captions, fullscreen |
| `js/looma-screenfull.js` | Fullscreen API |
| `js/looma-keyboard.js` | On-screen Devanagari/English keyboard |
| `js/looma-telemetry.js` | Learning events (see [observability.md](observability.md)) |

The file versions use the file time (`looma_js_v()`), so the browser loads a changed file.

## 3. Bilingual interface

Each label exists in English and in Nepali. CSS classes show one language and hide the other.

| Place | Method |
|---|---|
| PHP | `keyword('Chapters')` and `tooltip('Home')` (`includes/looma-translate.php`) write `.english-keyword` and `.native-keyword` spans. The Nepali text comes from `$TKW` in `includes/looma-translations.php`. |
| JavaScript | `LOOMA.translatableSpans(english, nepali)` |
| Content | Documents have their own Nepali fields: `ndn`, `nepali`, `nfn`, `nch_id` |

The flag button calls `LOOMA.translate(language)`. This function changes the visible spans, changes the video caption track, and writes the `language` cookie (`english` or `native`).

**Rule:** Do not write an English text without its Nepali pair. Add the text to `$TKW` and use `keyword()`, or use `LOOMA.translatableSpans()`.

## 4. On-screen keyboard

`js/looma-keyboard.js` adds a Devanagari and English keyboard for touch screens and projectors.

- It writes into the active input field.
- It can write into input fields in iframes from the same origin. Thus ePaath and HTML activities must be in an `<iframe>`, not in an `<embed>`.
- In fullscreen mode, it moves into `document.fullscreenElement`.

## 5. Database layer (`includes/mongo-connect.php`)

This file is the only place that uses the MongoDB driver.

1. It selects the autoloader: `vendorPHP8/` for PHP 8.1 or later, else `vendor/`.
2. It connects to MongoDB (see [deployment.md](deployment.md), section 1.2).
3. It makes a global variable for each collection (`$activities_collection`, `$chapters_collection`, …) and the maps `$collections` and `$localcollections` (name → collection).
4. It gives the functions `mongoFind`, `mongoFindOne`, `mongoFindRandom`, `mongoDistinct`, `mongoCount`, `mongoInsert`, `mongoUpsert`, `mongoUpdate`, `mongoUpdateMany`, `mongoFindAndModify`, `mongoDeleteOne`, `mongoDeleteMany`, `mongoRegex`, `mongoId`. Each function supports the old and the new driver (`$mongo_level`).
5. **Write gate.** Each write function returns `null` and does nothing if the user is not logged in. The log collections (`$logcollections`) are the only exception. If a save "does nothing", examine the login first.
6. `CEHRDfilter()` hides CEHRD content on other servers.

## 6. Data model

### 6.1 Databases

| Database | Contents |
|---|---|
| `looma` | Official content: activities, chapters, textbooks, lessons, dictionary, games, … |
| `loomalocal` | Files made at a school: `lessons`, `slideshows`, `text_files`, `histories`, `games`, `activities` |
| `activitylog` | Usage counters and learning events |
| `loomausers` | `logins` |

Many endpoints take a `db` parameter (`looma` or `loomalocal`). The editors save new files in `loomalocal`. A release update replaces `looma` and keeps `loomalocal`.

### 6.2 Relations

```
textbooks (prefix "5M") ──_id regex ^5M\d──► chapters (_id "5M01", "5M01.02")
                                                   ▲
                                                   │ ch_id[], nch_id[]
activities (index, one record for each button) ────┘
   │ ft = video | pdf | html | EP | ...  ──► file in ../content (fp + fn)
   │ ft = lesson | slideshow | game | history | evi | text | map
   │      mongoID + db ──► lessons | slideshows | games | histories | edited_videos | text_files | maps
lessons.data[] ──► {collection:'activities', id} | {collection:'chapters', id} | {ft:'inline', html, nepali}
```

### 6.3 `activities`

An activity is a small record that points to a file or to a document.

| Group | Fields |
|---|---|
| Type and name | `ft`, `dn` (English name), `ndn` (Nepali name) |
| File | `fp` (path, for example `../content/videos/`), `fn`, `nfn`, `thumb` |
| Chapters | `ch_id[]`, `nch_id[]`, `ai_ch_id` |
| Document | `mongoID`, `db` |
| Metadata | `src`, `key1`–`key4`, `cl_lo`, `cl_hi`, `lang`, `subject` |
| ePaath | `oleID`, `grade`, `version` (2015, 2019, 2022) |
| Other | `url`, `pn`, `npn`, `book_id`, `prefix`, `folder`, `play-captions` |
| Authoring | `author`, `editor`, `date`, `uploaded` |

`ft` values: `video`, `mp4`, `mov`, `m4v`, `image`, `jpg`, `png`, `gif`, `audio`, `mp3`, `m4a`, `pdf`, `html`, `EP`, `text`, `lesson`, `slideshow`, `game`, `map`, `history`, `evi`, `book`, `worksheet`, `looma`, `chapter`, `exercise`, `vocab`, `quiz`, `text-template`, `lesson-template`.

### 6.4 Other collections in `looma`

| Collection | Main fields |
|---|---|
| `chapters` | `_id` (ch_id), `dn`, `ndn`, `pn`, `npn` (page in the textbook PDF), `len`, `nlen`, `ft`, `nch_id` |
| `textbooks` | `class` ("class5"), `subject`, `prefix` ("5M"), `dn`, `ndn`, `fn`, `nfn`, `fp` |
| `lessons` | `dn`, `author`, `team`, `date`, `data[]` (timeline). Lessons named `Master` are the model for new chapter lessons. |
| `slideshows` | `dn`, `thumb`, `data[]` of `{collection, id, caption}` |
| `text_files` | `dn`, `ft` (`text`, `text-template`), `data` (HTML), `nepali`, `author`, `translator` |
| `edited_videos` | `dn`, `ft:'evi'`, `thumb`, `data[]` (first item = master video, then overlays with times) |
| `histories` | `title`, `dn`, `ndn`, `subject[]`, `cl_lo`, `cl_hi`, `events[]` (`title`, `date`, `popup[]`, `images[]`, Nepali fields) |
| `games` | `title`, `presentation_type`, `cl_lo`, `cl_hi`, `subject[]`, `words[]`, prompts and responses |
| `maps` | `title`, `baseLayers[]` (GeoJSON file in `/content/maps/json/`), layers |
| `dictionary` | `en`, `np`, `def`, `part`, `rw`, `plural`, `meanings`, `rand`, `ch_id` (object: subject prefix → ch_id) |
| `folders` | Display names of library folders: `fn`, `dn`, `ndn`, `prefix` |
| `tags` | Keyword tree |
| `TG` | Teacher guides: `ch_id`, `dn`, `ndn`, `fp`, `fn` |
| `new_content` | Content requests |
| `recorded_videos`, `volunteers`, `schools`, `version_number` | Other |

### 6.5 Chapter ID

Format: grade (1–12) + subject code + 2-digit chapter + optional `.NN`. Examples: `5M01`, `3M05.01`.
Subject codes: `EN`, `SF`, `SS`, `S`, `M`, `N`, `H`, `V` (and in JS also `ENa`, `Sa`, `Ma`, `SSa`, `CS`).
See [content-processes.md](content-processes.md), section 1.4.

## 7. Filetype dispatch

The `ft` field selects the viewer. If you add or change a filetype, change all these places together:

| File | Function |
|---|---|
| `includes/looma-utilities.php` | `makeButton()` default paths, `thumbnail()` |
| `js/looma-utilities.js` | `LOOMA.filepath()`, `LOOMA.thumbnail()`, `LOOMA.fallbackIcon()`, `LOOMA.typename()`, `LOOMA.playMedia()` |
| `js/looma-play-lesson.js` | the `play()` switch |
| `looma-play-<type>.php` | the viewer page |
| Apache configurations | a clean URL rewrite rule (see [deployment.md](deployment.md), section 5.1) |

`LOOMA.playMedia(button)` opens the viewer for a button:

| `ft` | URL |
|---|---|
| video, image, audio, pdf, text, lesson, slideshow, map | `video`, `image`, `audio`, `pdf`, `text?id&db&lang`, `lesson?id`, `slideshow?id`, `map?id` |
| html | `html?fp&fn` |
| EP | `epaath?epversion=…` |
| game | `game?id` |
| history | `history?id` |
| evi | `looma-play-edited-video.php` |
| exercise | `looma-play-exercise.php` |
| book | `book` |

## 8. AJAX endpoints

There is no REST API. Each utilities file has a `switch ($_REQUEST['cmd'])` and returns JSON.

### 8.1 `looma-database-utilities.php`

| Group | Commands |
|---|---|
| Read | `open`, `openByName`, `openByID`, `openText`, `exists`, `search`, `searchChapters`, `chapterExists`, `getGame`, `getHistory`, `getKeyVocabulary` |
| Lists | `textBookList`, `textSubjectList`, `textChapterList`, `gameSubjectList`, `bookList`, `bookChapterList`, `keywordRoot`, `keywordList` |
| Write | `save`, `updateByID`, `deleteField`, `rename`, `delete`, `copytext`, `editActivity`, `addChapterID`, `removeChapterID`, `uploadFile` |
| Other | `download`, `sendmail`, `getLogData`, `getLogLocations`, `nothing` |

Common parameters: `cmd`, `db`, `collection`, `id`, `dn`, `ft`, `data`, `activity` (`'true'` also writes the pointer activity).

**`save`:** finds the document by `{dn, ft}` and updates or inserts it (`findAndModify`). If `activity='true'`, it also updates or inserts the activity `{ft, mongoID, dn, db, thumb}`. It has branches for `text_files`, `lessons`, `edited_videos`, `slideshows`, `activities`, `new_content` and `recorded_videos`.

### 8.2 Other endpoint files

| File | Commands |
|---|---|
| `looma-library-utilities.php` | `open`, `list` (folders and files of `../content`, with `isRegistered()`), `new_activities`, old `khanimport`, `w4simport`, `khanlist` |
| `looma-dictionary-utilities.php` | `lookup`, `reverselookup`, `list`, `add`, `update`, `delete` |
| `looma-telemetry.php` | POST of learning events (see [observability.md](observability.md)) |
| `looma-TTS.php`, `looma-TTS-voices.php` | Speech (see [features.md](features.md)) |
| `looma-updater.php` | `update`, `nwspeed` |
| `looma-game-utilities.php` | Not used now |

### 8.3 Client wrappers

Put new AJAX calls as functions in the `LOOMA` namespace (`js/looma-utilities.js`), for example `LOOMA.wordlist`, `LOOMA.dictionaryUpdate`, `LOOMA.download`. Do not write a direct `$.ajax` in a page.

Other shared functions: `LOOMA.alert`, `LOOMA.confirm`, `LOOMA.prompt` (in-page popups, never `window.alert`), `LOOMA.speak`, `LOOMA.toggleFullscreen`, `LOOMA.makeTransparent`, `LOOMA.makeOpaque`, `LOOMA.setStore`, `LOOMA.readStore`, `LOOMA.makeActivityButtonFromId`.

## 9. Authentication and roles

### 9.1 Login

1. `looma-login.php` receives `id` and `pass`.
2. It reads the user from `loomausers.logins`.
3. It compares `sha256(password + salt)` with the stored `pw`.
4. If they agree, it sets the cookies `login` (name), `login-level` and `login-team`, and goes back to the previous page.

`looma-logout.php` deletes the three cookies.
`includes/looma-isloggedin.php` gives `loggedIn()` and `loginLevel()`. Both read the cookies.

### 9.2 User management

- `looma-register-user.php` (level `exec`): list, add and delete users.
- `looma-change-password.php`: change the password of the current user.
- The installer and the update scripts import the default logins from `mongo-dump/logins/defaultlogins.json`.

### 9.3 Levels

| Level | Access |
|---|---|
| none (not logged in) | Read only. All database writes are refused. |
| any login | Editors: lesson, text, slideshow, text translator. Save in `loomalocal`. |
| `translator` | Can edit all `text` files |
| `admin` | Also: AI tools, Resource editor, Dictionary editor, Scan text files, Request resource, History editor, template commands |
| `exec` | Also: Users, Import content, Update, theme selection, reading settings |

Team `teachers` can edit text files and lessons of other users. Some user names have full edit rights in `js/looma-filecommands.js`.

**Warning:** All checks use cookies that the browser sets. Many pages send a redirect to the login page but do not stop (no `exit`). Do not use these checks as security on a public server.

## 10. Logging

- `logPageHit($page)` and `logFiletypeHit($ft)` count page and filetype use in `activitylog`.
- `logUserActivity()` counts visits by hour, day, week and month. It does not run on boxes.
- `/activity` (`looma-log-viewer.php`) shows the counters.

See [observability.md](observability.md).

## 11. How to add a page

1. Copy `looma-template.php` to `looma-<name>.php`.
2. Make `js/looma-<name>.js` and `css/looma-<name>.css`.
3. Write all labels with `keyword()` or `LOOMA.translatableSpans()`. Add the Nepali text to `$TKW`.
4. Put AJAX calls in `LOOMA` functions. Put the server commands in a `looma-*-utilities.php` switch.
5. If the page needs a clean URL, add a rewrite rule to each Apache configuration and to the installer template. Else, link to `looma-<name>.php`.
6. Call `logPageHit('<name>')` if you want usage counts.
7. Load the page in a browser and test it. There are no automatic tests.
8. Test it with the language switch, the keyboard and in fullscreen mode.
