import { readFile } from "node:fs/promises";
import { extname } from "node:path";
import type { Track } from "@prisma/client";
import { parseFile, TimestampFormat } from "music-metadata";

type Lyrics = {
  synced: string | null;
  plain: string | null;
  lyricsfile?: string;
  source?: "lrclib" | "sidecar" | "embedded";
};
const empty: Lyrics = { synced: null, plain: null };
const cache = new Map<string, { expires: number; lyrics: Lyrics }>();
const pending = new Map<string, Promise<Lyrics>>();
let retryAfter = 0;

export function isTimedLrc(lrc: string): boolean {
  const leadingStamps = /^(?:\s*\[\d+:[0-5]\d(?:[.:]\d{1,3})?\])+/u;
  const metadata = /^(?:\s*\[(?:ti|ar|al|au|by|offset|re|ve|length|id|la|language|tool):[^\]]*\])+\s*$/iu;
  return !lrc.includes("\0") && lrc.split(/\r\n|\n|\r/).some((row) => {
    const line = row.trim();
    if (!leadingStamps.test(line)) return false;
    const text = line.replace(leadingStamps, "").replace(/<\d+:[0-5]\d(?:[.:]\d{1,3})?>/gu, "").trim();
    return text.length > 0 && !metadata.test(text);
  });
}

type LrclibRecord = {
  id: number;
  trackName: string;
  artistName: string;
  albumName: string;
  duration: number;
  syncedLyrics?: string;
  plainLyrics?: string;
  hasWordSync?: boolean;
  lyricsfile?: string;
};

async function fetchLyrics(url: URL): Promise<Response> {
  if (Date.now() < retryAfter) throw new Error("Lyrics provider rate limited");
  const response = await fetch(url, {
    headers: { "User-Agent": "music-streaming/0.1 (https://github.com/Oein/music-streaming)" },
    signal: AbortSignal.timeout(4500),
  });
  if (response.status === 429) {
    const seconds = Number(response.headers.get("Retry-After"));
    retryAfter = Date.now() + Math.max(60, seconds || 0) * 1000;
  }
  if (!response.ok && response.status !== 404) {
    throw new Error(`Lyrics provider returned ${response.status}`);
  }
  return response;
}

export async function searchLyrics(query: string) {
  const url = new URL("https://lrclib.net/api/search");
  url.searchParams.set("q", query);
  const response = await fetchLyrics(url);
  if (!response.ok) return [];
  const records = await response.json() as LrclibRecord[];
  return records.filter((record) => record.hasWordSync || record.syncedLyrics?.trim() || record.plainLyrics?.trim())
    .map(({ id, trackName, artistName, albumName, duration, syncedLyrics, hasWordSync }) => ({
      id, trackName, artistName, albumName, duration, synced: Boolean(hasWordSync || syncedLyrics?.trim()), wordSynced: hasWordSync === true,
    }));
}

function recordLyrics(data: LrclibRecord): Lyrics {
  const document = data.hasWordSync && typeof data.lyricsfile === "string" &&
    Buffer.byteLength(data.lyricsfile, "utf8") <= 256 * 1024
    ? data.lyricsfile : undefined;
  return {
    source: "lrclib",
    lyricsfile: document,
    synced: data.syncedLyrics?.trim() || null,
    plain: data.plainLyrics?.trim() || null,
  };
}

export async function lyricsById(id: number): Promise<Lyrics> {
  const response = await fetchLyrics(new URL(`https://lrclib.net/api/get/${id}`));
  return response.ok ? recordLyrics(await response.json() as LrclibRecord) : empty;
}

async function lookup(url: URL): Promise<Lyrics> {
  const response = await fetchLyrics(url);
  const lyrics = response.ok ? recordLyrics(await response.json() as LrclibRecord) : empty;
  if (cache.size >= 512) cache.delete(cache.keys().next().value!);
  cache.set(url.href, { expires: Date.now() + 3600_000, lyrics });
  return lyrics;
}

export async function trackLyrics(track: Track & { album: { name: string } | null }): Promise<Lyrics> {
  const extension = extname(track.filePath);
  const stem = extension ? track.filePath.slice(0, -extension.length) : track.filePath;
  for (const suffix of [".lrc", ".LRC"]) {
    const sidecar = await readFile(stem + suffix, "utf8").catch((error: NodeJS.ErrnoException) => {
      if (error.code === "ENOENT") return "";
      throw error;
    });
    if (sidecar.trim()) return { synced: sidecar.trim(), plain: null, source: "sidecar" };
  }

  const metadata = await parseFile(track.filePath, { skipCovers: true }).catch(() => null);
  const tags = metadata?.common.lyrics ?? [];
  const plain = tags.find((tag) => tag.text?.trim())?.text?.trim() ?? null;
  const timed = tags.find((tag) => tag.timeStampFormat === TimestampFormat.milliseconds &&
    tag.syncText.some((line) => line.timestamp != null && line.text.trim()));
  if (timed) {
    const synced = timed.syncText.flatMap(({ timestamp, text }) => {
      if (timestamp == null) return [];
      const minutes = Math.floor(timestamp / 60000);
      const seconds = (timestamp % 60000 / 1000).toFixed(3).padStart(6, "0");
      return [`[${minutes}:${seconds}]${text}`];
    }).join("\n");
    return { synced, plain, source: "embedded" };
  }
  if (plain) return { synced: plain, plain, source: "embedded" };

  if (!track.artist?.trim()) return empty;
  const duration = Math.round(track.duration ?? 0);
  const url = new URL("https://lrclib.net/api/get");
  url.search = new URLSearchParams({
    track_name: track.title,
    artist_name: track.artist,
    ...(track.album?.name && { album_name: track.album.name }),
    ...(duration >= 1 && duration <= 3600 && { duration: String(duration) }),
  }).toString();
  const cached = cache.get(url.href);
  if (cached && cached.expires > Date.now()) return cached.lyrics;

  const existing = pending.get(url.href);
  if (existing) return existing;
  const request = lookup(url).finally(() => pending.delete(url.href));
  pending.set(url.href, request);
  return request;
}
