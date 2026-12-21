// Usage: node download.mjs <list.md> [outRoot] [albumTag]
// Parses canonical playlist md (## YYYY年 headers + "NO. XXX - 《title》 - artist" lines),
// downloads each song's audio from YouTube via yt-dlp into <outRoot>/<year>/,
// then writes <albumTag>.m3u8 next to the list. Existing mp3s are skipped.
import { spawn } from 'node:child_process';
import { readFileSync, existsSync, mkdirSync, appendFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';

const LIST = path.resolve(process.argv[2] ?? '歌單.md');
const ROOT = path.resolve(process.argv[3] ?? path.dirname(LIST));
const ALBUM = process.argv[4] || path.basename(ROOT);
const FAILED_LOG = path.join(ROOT, 'failed.log');
const CONCURRENCY = 6;

const sanitize = (s) => s.replace(/[\\/:*?"<>|]/g, '_');

function parseList() {
  const lines = readFileSync(LIST, 'utf8').split(/\r?\n/);
  let year = '';
  const songs = [];
  for (const line of lines) {
    const y = line.match(/^## (\d{4})年/);
    if (y) { year = y[1]; continue; }
    const m = line.match(/^NO\. (\d+) - 《(.+?)》 - (.+)$/);
    if (m) songs.push({ no: m[1].padStart(3, '0'), title: m[2], artist: m[3].trim(), year });
  }
  return songs;
}

function targetPath(song) {
  const dir = path.join(ROOT, song.year);
  const base = sanitize(`NO.${song.no} - ${song.title} - ${song.artist}`);
  return { dir, base, mp3: path.join(dir, base + '.mp3') };
}

function download(song) {
  const { dir, base, mp3 } = targetPath(song);
  mkdirSync(dir, { recursive: true });
  if (existsSync(mp3)) return Promise.resolve({ song, status: 'skip' });

  const args = [
    `ytsearch5:${song.title} ${song.artist}`,
    '--match-filter', 'duration>=75 & duration<=780',
    '--max-downloads', '1',
    '-f', 'bestaudio/best',
    '-x', '--audio-format', 'mp3', '--audio-quality', '0',
    '--embed-metadata', '--embed-thumbnail',
    '--parse-metadata', `${song.title}:%(meta_title)s`,
    '--parse-metadata', `${song.artist}:%(meta_artist)s`,
    '--parse-metadata', `${song.year}:%(meta_date)s`,
    '--parse-metadata', `${ALBUM}:%(meta_album)s`,
    '--no-playlist',
    '-N', '4',
    '--retries', '3',
    '--no-progress', '--no-warnings',
    '-o', path.join(dir, base + '.%(ext)s'),
  ];

  return new Promise((resolve) => {
    const p = spawn('yt-dlp', args, { stdio: ['ignore', 'ignore', 'pipe'] });
    let err = '';
    p.stderr.on('data', (d) => { err += d; });
    p.on('close', () => {
      // --max-downloads exits 101 on success, so trust the file, not the exit code
      resolve({ song, status: existsSync(mp3) ? 'ok' : 'fail', err: err.slice(-400) });
    });
  });
}

const songs = parseList();
mkdirSync(ROOT, { recursive: true });
console.log(`list=${LIST} out=${ROOT} album=${ALBUM}`);
console.log(`parsed ${songs.length} songs, concurrency=${CONCURRENCY}`);
writeFileSync(FAILED_LOG, '');

let done = 0, failed = 0, skipped = 0;
const queue = [...songs];

async function worker() {
  while (queue.length) {
    const song = queue.shift();
    const r = await download(song);
    done++;
    if (r.status === 'fail') {
      failed++;
      appendFileSync(FAILED_LOG, `NO.${song.no} ${song.title} - ${song.artist}\n${r.err}\n\n`);
    }
    if (r.status === 'skip') skipped++;
    console.log(`[${done}/${songs.length}] ${r.status.toUpperCase().padEnd(4)} NO.${song.no} ${song.title} - ${song.artist}`);
  }
}

await Promise.all(Array.from({ length: CONCURRENCY }, () => worker()));

const entries = songs.map((s) => targetPath(s)).filter((t) => existsSync(t.mp3))
  .map((t) => path.relative(ROOT, t.mp3).replaceAll(path.sep, '/'));
writeFileSync(path.join(ROOT, sanitize(ALBUM) + '.m3u8'), '#EXTM3U\n' + entries.join('\n') + '\n');

console.log(`\nfinished: ok=${done - failed - skipped} skip=${skipped} fail=${failed}, m3u8=${entries.length} entries`);
if (failed) console.log(`failures logged to ${FAILED_LOG}`);
