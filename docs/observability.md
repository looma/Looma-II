# Observability and telemetry

This document describes how Looma collects logs, traces, metrics and learning events, and where they go.
The files are in `observability/`. The app side is in `includes/otel.php`, `looma-telemetry.php`, `js/looma-telemetry.js` and `includes/looma-log-user-activity.php`.

## 1. Architecture

### 1.1 Two tiers

The system has two tiers:

- **Box (agent tier).** A school box (ODROID) runs only two agents: Vector (agent role) and Metricbeat.
- **Data server (backend tier).** One dedicated server runs the full backend: OTel Collector, Data Prepper, OpenSearch, OpenSearch Dashboards, Prometheus, Grafana and side services.

A box opens only outbound connections, to two ports on the data server:

| Port | Protocol | Data |
|---|---|---|
| 4318 | OTLP/HTTP | Traces, logs and metrics from the app: PHP, `looma-telemetry.php`, looma-ai, looma-search, Piper |
| 6000 | Vector native protocol | Docker logs, Apache logs, Metricbeat events, Vector internal logs and metrics |

The data server does not expose OpenSearch (port 49200) to the boxes.

```
BOX                                                DATA SERVER
---                                                -----------
metricbeat ──beats:5044──► vector (agent) ──:6000──► vector (server) ──► OpenSearch  (looma-logs-*, metricbeat-*, vector-logs-*)
apache logs, docker logs ──► vector (agent)                         └──► Prometheus exporter :8889

PHP, looma-ai, looma-search, Piper ──OTLP :4318──► otel-collector ──gRPC──► data-prepper ──► OpenSearch (traces, events, metrics)
                                                                  ├──────► OpenSearch (looma-app-logs, traces)
                                                                  └──────► :8889 / :8890 ◄── Prometheus scrape

Prometheus + OpenSearch ──► Grafana (:43000)
OpenSearch ──► OpenSearch Dashboards (:45601)
```

### 1.2 Components (`observability/docker-compose.yml`)

The Compose project name is `looma-observability`. All services use the Docker network `loomanet`.
Published ports bind to `127.0.0.1`. Ports for the boxes also bind to `${LOOMA_LAN_BIND_ADDR}`.

| Service (container) | Host port → container | Function |
|---|---|---|
| `opensearch` (`looma-opensearch-node`) | 49200→9200, 49600→9600 | Stores logs, traces and Metricbeat data. Security plugin is off. Heap 2 GB. Image 3.6.0 with the Prometheus exporter plugin. |
| `opensearch-aliases` (one-shot) | – | Sets logger levels, index templates and the `looma-geoip` ingest pipeline. The pipeline adds `geo` fields from the box public IP. |
| `opensearch-dashboards` | 45601→5601 | Trace Analytics, Service Map, Discover. |
| `data-prepper` | 21890 (traces), 21891 (metrics), 21892 (logs), 44900→4900 (health) | Converts OTLP data and writes it to OpenSearch. |
| `otel-collector` (`looma-otel-collector`) | 4317 (gRPC), 4318 (HTTP), 48888, 48889, 48890, 41888, 43133, 41777 | Single OTLP entry point. Also collects host metrics, Docker stats and Apache log files. |
| `vector` (`looma-vector`) | 6000 | Server role by default. Receives the box agents. |
| `docker-stats-exporter` (`looma-docker-stats`) | 48081→9417 | Container CPU, memory, network and disk metrics with cAdvisor names. Replaces cAdvisor, which does not work on WSL2. |
| `metricbeat` | – | Docker, MongoDB and system metrics to Vector port 5044. |
| `prometheus` | internal 9091 | Metrics store. Retention 15 days. |
| `grafana` | 43000→3000 | Dashboards. Login `admin`/`admin`. Anonymous users can view. |
| `topology-probe` | – | Every 30 s, sends synthetic spans for a fixed list of service links, so that the service map shows infrastructure nodes. Also does health checks. |
| `bootstrap` (`looma-bootstrap`, one-shot) | – | Loads the saved state from `state/`: ISM policies, saved objects, Observability apps, alert monitors, anomaly detectors, snapshot policy. |
| `retention` (`looma-retention`) | – | Every day, deletes documents older than 7 days in the indices that have no date in their name. |
| `looma-analysis-worker`, `looma-feedback-labeling` | 48888→8888 | Profile `analysis` only. Analyse logs to make AI training data. See [ai-and-search.md](ai-and-search.md). |

