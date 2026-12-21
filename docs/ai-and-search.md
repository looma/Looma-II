# AI assistant, semantic search and LLM

This document describes the AI services of Looma: the search page backend, the RAG assistant, the content generators and the local LLM.
For the history of the vector store, see [README-ZVEC.txt](README-ZVEC.txt). Its "UPDATE 2026-11-09" section is the newest. Some older sections in that file describe collections that are not used now.

## 1. Components

| Component | Code | Runtime | Port | Data |
|---|---|---|---|---|
| looma-web | `looma-database-utilities.php`, `includes/looma-features.php`, `looma-ai.php`, `js/looma-ai.js`, `js/looma-assistant-button.js` | PHP + Apache | 48080 (Docker), 80 (box) | MongoDB `looma` |
| looma-ai | `looma-ai/scripts/looma_server.py` | Python `http.server` (one request at a time) | 8089 | SQLite `/app/data/index/looma.db`, zvec `/app/data/zvec/*` (volume `looma_ai_data`) |
| looma-search | `search-service/search_service.py` | Flask + gunicorn (1 worker, 1 thread) | 46333 | `dense.npy` + `index_meta.json` in `/data/search-index` (volume `looma_search_index`) |
| looma-llm | `llm-service/Dockerfile` | llama.cpp `llama-server` | 8091 (localhost) | GGUF model in volume `looma_llm_models` |
| Piper TTS | `piper_server.py` | Flask | 5002 (localhost) | voices in `/usr/share/piper` |

### 1.1 Connections

```
Browser ──(CORS, :8089)──────────────────────────► looma-ai ──► looma-llm (:8091, OpenAI API)
   │                                                  │  └────► MongoDB (activities, dictionary)
   │                                                  └───────► SQLite + zvec (local files)
   └──► looma-web (PHP) ──curl──► search backend ──► MongoDB (activities)
                     └──curl──► Piper (:5002)
```

- **Browser to looma-ai.** The browser calls looma-ai directly on `<protocol>://<hostname>:8089`. looma-ai sends `Access-Control-Allow-Origin: *`. Its HTML pages allow framing (`frame-ancestors *`).
- **PHP to the search backend.** The Search page calls the backend from `looma-database-utilities.php` (`cmd=search`). See 4.1.
- **looma-ai to looma-llm.** `app/rag/answer.py` sends `POST {LOOMA_LLM_URL}/v1/chat/completions`.
- **PHP to Piper.** `looma-TTS.php` and `looma-TTS-voices.php` call `http://127.0.0.1:5002`. See [PIPER-INSTALLATION-AND-STARTUP.md](PIPER-INSTALLATION-AND-STARTUP.md).

### 1.2 Two search backends

Two services can answer the Search page. The environment selects one with the search URL:

| Environment | Search URL | Backend |
|---|---|---|
| Looma box (native install) | `http://127.0.0.1:8089/search_activities` | looma-ai, zvec collection `activities` |
| Docker development | `http://looma-search:46333/search` | looma-search, NumPy index |

The 2026-11-09 update says that boxes do not use looma-search now. The Docker files still use it.

### 1.3 Feature switches (`includes/looma-features.php`)

| Function | Variable | Effect |
|---|---|---|
| `looma_semantic_enabled()` | `LOOMA_SEMANTIC` (old name `LOOMA_ZVEC`) | Turns on semantic search |
| `looma_ai_enabled()` | `LOOMA_AI` | Turns on the AI pages. Semantic search must also be on. |
| `looma_feature_flags_json()` | – | Gives `{zvec, semantic, search, assistant, exams}` to the JavaScript |

When AI is off, `looma-ai.php` shows an "unavailable" page.

## 2. Data stores

### 2.1 looma-ai SQLite (`looma-ai/schema.sql`, `app/index/sqlite_store.py`)

| Table | Contents |
|---|---|
| `documents` | One row for each ingested file. Id `doc_<sha16>`. |
| `chapters` | Chapters found in each document |
| `chunks` | Text chunks. Id `<doc>_p<page>_c<n>`. |
| `chunks_fts` | FTS5 full-text index on chunk text, chapter title, subject, grade, keywords |
| `glossary`, `exercises`, `generated_content` | Output of the content generators |
| `summary_feedback`, `rag_feedback` | Teacher feedback (made by the server at start) |

