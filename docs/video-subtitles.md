# Video subtitles: extraction and translation

This document describes how to make English and Nepali subtitles for the videos on a Looma box.
The script is `looma shell scripts/generate_subtitles.py`.

## 1. Overview

The script runs on a PC with an NVIDIA GPU, not on the box.
It reads the video list and the existing subtitle files from the box through SSH.
It writes only the new `.vtt` files into a local output tree.
Then you copy that tree to the box.

For each video, the script makes only the files that are missing on the box.
It never replaces a subtitle file that exists.

```
Looma box (content/)            PC with GPU                          Looma box (content/)
--------------------            -----------                          --------------------
video.mp4  ──ssh──►  inventory ─► run (SRT / Whisper / NLLB) ─► out/ ──copy──►  video.vtt
video.srt                                                                        video_np.vtt
```

## 2. How the player finds the subtitles

`looma-play-video.php` adds a subtitle track only when the file is in the same folder as the video:

| File | Track |
|---|---|
| `content/<dir>/<name>.mp4` | the video |
| `content/<dir>/<name>.vtt` | English (`srclang="en"`, default track) |
| `content/<dir>/<name>_np.vtt` | Nepali (`srclang="np"`) |

`<name>` must be the video filename without its extension.
The player does not read `.srt` files.
The player does not read files in a `captions/` folder.

The page shows the tracks only when the request does not send `captions=false`.
A video activity with `play-captions: false` in `activities` sends `captions=false`.

In the browser, `js/looma.js` controls the tracks:

- The **CC** button shows or hides all tracks.
- The language flag button shows the Nepali track in Nepali mode and the English track in English mode.
- When only one track exists, the player always shows that track.

## 3. Rules for each video

The inventory puts each video into one phase:

| Phase | Condition on the box |
|---|---|
| `complete` | `<name>.vtt` and `<name>_np.vtt` exist. The script does nothing. |
| `translate` | `<name>.vtt` exists. `<name>_np.vtt` is missing. |
| `srt` | No `.vtt` exists. An `.srt` file exists. |
| `transcribe` | No subtitle file exists. |

The script looks for the `.srt` file in two locations, in this order:

1. `content/<dir>/<name>.srt`
2. `content/<parent of dir>/captions/<name>.srt`

### 3.1 English subtitles

1. If `<name>.vtt` exists on the box, the script downloads it. It uses the file only as the source for the translation.
2. If an `.srt` file exists, the script converts it to `<name>.vtt`.
3. If no subtitle file exists, Whisper transcribes the audio (see 3.3).

### 3.2 Nepali subtitles

The script makes `<name>_np.vtt` from the English subtitles:

1. The script joins short English cues into sentences. A group stops at `. ? ! : ;`, at 4 cues, or at 12 seconds.
2. NLLB-200 translates each sentence from English (`eng_Latn`) to Nepali (`npi_Deva`).
3. Each Nepali cue keeps the start time of its first English cue and the end time of its last English cue.

### 3.3 Transcription with Whisper

The script uses `faster-whisper` with the `large-v3-turbo` model.

1. `ffmpeg` extracts the audio as 16 kHz mono WAV.
2. Whisper detects the spoken language. The script compares English with the sum of the Indic languages (`ne hi mr gu bn sa pa ur as or si`), because Whisper often detects Nepali speech as Hindi or Marathi.
3. The script also selects Nepali when the video name contains Devanagari or the word `nepali`, and the English probability is less than 0.8.
4. Whisper transcribes the audio in the detected language, with voice activity detection on.
5. The script removes bad cues:
   - known Whisper hallucinations ("thanks for watching", "subscribe", URLs, …)
   - cues with a high no-speech probability and a low log probability
   - a cue that repeats the previous cue
6. The script sets the cue times from the first and last word. A cue stays on the screen for 1 second minimum. The maximum time is 2 seconds plus 0.09 seconds for each character.

The result depends on the language:

| Spoken language | `<name>.vtt` (English) | `<name>_np.vtt` (Nepali) |
|---|---|---|
| English | Whisper transcript | NLLB translation of the English |
| Nepali | NLLB translation (`npi_Deva` → `eng_Latn`) of the Nepali | Whisper transcript |

`large-v3-turbo` cannot translate. Thus NLLB makes the English text for Nepali videos.

If Whisper finds fewer than 2 cues, the script writes no file and records `no-speech`.

### 3.4 Format of the output files