Volumes: `looma_opensearch_data`, `looma_prometheus_data`, `looma_grafana_data`, `looma_otel_storage`, `looma_apache_logs`.
The volume `looma_ai_data` is external. The main app Compose file owns it.

### 1.3 OTel Collector (`otel-collector/otel-collector-config.yaml`)

**Receivers**

- `otlp`: OTLP from the app. CORS `*`. Maximum request size 32 MB.
- `host_metrics`: every 30 s, from `/hostfs`.
- `docker_stats`: every 20 s.
- `file_log/apache`: `/var/log/apache2/*.log`.

**Processors**

- `memory_limiter` (1024 MiB) and `batch`.
- `resource`: sets `deployment.environment=looma` and `service.namespace=looma`.
- Filters: duplicate metrics, health checks.
- `tail_sampling`: keeps all errors, all spans longer than 750 ms, all spans with `looma.event` in `score`, `chapter_time`, `page`, `lang_switch`, and 50 % of the other spans.

**Connectors**

- `span_metrics`: makes `traces_span_metrics_calls_total` and `traces_span_metrics_duration_milliseconds_bucket`. Dimensions include HTTP method, status and route, `looma.subject`, `looma.grade`, `looma.chapter_id`, `piper.voice` and `piper.cache_hit`.
- `service_graph`: makes the service map metrics.
- `count`: makes `looma.score.events`, `looma.page.events` and `looma.chapter_time.events` from the logs.

**Exporters**

- Data Prepper through gRPC: traces 21890, logs 21892, metrics 21891.
- OpenSearch directly: traces, and logs into the index `looma-app-logs`.
- Prometheus endpoints: `:8889` (app, host, Docker) and `:8890` (span metrics). Resource attributes such as `looma_device_name` become labels.
- A persistent file queue (volume `looma_otel_storage`) keeps data when an exporter is not available.

### 1.4 Data Prepper (`data-prepper/pipelines.yaml`)

| Pipeline | Port | Index |
|---|---|---|
| Traces (`raw-pipeline`) | 21890 | `otel-v1-apm-span-${serviceName}` |
| Service map | 21890 | `trace-analytics-service-map` |
| Logs | 21892 | `otel-events-${serviceName}-dd-MM-yyyy` |
| Metrics | 21891 | `otel-metrics-${serviceName}-dd-MM-yyyy` |

### 1.5 Vector

**Agent role (`vector/vector-agent.toml`, on the box)**

1. Reads Docker container logs. It skips its own container, OpenSearch and Metricbeat.
2. Reads `/var/log/apache2/looma-access.log` and `looma-error.log`, because Apache runs natively on the box.
3. Receives Metricbeat events on port 5044.
4. Adds the box identity from the `LOOMA_BOX_*` variables: `box_name`, `box_ip`, `box_public_ip`, `box_geo_city`, `box_geo_country`.
5. Parses each service format: Apache (looma-web), werkzeug (looma-search), Python `http.server` (looma-ai), MongoDB JSON (looma-db).
6. Drops noise: health checks, probe requests, OpenSearch INFO lines, MongoDB connection events.
7. Sends all events to `${LOOMA_VECTOR_SERVER}` (sink `to_central`). The memory buffer holds 50 000 events.

**Server role (`vector/vector.toml`, on the data server)**

| Sink | Index or target | Data |
|---|---|---|
| `opensearch` | `looma-logs-{index_service}-%Y-%m-%d` | App logs from the server and the boxes |
| `opensearch_metricbeat` | `metricbeat-8.12.2-%Y-%m-%d` | Metricbeat events |
| `opensearch_vector_logs` | `vector-logs-%Y-%m-%d` | Vector internal logs |
| `prometheus` | exporter on 8889, namespace `vector` | Vector metrics and Docker metrics |