### 2.2 zvec collections (`/app/data/zvec/`)

zvec 0.3.1 is an in-process vector library. Only one process can open a collection at a time.

| Collection | Code | Contents | Index |
|---|---|---|---|
| `rag_chunks` | `app/index/rag_store.py` | One vector for each text chunk. Fields `tier`, `grade`, `subject`, `lang`. | HNSW, cosine, INT8, 384 dimensions |
| `activities` | `app/index/activities_store.py` | Up to 3 windows of 500 characters for each Mongo activity. Fields `sid`, `ft`, `src`. | HNSW, cosine, INT8, 384 dimensions |
| `glossary_entries`, `exercise_bank`, `generated_assets` | `app/index/zvec_store.py` | Old collections for generated content | Flat, inner product |

`tier` is `textbook`, `teacher`, `reference` or `wiki`. The function `tier_for(path)` finds it from the file path.

The `rag_chunks` index does not include quiz, keyword, geojson, objective and outline files, dictionary files, or chunks shorter than 80 characters.
`is_evidence()` keeps generated files (`.summary`, `.plan`, teacher guides, `/_reports/`, `/wp/index/`) out of the answers.

### 2.3 looma-search index (`search-service/search_service.py`)

- Model: `sentence-transformers/all-MiniLM-L6-v2` (English, 384 dimensions). The image contains the model.
- Fallback: when torch does not load, or `LOOMA_USE_SBERT=0`, the service uses a hashing vectorizer.
- Text: the service collects `dn`, `ndn`, `title`, `text`, keywords and other text fields of each activity.
- Windows: 1000 characters, overlap 100, maximum 4 windows for each document (`SEARCH_MAX_CHUNKS_PER_DOC`).
- Files: `index_meta.json` (format 2), and `dense.npy` (SBERT) or `matrix.npz` (hashing).
- Search: one matrix product over all rows. The `ft` and `src` filters apply before the top-k selection. The result has one hit for each document.
- The 2026-08-22 build has 548 364 rows for 315 175 documents. `dense.npy` is 842 MB. The service uses about 850 MB of RAM.

### 2.4 Embedding model of looma-ai (`app/embed/model.py`)

| Variable | Default | Effect |
|---|---|---|
| `LOOMA_EMBED_MODEL` | `sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2` | Multilingual model, 384 dimensions |
| `LOOMA_DEVICE` | `cpu` | `cpu`, `cuda` or `mps` |
| `LOOMA_DISABLE_EMBEDDINGS` | `0` | `1` = full-text search only |

All vectors are normalized.

## 3. Ingest processes

There are two data paths. Path A fills the AI index. Path B fills the MongoDB `activities` text and the search indexes.

### 3.1 Path A: content files to the AI index

**Script:** `looma-ai/scripts/ingest_looma.py`

```bash
python scripts/ingest_looma.py --root /looma/content [--force] [--fts-only] [--include-images]
```

Options: `--max-size-mb 300`, `--max-files N`, `--embedding-batch-size 128`, `--ocr-langs eng+nep`.

The script does these steps:

1. It finds all files under the root. It skips `.doc`, `.ppt` and `.xls` files, and folders such as `images/`, `css/`, `js/` and `captions/`.
2. It calculates the SHA-256 of each file. It skips files that are already indexed (the run is incremental).
3. It extracts the text with `extract_any()` (see 3.3).
4. It finds grade, subject, language and chapter number from the path (`infer_metadata()`).
5. It writes the document and its chapters to SQLite.
6. For each page, it cleans the text. It skips pages that look scanned or empty.
7. It cuts the text into chunks of 1200 characters with an overlap of 200 (`app/chunk/chunker.py`).
8. It writes the chunks to `chunks` and `chunks_fts`.
9. It calculates the vectors and writes them to the zvec collection `rag_chunks`.

**Other scripts for path A:**

