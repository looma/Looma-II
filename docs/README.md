# Looma documentation

Looma is an offline educational platform for schools in Nepal. It contains the official Nepali textbooks, a large media library, a lesson builder and player, an English/Nepali dictionary, teaching tools, games and an AI assistant.
Looma runs on a solar-powered "Looma Box" with a projector, on school servers and PCs, and online at looma.website.

This folder describes the architecture and the processes of the project.

## 1. Documents

| Document | Contents |
|---|---|
| [web-application.md](web-application.md) | Architecture of the PHP application: page request, bilingual interface, database layer, data model, filetypes, AJAX endpoints, login and roles, how to add a page |
| [features.md](features.md) | Each feature: textbooks, library, search, viewers, lessons, games, maps, dictionary, text to speech, AI tools, admin pages |
| [ai-and-search.md](ai-and-search.md) | AI assistant (RAG), semantic search, vector stores, ingest processes, local LLM, evaluation |
| [deployment.md](deployment.md) | Environments, Docker, ODROID installer, Apache configuration |
| [release-and-updates.md](release-and-updates.md) | Release process, box and PC updates, installer disk |
| [observability.md](observability.md) | Logs, traces, metrics, learning telemetry, dashboards, LED status panel |
| [content-processes.md](content-processes.md) | Content and metadata import: TSV imports, chapter links, textbooks, ePaath, games, dictionary, keywords, maps, OCR |
| [video-subtitles.md](video-subtitles.md) | Extraction and translation of English and Nepali video subtitles |
| [known-issues.md](known-issues.md) | Security problems, functions that do not work, old files |
| [PIPER-INSTALLATION-AND-STARTUP.md](PIPER-INSTALLATION-AND-STARTUP.md) | Installation of the Piper text-to-speech server |
| [README-ZVEC.txt](README-ZVEC.txt) | History and details of the vector store |

Other documents in the repository:

- `README.md` — Docker quick start
- `CLAUDE.md` — notes for developers and AI assistants
- `deploy/odroid/README-ODROID.md` — full ODROID installer guide
- `looma shell scripts/README-pdf2chapterhtml.md` — PDF chapters to HTML
- `observability/DATA-SERVER.md` — data server setup
- `llm-service/README.md` — LLM benchmarks and model tests
- `looma-ai/README.md`, `looma-ai/QUICKSTART.md` — AI service (partly out of date, see [ai-and-search.md](ai-and-search.md))

## 2. System architecture

```
┌────────────────────────────── Looma box / school server ──────────────────────────────┐
│                                                                                        │
│  Browser (Chromium kiosk, projector)                                                   │
│     │ HTTP                                │ CORS :8089                                  │
│     ▼                                     ▼                                             │
│  Apache + PHP 7.4  ──────────────────►  looma-ai (Python)  ──►  looma-llm (llama.cpp)  │
│   Looma/ (this repository)    search     │ SQLite + zvec            Qwen2.5 0.5B        │
│     │        │        │                  │                                              │
│     │        │        └──► Piper TTS :5002                                              │
│     │        └──► looma-search :46333 (Docker development only)                         │
│     ▼                                                                                   │
│  MongoDB: looma · loomalocal · activitylog · loomausers                                 │
│                                                                                        │
│  Files: ../content (64+ GB media) · ../ePaath · ../maps2018                             │
│                                                                                        │
│  Agents: Vector + Metricbeat ───────────────┐                                          │
└─────────────────────────────────────────────┼──────────────────────────────────────────┘
               OTLP :4318, Vector :6000       ▼
┌──────────────────────────────── Data server (LAN) ─────────────────────────────────────┐
│  OTel Collector → Data Prepper → OpenSearch → Grafana, OpenSearch Dashboards            │
│  Prometheus · LED status panel                                                         │
└────────────────────────────────────────────────────────────────────────────────────────┘

┌───────────── Developer Mac ─────────────┐        ┌──── rsync.net ────┐
│ loomaarchive (dump, timestamp, rsync) ──┼──────► │ Looma/, content/  │ ◄── loomaupdate (box),
│ sync-to-external-disk.sh ──► USB disk   │        └───────────────────┘     AutoUpdateLoomaWin (PC)
└─────────────────────────────────────────┘
```

### 2.1 Main parts

| Part | Technology | Folder | Document |
|---|---|---|---|
| Web application | PHP 7.4, jQuery, Apache | root, `includes/`, `js/`, `css/` | [web-application.md](web-application.md) |
| Database | MongoDB 5.0 (4.4 on old boards) | `mongo-dump/` | [web-application.md](web-application.md), 6 |
| AI service | Python, zvec, sentence-transformers | `looma-ai/` | [ai-and-search.md](ai-and-search.md) |
| Search service | Python, Flask, NumPy | `search-service/` | [ai-and-search.md](ai-and-search.md) |
| LLM | llama.cpp | `llm-service/` | [ai-and-search.md](ai-and-search.md), 6 |
| Text to speech | Piper, Mimic, browser | `piper_server.py`, `looma-TTS.php` | [features.md](features.md), 9 |
| Observability | OTel, Vector, OpenSearch, Prometheus, Grafana | `observability/` | [observability.md](observability.md) |
| Installer | Bash | `deploy/` | [deployment.md](deployment.md) |
| Content scripts | mongo shell, Bash, Python | `looma shell scripts/` | [content-processes.md](content-processes.md) |

### 2.2 Folder layout on a server

```
<web root>/
├── Looma/        this repository (DocumentRoot)
├── content/      media files (not in git)
├── ePaath/       ePaath activities
└── maps2018/     map tiles and data
```

The code uses `../content` for the media folder.

## 3. Quick start for developers

1. Clone the repository next to a `content/` folder.
2. Start the app with Docker. See [deployment.md](deployment.md), section 3.
3. Open `http://localhost:48080/`.
4. Read [web-application.md](web-application.md) before you change the code.
5. Test each change in a browser. There are no automatic tests.

## 4. Writing rules for these documents

The documents use ASD-STE100 Simplified Technical English (see `CLAUDE.md`):

- Short sentences. One instruction in each sentence.
- Active voice. Imperative mood for instructions.
- Numbered steps for procedures.
- One word for one meaning.