### 1.6 Metricbeat (`metricbeat/metricbeat.yml`)

| Module | Data | Switch |
|---|---|---|
| `docker` | container CPU, memory, disk, network, health | `LOOMA_METRICBEAT_DOCKER_ENABLED` |
| `mongodb` | status, dbstats, metrics | `LOOMA_METRICBEAT_MONGO_ENABLED` |
| `system` | memory, file system of `/hostfs` | `LOOMA_METRICBEAT_DISK_ENABLED` (file system) |

The period is `LOOMA_METRICBEAT_PERIOD` (30 s).
When `LOOMA_METRICBEAT_MONGO_HOST=auto`, the entrypoint uses the default gateway of the container. This lets Metricbeat reach a MongoDB that runs on the host.

### 1.7 Prometheus (`prometheus/prometheus.yml`)

Prometheus scrapes: itself, the collector (8888, 8889, 8890), Vector (8889), docker-stats (9417), Grafana, Data Prepper (`/metrics/prometheus`) and OpenSearch (`/_prometheus/metrics`).
All series have the label `deployment=looma`.

### 1.8 Retention and backup

| Mechanism | Scope | Rule |
|---|---|---|
| ISM policy `looma-7day-delete` | `looma-logs-*`, `jaeger-*`, `otel-v1-apm-span-0*`, `otel-metrics-*`, `otel-events-*`, `metricbeat-*`, `top_queries-*` | Delete after 7 days |
| `retention` service | `looma-app-logs`, `otel-metrics*`, `otel-v1-apm-span-looma-*`, `jaeger-*`, `ss4o_traces-*` | Delete documents older than 7 days, every day |
| Prometheus | all series | 15 days |
| Snapshot policy `looma-daily` (data server) | all indices | 02:00 UTC, keep 30 snapshots (7 to 45 days) |

To examine the snapshot policy, do this command on the data server:

```bash
curl localhost:49200/_plugins/_sm/policies/looma-daily
```

### 1.9 Grafana data sources

| Name | Type | Index or URL |
|---|---|---|
| Prometheus (default) | Prometheus | `looma-prometheus:9091` |
| OpenSearch-Logs | OpenSearch | `looma-logs-*` |
| OpenSearch-Traces | OpenSearch | `otel-v1-apm-span-*` |
| OpenSearch-VectorLogs | OpenSearch | `vector-logs-*` |
| OpenSearch-Events | OpenSearch | `otel-events*` |
| OpenSearch-Metricbeat | OpenSearch | `metricbeat-*` |
| Infinity | inline JSON | – |

### 1.10 State tools

- `state/snapshot.sh` and `state/snapshot.ps1` export the OpenSearch and Dashboards state into the repository.
- `RESTORE.md` describes how to move the stack to a different machine.
- `scripts/migrate-volumes-to-disk.sh` copies the Docker volumes to `$LOOMA_DATA_ROOT`.

## 2. Deployment procedures

### 2.1 Full stack on a development machine

1. Go to `observability/`.
2. Create the network:

   ```bash
   docker network create loomanet
   ```

3. Start the stack:

   ```bash
   docker compose up -d
   ```

4. To also start the AI analysis workers, add `--profile analysis`.

The main app Compose file declares `loomanet` as external. Thus, start the observability stack first.
The app services send OTLP to `http://looma-otel-collector:4318`. `docker-compose.override.yml` changes the endpoint to `${LOOMA_OTEL_ENDPOINT}`. `LOOMA_OTEL_DISABLED=1` stops all telemetry from the app.

### 2.2 Data server

1. Go to `observability/`.
2. Copy the environment file:

   ```bash
   cp .env.example .env
   ```