| Script | Function |
|---|---|
| `init_zvec.py` | Creates or opens the zvec collections |
| `check_zvec.py` | Shows the paths and the size of each collection |
| `build_rag_index.py --old <path>` | Builds `rag_chunks` from the old `curriculum_chunks` vectors, without a new embedding |
| `prune_documents.py --missing [--apply]` | Removes documents whose files do not exist. Without `--apply`, it only shows a report. Stop looma-ai first. |
| `_check_ingest_status.py` | Shows document counts by type |

### 3.2 Path B: content files to MongoDB and the search index

**Script:** `looma-ai/scripts/ingest_bulk_content_to_mongo.py`

```bash
python scripts/ingest_bulk_content_to_mongo.py --content-root /looma/content --all --html-only chapters [--dry-run]
```

- It makes one activity for each file. The `_id` is `md5(namespace::relpath)[:24]`, so a new run updates the same document.
- It writes `src`, `ft`, `fp`, `fn`, `dn`, `lang`, `relpath` and `text`.
- Text extraction: PDF with PyMuPDF (40 pages, 60 000 characters maximum), HTML with BeautifulSoup, VTT without time codes (40 000 characters maximum). Images, videos and audio get only the file name.
- When a PDF has an `.html` file with the same name, the script skips the PDF.

Other ingesters: `ingest_khan_to_mongo.py` (`src=Khan`), `ingest_maps_to_mongo.py` (`src=Maps`), `ingest_pdfs_to_mongo.py` (`src=PDFs`).

**Build the box search index (looma-ai `activities` collection):**

1. On a PC, run:

   ```bash
   docker run --rm --network host -v looma_ai_data:/app/data looma-ai:latest python scripts/build_activities_index.py
   ```

2. Restart looma-ai.

As an alternative, send `POST /rebuild_activities` to looma-ai. The rebuild runs in a background thread.

**Build the looma-search artifacts (Docker development and installer disk):**

Run `deploy/odroid/build-search-artifacts.sh` on a workstation. It takes 3 to 5 hours. The script does these steps:

1. It starts `looma-db` and `looma-search` (profiles `ai` and `search`).
2. It runs `ingest_bulk_content_to_mongo.py --all` in a temporary looma-ai container.
3. It sends `POST :46333/rebuild` and waits until `/health` shows a new `doc_count` (6 hours maximum).
4. It copies `dense.npy` or `matrix.npz`, then `index_meta.json`, into `search-index/`.
5. It runs `mongodump` into `mongo-dump/dump/`.

Options: `--exclude "W4S W4S2013"`, `--content-dir`, `--search-url`, `--network`. On Git Bash, set `MSYS_NO_PATHCONV=1`.

**Note:** This script does not build the zvec collections `activities` and `rag_chunks`.

### 3.3 Text extraction (`app/extract/text_extractors.py`)

| File type | Method |
|---|---|
| PDF | PyMuPDF text. A page that looks scanned is rendered at 200 dpi and read with `tesseract -l eng+nep`. |
| DOCX | python-docx paragraphs |
| PPTX | Text of each slide |
| TXT, MD, `.summary`, `.outline`, `.quiz`, `.objectives`, `.plan`, `.lesson` | Plain text |
| `.keywords` | JSON list, one `en — np: def` line for each entry |
| `.geojson` | Feature properties as `key: value` lines |
| VTT | Text without time codes |
| HTML | BeautifulSoup text |
| Images | OCR |

`app/utils/clean.py` normalizes the text (NFKC), joins hyphenated words and removes extra spaces.

**Note:** The looma-ai image does not contain tesseract. Thus OCR does not work in the container.

## 4. Query processes

### 4.1 Search page

1. The user types a query and selects types and sources.
2. `looma-database-utilities.php` (`cmd=search`) selects the URL: `LOOMA_SEARCH_URL_SEMANTIC`, then `LOOMA_SEARCH_URL_ZVEC`, then `http://looma-search:46333/search`.
3. PHP calls the backend with `q`, one `ft=` and `src=` for each selected item, and `topk` (`LOOMA_SEARCH_TOPK`, default 60). The timeout is `LOOMA_SEARCH_TIMEOUT` (20 s).
4. The backend returns an array of `{source_id, dn, ft, score, …}`.
5. PHP queries MongoDB: name match **or** `_id` in the returned ids, with the other filters.
6. PHP sorts the results by `semantic_score`, then by `dn`.
7. If there are no results, PHP calls `/suggest` for a "did you mean" word.

