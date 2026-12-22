import { readFile } from "node:fs/promises";
import { extname } from "node:path";
import type { Track } from "@prisma/client";
import { parseFile, TimestampFormat } from "music-metadata";

type Lyrics = { synced: string | null; plain: string | null };
const empty: Lyrics = { synced: null, plain: null };
const cache = new Map<string, { expires: number; lyrics: Lyrics }>();
const pending = new Map<string, Promise<Lyrics>>();
let retryAfter = 0;

async function lookup(url: URL): Promise<Lyrics> {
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
  let lyrics = empty;
  if (response.ok) {
    const data = await response.json() as { syncedLyrics?: string; plainLyrics?: string };
    lyrics = {
      synced: data.syncedLyrics?.trim() || null,
      plain: data.plainLyrics?.trim() || null,
    };
  }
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
    if (sidecar.trim()) return { synced: sidecar.trim(), plain: null };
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
    return { synced, plain };
  }
  if (plain) return { synced: plain, plain };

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