3. Set `LOOMA_DATA_ROOT` (default `/mnt/looma`) and `LOOMA_LAN_BIND_ADDR` (the LAN address of the server) in `.env`.
4. Start the stack with the data-server overlay:

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.data-server.yml up -d --build
   ```

5. In the firewall, allow only ports 4318 and 6000 from the boxes.

The overlay stores the data in `$LOOMA_DATA_ROOT/{opensearch,snapshots,prometheus,grafana,otel,vector}`.

To start the stack automatically at boot, install the systemd unit:

1. Edit `WorkingDirectory` in `observability/looma-observability.service`. The current value is a path on one developer machine.
2. Copy the file to `/etc/systemd/system/`.
3. Enable the unit:

   ```bash
   sudo systemctl enable --now looma-observability
   ```

**Warning:** No component has authentication. Do not expose the data server to the internet.

### 2.3 Agents on a box

The ODROID installer starts the agents. See [deployment.md](deployment.md).
The manual command is:

```bash
docker compose -f docker-compose.yml -f docker-compose.odroid.yml up -d --no-deps vector metricbeat
```

Memory limits: Vector 256 MB, Metricbeat 384 MB.

The installer does these steps for observability (`deploy/odroid/looma-installer.sh`):

1. If the box has a network, the installer enables the agents. The default data server is `192.168.1.115`. Use `--remote-obs IP` to give a different server, or `--no-observability` to disable the agents.
2. It sets `LOOMA_OTEL_ENDPOINT=http://IP:4318` and `LOOMA_VECTOR_SERVER=IP:6000`.
3. It gets the public IP, city and country of the box from `ip-api.com` one time, and writes them to `/etc/looma-odroid.env`.
4. It sets the box name (`--box-name NAME`).
5. For a native install, it writes `LOOMA_METRICBEAT_DOCKER_ENABLED=false` and `LOOMA_METRICBEAT_MONGO_HOST=auto` into `observability/.env`.
6. It gives the OTLP endpoint and the `LOOMA_BOX_*` values to Apache (`SetEnv`) and to the systemd units of the native services.

## 3. Telemetry from the app

### 3.1 Learning events

```
page JS ──LOOMA.telemetry.*──► POST looma-telemetry.php ──► MongoDB activitylog.events
                                                        ├──► OTLP log  (/v1/logs)
                                                        ├──► OTLP metrics (/v1/metrics)
                                                        └──► OTLP span (tts_speak only)
```

**Client.** `js/looma-telemetry.js` defines `LOOMA.telemetry.track`, `score`, `startChapterTimer`, `stopChapterTimer` and `updateChapterMeta`.

- It sends JSON with `navigator.sendBeacon`, or with `fetch` (keepalive) as a fallback.
- The chapter timer sends its time when the page closes or becomes hidden. It ignores times shorter than 1 second.
- It accepts `postMessage` events `{source:'looma-telemetry', event, payload}` from looma-ai frames (quizzes and exams).

**Endpoint.** `looma-telemetry.php` accepts only POST.

| Event | Sent by | Main fields |
|---|---|---|
| `score` | `js/looma-game.js`, looma-ai quiz and exam frames | activity, grade, subject, chapter_id, correct, total, score (0 to 1), weak_topics |
| `chapter_time` | `js/looma-html.js`, `js/looma-play-pdfNEW.js` | chapter_id, duration_ms |
| `page` | `js/looma-html.js`, `js/looma-play-pdfNEW.js` | chapter_id, page |
| `dictionary` | dictionary pages | word, language |
| `tts_speak` | `LOOMA.speak` in `js/looma-utilities.js` | tts_engine, tts_voice, tts_language, tts_text_chars, tts_status, tts_cache, duration_ms |
| `tts_config` | `js/looma-test-speech.js` | TTS settings |

The server adds `utc`, `time` and `ip`. If a context field is missing, the server reads it from the query string of the referring page.

For each event, the endpoint does these steps:

1. It writes the event to the MongoDB collection `activitylog.events`.
2. It sends an OTLP log with the body `looma.<event>`.
3. It sends OTLP metrics: `looma_event_total`, `looma_score_ratio` (score events) and `looma_chapter_time_ms`. Only labels with a small number of values are used.
4. For `tts_speak`, it sends a span (`tts.piper.first_audio`, `tts.mimic.first_audio` or `tts.synthesis`).