**looma-ai backend (`GET /search_activities`):** it encodes the query, searches the `activities` collection, removes hits below `LOOMA_SEARCH_MIN_SCORE` (0.3), and adds `dn`, `ft`, `fp` and `fn` from MongoDB. If the collection does not exist, it returns error 500.

**looma-search backend:** `GET /search`, `/search_activities` (same), `/suggest`, `POST /rebuild` (background), `/health`. During a rebuild, `/search` returns an empty list.

### 4.2 Chunk search (`GET /search` on looma-ai)

Parameters: `q`, `subject`, `grade`, `chapter_id`, `limit` (20), `mode`.

| Mode | Method |
|---|---|
| `fts` | FTS5 with BM25. If nothing matches, the query is done again with the 2 longest words. |
| `semantic` | zvec `rag_chunks`, minimum score 0.25 |
| `hybrid` | Both, joined with reciprocal rank fusion (k = 60) and a weight for each tier: textbook 1.25, teacher 1.0, reference 0.9, wiki 0.85 |

If the model does not load, the search uses FTS only.

### 4.3 Assistant (`POST /rag_query`)

**Request:** `{question, topk (default 8, maximum 15), subject, grade, chapter_id, history (last 6 turns), debug}`.
`GET /chat?q=&history=` is a short form.

```
question ─► retrieve (zvec ×2 + FTS, RRF) ─► select evidence ─► LLM answer ─► verify ─► answer
                                                    │                         │ fail
                                                    │                         ▼
                                                    └──────────────► extractive quote ─► dictionary ─► open LLM answer ─► "not found"
```

The server does these steps:

1. **Follow-up questions.** If the question has fewer than 6 words, the server adds the previous user question for the retrieval.
2. **Retrieval (`rag_retrieve()`).**
   1. It encodes the question one time.
   2. It searches `rag_chunks` for textbook and teacher chunks, with the grade, subject and language filters.
   3. It searches `rag_chunks` again with only the language filter.
   4. It does an FTS search.
   5. It joins the three lists with RRF. The FTS weight is 2.5 for Nepali and 1.5 for English.
   6. For "what is X" questions, it adds definition sentences ("X is", "X भनेको", "X भनिन्छ").
   7. It removes hits that are not evidence or that use the wrong script.
   8. For English questions, it adds the first paragraph of the matching Wikipedia for Schools article.
   9. It joins each chunk with its neighbor chunks.
   10. If an error occurs, it uses FTS only (`degraded_to: 'fts'`).
3. **Answer (`app/rag/answer.py`, `answer()`).**
   1. It finds the question type (`classify_wh`).
   2. It selects a maximum of 3 sources of 420 characters (`LOOMA_RAG_SOURCE_CHARS`).
   3. If the overlap with the question is less than 0.15, it stops.
   4. For a definition question, it gives a quote from the source.
   5. For an English question, when `LOOMA_LLM` is on, it asks the LLM (temperature 0, `LOOMA_LLM_MAX_TOKENS` = 90).
   6. It checks the LLM answer: the answer must agree with one passage, answer the question and say something. If a check fails, it gives a quote from the source.
   7. Nepali questions always get a quote. They never get LLM text.
4. **Fallbacks, in this order.**
   1. A definition from the MongoDB `dictionary` (`answer_source='dictionary'`).
   2. An open LLM answer (`answer_source='llm_open'`). The LLM can use its own knowledge. This answer is not checked. It is on by default (`LOOMA_RAG_OPEN_ANSWER=1`). For Nepali, set `LOOMA_RAG_OPEN_NEPALI=1`.
   3. A fixed "not found" message in English or Nepali.

**Response:** `{ok, question, answer, answer_source (llm | extract | dictionary | llm_open | none), wh_kind, cited, contexts (max 3 source cards), external_refs, degraded_to, warning, timings{retrieve_ms, llm_ms, llm_open_ms, total_ms}}`.