- Each file starts with `WEBVTT`. Times use `HH:MM:SS.mmm`.
- A cue longer than 90 characters becomes two or more cues. The time is shared by text length.
- A cue longer than 48 characters breaks into two lines at the space nearest the middle.
- The script writes to `<file>.part` first, then renames it. A stopped run does not leave a half file.

## 4. Requirements

### 4.1 PC

- NVIDIA GPU with CUDA. The settings are for a GTX 1650 with 4 GB.
- `ffmpeg` in `PATH`.
- Python 3 virtual environment with `faster-whisper`, `ctranslate2`, `sentencepiece` and `numpy`.
- The NLLB-200 model converted to CTranslate2 format in `<BASE>/models/nllb-600m-ct2/`. This folder must contain `sentencepiece.bpe.model`.
- SSH access to the box, with a key (no password prompt).

The default paths are constants at the top of the script:

| Constant | Default | Meaning |
|---|---|---|
| `BASE` | `/mnt/looma/Projectos/looma-subtitles` | work folder: venv, models, temporary files |
| `DEFAULT_OUT` | `<BASE>/out` | output tree |
| `DEFAULT_LOCAL_CONTENT` | `/mnt/looma/Projectos/content` | optional local copy of `content/` |
| `DEFAULT_SSH` | `ssh … odroid@192.168.1.146` | SSH command for the box |
| `REMOTE_CONTENT` | `/var/www/html/content` | `content/` folder on the box |

Change these values for a different PC or box.
You can also give `--out`, `--local-content` and `--ssh`, or set the environment variable `LOOMA_BOX_SSH`.

### 4.2 Box

- `python3`, for the inventory scan.
- The videos in `REMOTE_CONTENT`. The scan follows symbolic links.

### 4.3 Local content copy (optional)

If the local copy has a video with the same size as on the box, the script reads the local file.
If not, the script copies the video from the box to a temporary file, extracts the audio, and deletes the copy.
A local copy makes the run much faster.

## 5. Procedure

1. Open a terminal on the PC and activate the virtual environment in `BASE`.

2. Make the inventory of the box:

   ```bash
   python generate_subtitles.py inventory
   ```

   The script writes `<out>/_inventory.json` and shows the number of videos in each phase.

3. Do a test on a small number of videos:

   ```bash
   python generate_subtitles.py run --limit 5
   ```

4. Examine the `.vtt` files in `<out>/`. Play one or two videos with the new subtitles.

5. Start the full run:

   ```bash
   python generate_subtitles.py run
   ```

   The script does the phases in this order: `srt`, then `translate`, then `transcribe`.

6. Make a report when the run stops:

   ```bash
   python generate_subtitles.py report
   ```

7. Copy the contents of `<out>/` into `content/` on the box. Keep the same folder structure. Do not copy `_inventory.json`, `_state.jsonl` or `*.part` files.

8. Make sure that the web server can read the new files.

9. Open some videos in Looma. Push the **CC** button and the language flag button. Make sure that both tracks show.

### 5.1 Options for `run`

| Option | Effect |
|---|---|
| `--phase srt\|translate\|transcribe` | Process only one phase. |
| `--only <text>` | Process only videos whose path contains `<text>`. |
| `--limit N` | Process only the first N videos. |
| `--retry-failed` | Also process again the videos with the status `failed-oom`. |

## 6. Progress and restart

The script writes one line for each video to `<out>/_state.jsonl`.
You can stop the run at any time and start it again.
The script skips each video that has a final status.

| Status | Meaning | Processed again? |
|---|---|---|
| `ok` | Files written. | No |
| `empty` | No English cues found. | No |
| `no-speech` | Whisper found fewer than 2 cues (music, silence). | No |
| `no-audio` | The video has no audio track. | No |
| `error` | An error occurred. The `error` field has the message. | Yes |
| `failed-oom` | The GPU had no memory 3 times for this video. | Only with `--retry-failed` |

### 6.1 GPU memory errors

- The script transcribes with a batch of 4.
- After a GPU memory error, the script tries that video again with a batch of 1.
- After 3 memory errors on one video, the script records `failed-oom`.
- After a CUDA error, the script stops with exit code 3, because the GPU context is not usable.
  Start the script again to continue. A wrapper script can do this automatically: start `run` again while the exit code is 3.
- Other programs that use the GPU (for example, a browser that plays a video) can cause memory errors. Close them during the run.

## 7. Limits

- The Nepali text is a machine translation. A Nepali speaker must examine the subtitles of important videos.
- A video in a language other than English or Nepali gets English as the language. Usually these videos have only music, and the no-speech filter removes them.
- The player supports only two tracks: English and Nepali.