Each OTLP item has the resource attributes `service.name`, `looma.device_name`, `looma.public_ip`, `looma.geo_city` and `looma.geo_country`.

### 3.2 PHP request traces (`includes/otel.php`)

`includes/header.php`, `looma-TTS.php` and `looma-database-utilities.php` include this file.

- It sends one root span for each request when the request ends. It continues an incoming `traceparent`.
- Helpers: `looma_otel_start_span`, `looma_otel_end_span`, `looma_otel_add_service_span`, `looma_trace_page`, `looma_trace_with`, `looma_trace_event`.
- When `OTEL_LOGS_EXPORTER=otlp`, it also sends a `looma.http.request` log.
- **Circuit breaker:** if a send fails, the file `looma-otel-unreachable` is created in the temporary folder. The code then sends nothing for 60 seconds. Thus a box without a data server does not become slow.

Variables: `OTEL_DISABLED`, `OTEL_SERVICE_NAME`, `OTEL_EXPORTER_OTLP_ENDPOINT`, `LOOMA_VERSION`, `LOOMA_ENV`, `LOOMA_BOX_*`.

### 3.3 looma-ai (`looma-ai/scripts/otel_bootstrap.py`)

- `init_tracing()` sets the OTLP exporter and instruments pymongo, urllib, requests, httpx and logging.
- `init_metrics()` registers the AI metrics, for example `looma_search_calls_total`, `looma_search_latency_ms`, `looma_generation_latency_ms`, `looma_chat_calls_total`, `looma_quiz_questions_count`, `looma_zvec_ready` and `looma_zvec_doc_count`.
- `OTEL_METRICS_EXPORTER=none` stops the metrics export.

### 3.4 Browser RUM (`js/looma-otel-rum.js`)

This file sends page navigation spans, web vitals (LCP, INP, CLS), click counts and JavaScript errors to `location.hostname:4318`.
**Note:** No page includes this file at this time.

### 3.5 Old activity log (`includes/looma-log-user-activity.php`)

This is the older counter system. It writes to the MongoDB database `activitylog`.

| Collection | Contents | Written by |
|---|---|---|
| `pages` | `{page, hits}` | `logPageHit()` |
| `filetypes` | `{ft, hits}` | `logFiletypeHit()` |
| `users` | `{ip, first, latest, lat, long, city, province, country, visits}` | `logUser()` (uses ipinfo.io) |
| `hours`, `days`, `weeks`, `months` | `{time, utc, visits, uniques}` | `logUserActivity()` |
| `events` | learning events | `looma-telemetry.php` |

`logUserActivity()` does not run on a box (`$LOOMA_SERVER === 'looma local'`).

To see the counters, open `/activity` (`looma-log-viewer.php`). The page gets the data with `looma-database-utilities.php?cmd=getLogData` and shows charts by hour, day, week and month.

## 4. Dashboards

The dashboards are in `observability/grafana/dashboards/`. Grafana loads them at start.

### 4.1 Folder "Looma — Data Stack"

| Dashboard | Contents |
|---|---|
| looma-stack-overview | Health of all services |
| looma-observability | Services, traces and spans |
| looma-services-red | Rate, errors and duration from span metrics |
| looma-containers | CPU, memory, network and disk for each container |
| looma-logs | Log search for each service |
| looma-assistant | AI chat volume, answer sources, question types, latency |
| looma-zvec | Vector store state and RAG query performance |
| looma-content-graph | Map of content groups by grade and subject |
| looma-tts-overview, looma-tts-piper, looma-tts-mimic, looma-tts-speechsynthesis, looma-tts-logs | Text-to-speech latency, cache hits, voices and logs |
| looma-metricbeat-system | RAM, swap and disk of each box |
| looma-metricbeat-docker-overview, looma-metricbeat-docker-deep-dive | Docker metrics from Metricbeat |
| looma-metricbeat-mongodb | MongoDB status and database statistics |
| looma-vector, looma-vector-logs | Vector pipeline and its logs |
| looma-otel-collector-detailed | Collector internals |
| looma-pipeline-health, looma-trace-pipeline-health | Where data is lost between collector, Data Prepper and OpenSearch |
| looma-opensearch-ingestion | Indexing rate |
| looma-prometheus, looma-go-runtime | Prometheus and Go runtime metrics |
| looma-rum | Browser data |