`POST /rag_feedback` writes the user rating to the SQLite table `rag_feedback`.

At start, the server loads the model, opens `rag_chunks`, does one search and does one LLM call (`_warm_up()`).

### 4.4 Other looma-ai endpoints

| Endpoint | Function |
|---|---|
| `/health` (`?counts=1`) | Service state and index sizes |
| `/chapters`, `/chapter_status`, `/chapter_content` | Chapter data |
| `/generate`, `/generate_lesson`, `/generate_teacher_guide` | Make summaries, keywords, lessons and teacher guides (see 5) |
| `/save_summary`, `/save_keywords`, `/publish_resources` | Write `.summary` and `.keywords` files into `content` |
| `/generate_exam`, `/list_exams` | Make an exam as HTML in `LOOMA_EXAMS_DIR` (default `/looma/content/exams`) |
| `/quiz_data`, `/quiz_html`, `/vocab_data`, `/vocab_html` | Quizzes and vocabulary exercises, shown in an iframe |
| `/lesson_theory`, `/update_lesson_theory` | Lesson theory text |
| `/recommend_after_score` | Recommend resources when a score is below `LOOMA_MASTERY_CUTOFF` (0.85) |
| `/did_you_know` | A short fact for the chapter |
| `/replace_pdf`, `/delete_resource` | Content management from `js/looma-ai-pdf-editor.js` |
| `/rebuild_activities` | Rebuild the `activities` collection in the background |

The quiz and exam pages send scores to the parent page with `postMessage`. See [observability.md](observability.md), section 3.1.

**Translation.** `translate_text_en_to_np` uses NLLB-200 (`facebook/nllb-200-distilled-600M`) only when `LOOMA_NLLB=1`. If not, it translates word by word with the MongoDB `dictionary` and a built-in glossary.

## 5. Content generators (`looma-ai/scripts/generate_assets.py`)

This script makes study material without an LLM.

```bash
python scripts/generate_assets.py --subject science --grade 6 --language en [--limit-chapters N] [--final-exam]
```

For each chapter, it makes:

- keywords with TF-IDF (`compute_keywords`)
- an extractive summary (`summarize`)
- flashcards (rules)
- a quiz (`generate_quiz`, `generate_quiz_v2`, math question generators)

It writes the results to the SQLite tables `generated_content` and `exercises`, and optionally to the zvec collections `generated_assets` and `exercise_bank`.
The server uses the same functions for `/generate*`, `/publish_resources` and `/did_you_know`.

## 6. LLM service (`llm-service/`)

| Item | Value |
|---|---|
| Runtime | llama.cpp `llama-server`, tag `b11889` |
| CPU target | `armv8.2-a+dotprod+fp16` (ODROID-C4). Use build argument `ARM_ARCH=armv8-a` for older CPUs. |
| Model | Qwen2.5-0.5B-Instruct Q4_0 (`qwen2.5-0.5b-instruct-q4_0.gguf`, about 430 MB) |
| Options | `-t 4 -c 2048 -np 1 --no-webui` |
| Port | 8091, health `/health` |
| Speed on the box | 57.8 tokens/s for the prompt, 12.2 tokens/s for the output |

Only the installer's native Compose file (`docker-compose.native.yml`, host network) starts looma-llm. The development `docker-compose.yml` has no LLM service.

**looma-ai variables for the LLM:**

| Variable | Default | Effect |
|---|---|---|
| `LOOMA_LLM_URL` | `http://127.0.0.1:8091` | LLM address |
| `LOOMA_LLM` | on | `0` = no LLM |
| `LOOMA_LLM_TIMEOUT` | 45 | Seconds |
| `LOOMA_LLM_MAX_TOKENS` | 90 | Checked answer length |
| `LOOMA_RAG_OPEN_ANSWER` | 1 | Open answer fallback |
| `LOOMA_LLM_OPEN_MAX_TOKENS` | 150 | Open answer length |
| `LOOMA_RAG_OPEN_NEPALI` | 0 | Open answer for Nepali |
| `LOOMA_RAG_SOURCE_CHARS` | 420 | Characters for each source |
| `LOOMA_RAG_SENTENCE_POOL` | 0 | Sentence re-ranking with embeddings |
| `LOOMA_RAG_DEF_POOL` | 200 | FTS pool for definitions |

