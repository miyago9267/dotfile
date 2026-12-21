---
name: music-hunt
description: Themed music research + batch YouTube audio download pipeline. Research well-known songs by theme (era / region / genre / game / anime) via multi-agent web research, dedup against existing playlists, emit a standard playlist markdown, then batch-download mp3s via yt-dlp. Triggers - 找歌, 抓歌, 歌單, download songs, build playlist.
alwaysApply: false
---

# music-hunt

End-to-end pipeline: research a themed song list -> write canonical playlist md -> batch download audio.

## Inputs (gather from the user's request; ask only if genuinely missing)

- `theme`: freeform description (era, region, genre, anime/game titles, seed songs the user remembers).
- `count`: target song count (default 100, hard cap 200).
- `base`: music library root (default `F:/Media/音樂`).
- `folder`: output subfolder name under base (e.g. `歐美回憶`, `日系動漫`).
- `album`: mp3 album tag (default = folder name).

## Canonical playlist format

```markdown
# <title> — <count> 首

## 1995年
NO. 001 - 《song title》 - artist
```

Year headers `## YYYY年`, lines `NO. XXX - 《title》 - artist` (NO. zero-padded, sequential by year unless the source is a ranked chart). This format is the contract between research and downloader.

## Phase 1 — exclusion set

Grep all existing `*.md` under `base` (recursive) for lines matching `^NO\. \d+ - 《(.+?)》` and collect titles. New research must not duplicate them (normalize: strip whitespace, lowercase).

## Phase 2 — research (Workflow)

Run a Workflow: split the theme into 4-8 segments (by era window × subgenre/source), one researcher agent per segment, each returning 25-30 songs via schema `{songs:[{year:int, title, artist}]}`. Prompt rules for researchers:

- Mainstream fame bar: chart toppers / KTV-karaoke staples / iconic OP-ED / rhythm-game classics everyone in that scene knows.
- Original studio version, original artist, no covers/live/remix; max 3 songs per artist per segment.
- Titles/artists in their native script (Traditional Chinese for C-pop, Japanese for J-pop, English for Western).
- Include the full exclusion list in each prompt.

Then one QC agent (schema `{remove:[], fixes:[{title,newTitle?,newArtist?,newYear?}]}`) verifying: cross-list duplicates under alternate titles, same-melody twin versions, wrong artist, year off by >1, script normalization, out-of-range years. Apply fixes in code, re-dedup, cap at `count`.

**Always re-dedup in code against the Phase 1 exclusion set after the workflow returns** — never trust the prompt-side exclusion alone (a miss happened once: the hand-built prompt exclusion list dropped one title and a duplicate slipped through).

**Dedup key: `norm(title)|norm(artist)`, not title alone.** Title-only matching across lists killed YOASOBI 祝福 (Gundam OP) against 葉倩文 祝福 — same title, unrelated songs. Title-only is acceptable only within a single same-language theme where twin-version duplicates are the threat.

## Phase 3 — write list + download

1. Write `base/歌單_<folder>.md` in canonical format.
2. Run: `node <this-skill-dir>/download.mjs "<list.md>" "<base>/<folder>" "<album>"` as background Bash. 6-way parallel yt-dlp, searches `ytsearch5:"title artist"`, duration filter 75-780s, converts to mp3 (quality 0), embeds correct title/artist/year/album metadata + thumbnail, skips existing files, logs failures to `failed.log` in the output folder, and writes `<album>.m3u8` at the end.
3. On completion: if failures exist, rerun the same command once (403s are usually transient throttling). Persistent failures: retry that song manually with a refined query (add MV / official / full ver / anime name), or report as unavailable.

## Language-specific query tips (downloader picks the top passing result — query quality matters)

- C-pop: `title artist` in Traditional Chinese works; YouTube normalizes scripts.
- J-pop / anime: query in Japanese `title artist`; official uploads and Topic channels rank well. For obscure anisong add the anime title to the query.
- Rhythm-game songs (BEMANI, maimai, CHUNITHM, Project Sekai, Arcaea...): many exist only as game-size (~2min) cuts; if the full version fails, lower the duration floor to 60s in a manual retry. Expect a higher unavailable rate (region blocks, takedowns). Stylized titles (symbols/ASCII art) — the downloader sanitizes filenames, but verify search hits the right song.
- Western: `title artist` plain; official audio uploads are abundant, lowest failure rate.

## Verify

Count mp3s vs list entries, check for <1MB files and leftover .part/.webm, confirm m3u8 entry count. Report ok/skip/fail numbers and any permanently failed songs.

## Anti-patterns

- Do not trust researcher-side exclusion alone; always re-dedup in code.
- Do not use `parallel()` barriers between download batches; the downloader already pools.
- Do not re-download existing files (the script skips them; never delete the folder to "start clean" without asking).