### 4.2 Folder "Looma — School Usage"

| Dashboard | Contents |
|---|---|
| looma-learning-engagement | Page volume and time spent on chapters |
| looma-learning-scores | `looma_score_ratio` by grade, subject and activity |
| looma-learning-exercises | Quiz scores for each chapter |
| looma-learning-exams | Exam scores |

## 5. LED status panel (`observability/looma-led-status/`)

This is a physical status display for the data server.

### 5.1 Server

`status_server.py` serves `GET /status` on port 38070. The answer is `{"ts", "items":[{code, color, detail}]}`.

| Code | Check | Rule |
|---|---|---|
| `O` | OpenSearch cluster health (`LOOMA_LED_OS_URL`) | Color of the cluster status |
| `H` | HTTP request to `https://looma.website` | Green for status 200 to 399, red if not |
| `U` | Container `looma-vector` | Green when it runs |
| `d` | Total size of the `looma_*` volumes (every 300 s) | Thresholds `DISK_WARN_GB` 5 and `DISK_CRIT_GB` 10 |
| `P` | Prometheus `/-/healthy` | Green for status 200 to 399 |

An error in a check gives yellow. Settings are `LOOMA_LED_*` variables (see `config.env.sample`).

To install the server:

1. As a normal user (not root), run `install.sh`. It installs the files in `~/.local/share/looma-ledstatus/` and a `systemd --user` unit `looma-ledstatus.service`.
2. Open the port: `sudo ufw allow 38070/tcp`.
3. To test, run `status_server.py --once`. It prints one JSON result.

### 5.2 Hardware

- ESP8266 NodeMCU board. The sketch is `looma_led_status/looma_led_status.ino`.
- One common-cathode 7-segment display (segments A–G on D7, D8, D5, D3, D4, D6, D0).
- One red/green LED strip (red on D2, green on D1).
- The display shows O, H, U, d, P in turn, 2 seconds each. The board reads `/status` every 10 seconds. It shows `-` when it has no data.
- Copy `secrets.h.example` to `secrets.h` and set `WIFI_SSID`, `WIFI_PASSWORD`, `STATUS_HOST`, `STATUS_PORT` and `STATUS_PATH`. Git ignores `secrets.h`.

## 6. Known problems

| # | Problem | Location |
|---|---|---|
| 1 | `looma-led-status copy/` is an identical copy of `looma-led-status/`. | `observability/` |
| 2 | `clickhouse/` and `coroot/` are not used by any Compose file. | `observability/` |
| 3 | `lang_switch` events are sent but `looma-telemetry.php` refuses them (HTTP 400). | `looma-telemetry.php` |
| 4 | The collector writes all spans and the sampled spans to the same OpenSearch exporter. Tail sampling does not decrease the storage. | `otel-collector-config.yaml` |
| 5 | `vector-logs-*` has no retention rule. | ISM policy, retention script |
| 6 | The collector (48888) and `looma-feedback-labeling` (48888) use the same host port. | `docker-compose.yml`, profile `analysis` |
| 7 | `observability/README.md` and `RESTORE.md` describe Jaeger and an old dashboard count. They are out of date. | `observability/` |
| 8 | The LED README, `install.sh` and the unit description refer to an ESP32 and to other projects. The board is an ESP8266. | `looma-led-status/` |
| 9 | Grafana uses `admin`/`admin`. OpenSearch has no security. The ipinfo.io token is in the source code. | several |
| 10 | `state/applications.ndjsonapplications.ndjson` has a wrong file name. | `observability/state/` |
| 11 | `js/looma-otel-rum.js` is not included by any page. | `js/` |