`llm-service/README.md` has the benchmarks and the test results of other models. A LoRA fine-tuned model (`looma-qwen0.5b-v5-q4_0.gguf`) runs on one box only. Its training is not in this repository.

## 7. Evaluation and feedback

### 7.1 Evaluation

`scripts/eval_answers.py [url] [set]` sends test questions to `/rag_query` and checks the answers against keyword groups. The sets are `en`, `ne`, `en_new` and `ne_new`. Some questions have no answer on purpose.

`train_semantic_search.py` and `train_rag_conversation.py` are load tests. They write JSON reports to `data/cache/`. They do not train a model.

### 7.2 Feedback loop

These scripts use a different database, `/app/data/looma_ai.db`:

| Script | Function |
|---|---|
| `structured_logger.py` | JSON logs and the `QueryLogger` context manager |
| `log_analyzer.py` | Reads `looma-logs-*` in OpenSearch. Writes `log_analysis` and `training_examples`. |
| `model_trainer.py` | Records training runs and model versions. It does not train. |
| `analysis_worker.py --mode once\|continuous` | Runs the analysis every 60 minutes |
| `scheduled_pipeline.py` | Analysis, readiness check (50 examples, 70 % good, `config/pipeline_config.json`), then a `pending` training run |
| `feedback_labeling.py` | HTTP service on port 8888 to label examples |

The observability Compose file starts `looma-analysis-worker` and `looma-feedback-labeling` with the profile `analysis`.

**Note:** This loop is not complete. `looma_server.py` does not use `QueryLogger`, so the logs that `log_analyzer.py` reads do not exist. See section 9.

## 8. Telemetry

- **looma-ai:** traces and metrics through `scripts/otel_bootstrap.py`. Spans `rag.lexical_search`, `rag.semantic_search`, `rag.retrieve`.
- **looma-search:** runs with `opentelemetry-instrument`. Spans `search.embed`, `search.index.rebuild`, `search.query`, `search.score`.
- **Piper:** span `piper.synthesize`, service `looma-piper-tts`.
- **PHP:** span `http.semantic_search`, with `traceparent` sent to the backend.

See [observability.md](observability.md).

## 9. Known problems

| # | Problem |
|---|---|
| 1 | Boxes use looma-ai for the Search page, but Docker uses looma-search. The comments in `includes/looma-features.php` and the installer still describe looma-search. |
| 2 | looma-ai has no `/suggest` endpoint. On a box, "did you mean" gets error 404. |
| 3 | The development Compose file has no LLM. Answers in Docker are only quotes or dictionary entries. |
| 4 | `looma-ai/README.md` says "local content only". The open LLM answer (`llm_open`) is on by default and is not checked. |
| 5 | The looma-search build needs the repository folder name `Looma` (`context: ..`, `dockerfile: Looma/search-service/Dockerfile`). A folder named `Looma-II` breaks the build. |
| 6 | Fixed (December 2026): `launch.sh` started `search.py` (old Qdrant service, never copied to `/bin`) and did not start Piper. Now it starts `piper_server.py` and not `search.py`. |
| 7 | `load_models.py` and `search.py` at the root are old. The web Dockerfile still runs `load_models.py`. |
| 8 | `looma-ai/README.md` names `curriculum_chunks`. The code uses `rag_chunks`. The READMEs refer to `hybrid_search.py`, `query_curriculum.py` and `.env.local`, which do not exist. |
| 9 | `app/rag/context.py` says chunks have about 400 characters. The ingest uses 1200. |
| 10 | `generate_assets.py` and the feedback scripts use fixed database paths and ignore `app/paths.py`. |
| 11 | The feedback loop does not work (see 7.2). The observability services start `analysis_worker.py` from a wrong folder. |
| 12 | The looma-ai image has no tesseract. OCR does nothing in the container. |
| 13 | looma-ai handles one request at a time. A slow `/rag_query` blocks all other requests. |
| 14 | No script on the installer disk builds the `activities` collection that boxes use. Build it on a PC and copy it. |
