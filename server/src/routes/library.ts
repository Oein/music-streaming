import type { FastifyInstance } from "fastify";
import sharp from "sharp";
import { Prisma } from "@prisma/client";
import { isTimedLrc, lyricsById, searchLyrics, trackLyrics } from "../library/lyrics.js";
import { annotateLyrics, pronunciationModes, translationLanguages } from "../library/lyrics_annotations/index.js";
import { requireAuth, requireLyricsEditor } from "../auth/auth.js";
import { prisma } from "../db/client.js";

// In-memory cache of converted WebP covers, keyed by `${id}:${size}`.
const coverCache = new Map<string, Buffer>();
const maxLyricsBytes = 256 * 1024;
const coverKey = (id: number, size: number) => `${id}:${size}`;
function getCoverCache(id: number, size: number): Buffer | undefined {
  return coverCache.get(coverKey(id, size));
}
function setCoverCache(id: number, size: number, buf: Buffer): void {
  // Simple bound to avoid unbounded growth.
  if (coverCache.size > 2000) coverCache.clear();
  coverCache.set(coverKey(id, size), buf);
}

function visibleTrack<T extends { filePath: string }>(track: T, forApiToken?: boolean) {
  if (!forApiToken) return track;
  const { filePath, ...metadata } = track;
  return metadata;
}

// Build the artist label for an album: show up to 2 distinct track artists,
// and "Various Artists" when there are more.
async function albumArtistLabel(
  albumId: number,
  stored: string | null
): Promise<string | null> {
  const rows = await prisma.track.findMany({
    where: { albumId, artist: { not: null } },
    distinct: ["artist"],
    select: { artist: true },
    take: 3,
  });
  const artists = rows.map((r) => r.artist!).filter(Boolean);
  if (artists.length === 0) return stored;
  if (artists.length <= 2) return artists.join(", ");
  return "Various Artists";
}

export async function libraryRoutes(app: FastifyInstance) {
  app.addHook("preHandler", requireAuth);

  // List albums with track counts and a computed artist label.
  app.get("/api/albums", { config: { apiTokenScope: "libraryRead" } }, async () => {
    const albums = await prisma.album.findMany({
      orderBy: [{ albumArtist: "asc" }, { name: "asc" }],
      include: { _count: { select: { tracks: true } } },
    });
    return Promise.all(
      albums.map(async (a) => ({
        id: a.id,
        name: a.name,
        albumArtist: await albumArtistLabel(a.id, a.albumArtist),
        year: a.year,
        coverArtId: a.coverArtId,
        trackCount: a._count.tracks,
      }))
    );
  });

  // Album detail with ordered tracks.
  app.get("/api/albums/:id", { config: { apiTokenScope: "libraryRead" } }, async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid album id" });
    }
    const album = await prisma.album.findUnique({
      where: { id },
      include: {
        tracks: { orderBy: [{ discNo: "asc" }, { trackNo: "asc" }, { title: "asc" }] },
      },
    });
    if (!album) return reply.code(404).send({ error: "not found" });
    return {
      ...album,
      albumArtist: await albumArtistLabel(album.id, album.albumArtist),
      tracks: album.tracks.map((t) => visibleTrack(
        { ...t, coverArtId: t.coverArtId ?? album.coverArtId }, req.apiTokenAuthenticated,
      )),
    };
  });

  // Flat track list (searchable).
  app.get("/api/tracks", { config: { apiTokenScope: "libraryRead" } }, async (req, reply) => {
    const query = (req.query as { q?: unknown }).q;
    if (query !== undefined && typeof query !== "string") {
      return reply.code(400).send({ error: "invalid track query" });
    }
    const q = query?.trim();
    const tracks = await prisma.track.findMany({
      where: q
        ? {
            OR: [
              { title: { contains: q } },
              { artist: { contains: q } },
            ],
          }
        : undefined,
      orderBy: [{ artist: "asc" }, { title: "asc" }],
      take: 1000,
      include: { album: { select: { coverArtId: true } } },
    });
    return tracks.map((t) => {
      const { album, ...rest } = t;
      return visibleTrack(
        { ...rest, coverArtId: t.coverArtId ?? album?.coverArtId ?? null }, req.apiTokenAuthenticated,
      );
    });
  });

  app.get("/api/tracks/:id", { config: { apiTokenScope: "libraryRead" } }, async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid track id" });
    }
    const track = await prisma.track.findUnique({ where: { id } });
    if (!track) return reply.code(404).send({ error: "not found" });
    return visibleTrack(track, req.apiTokenAuthenticated);
  });

  app.get("/api/lyrics/search", async (req, reply) => {
    const query = (req.query as { q?: unknown }).q;
    if (typeof query !== "string" || !query.trim() || query.length > 256) {
      return reply.code(400).send({ error: "invalid search query" });
    }
    try {
      return await searchLyrics(query.trim());
    } catch (error) {
      req.log.warn({ err: error }, "Could not search lyrics provider");
      return reply.code(502).send({ error: "lyrics search unavailable" });
    }
  });

  app.post("/api/lyrics/annotations", async (req, reply) => {
    const { lines, pronunciation = "none", translation = "" } = (req.body ?? {}) as {
      lines?: unknown;
      pronunciation?: unknown;
      translation?: unknown;
    };
    const mode = pronunciationModes.find(option => option === pronunciation);
    const language = translationLanguages.find(option => option === translation);
    if (mode === undefined || language === undefined || !Array.isArray(lines) || lines.length > 256 ||
      !lines.every(line => line && typeof line.text === "string" && line.text.length <= 1000 &&
        (line.startTime === undefined || Number.isSafeInteger(line.startTime)) &&
        (line.endTime === undefined || Number.isSafeInteger(line.endTime)))) {
      return reply.code(400).send({ error: "invalid lyrics annotation request" });
    }
    return annotateLyrics(lines, mode, language);
  });

  app.get("/api/tracks/:id/lyrics", { config: { apiTokenScope: "libraryRead" } }, async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid track id" });
    }
    const track = await prisma.track.findUnique({
      where: { id },
      include: {
        album: { select: { name: true } },
        lyrics: { select: { synced: true, text: true, lyricsfile: true, source: true, disabled: true } },
      },
    });
    if (!track) return reply.code(404).send({ error: "not found" });
    if (track.lyrics?.disabled) return { synced: null, plain: null, disabled: true };
    if (track.lyrics) {
      const { synced, text, lyricsfile, source } = track.lyrics;
      return {
        synced: synced ? text : null,
        plain: synced ? null : text,
        lyricsfile,
        source: source ?? (lyricsfile ? "lrclib" : "saved"),
      };
    }
    try {
      return await trackLyrics(track);
    } catch (error) {
      req.log.warn({ err: error, trackId: id }, "Could not load lyrics");
      return reply.code(502).send({ error: "lyrics unavailable" });
    }
  });

  app.put("/api/tracks/:id/lyrics", {
    config: { apiTokenScope: "writeLyrics" }, preHandler: requireLyricsEditor,
  }, async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid track id" });
    }
    const { lrc, lrclibId } = (typeof req.body === "string" ? { lrc: req.body } : req.body ?? {}) as {
      lrc?: unknown;
      lrclibId?: unknown;
    };
    if (lrc !== undefined && lrclibId !== undefined) {
      return reply.code(400).send({ error: "choose one lyrics source" });
    }
    let text: string;
    let synced: boolean;
    let source: "imported" | "lrclib";
    let lyricsfile: string | null = null;
    if (typeof lrc === "string") {
      if (Buffer.byteLength(lrc, "utf8") > maxLyricsBytes) {
        return reply.code(413).send({ error: "lyrics exceed 256 KB" });
      }
      if (!isTimedLrc(lrc)) {
        return reply.code(400).send({ error: "expected a timed UTF-8 LRC file" });
      }
      text = lrc;
      source = "imported";
      synced = true;
    } else if (typeof lrclibId === "number" && Number.isSafeInteger(lrclibId) && lrclibId > 0) {
      const track = await prisma.track.findUnique({ where: { id }, select: { id: true } });
      if (!track) return reply.code(404).send({ error: "not found" });
      try {
        const selected = await lyricsById(lrclibId);
        text = selected.synced ?? selected.plain ?? "";
        synced = selected.synced !== null;
        lyricsfile = selected.lyricsfile ?? null;
        source = "lrclib";
      } catch (error) {
        req.log.warn({ err: error, trackId: id }, "Could not load selected lyrics");
        return reply.code(502).send({ error: "lyrics provider unavailable" });
      }
      if (!text && !lyricsfile) return reply.code(404).send({ error: "lyrics not found" });
      if (Buffer.byteLength(text, "utf8") > maxLyricsBytes) {
        return reply.code(413).send({ error: "lyrics exceed 256 KB" });
      }
    } else {
      return reply.code(400).send({ error: "expected a timed UTF-8 LRC file or LRCLIB ID" });
    }
    try {
      await prisma.trackLyrics.upsert({
        where: { trackId: id },
        create: { trackId: id, text, synced, lyricsfile, source },
        update: { text, synced, lyricsfile, source, disabled: false },
      });
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === "P2003") {
        return reply.code(404).send({ error: "not found" });
      }
      throw error;
    }
    return { synced: synced ? text : null, plain: synced ? null : text, lyricsfile, source };
  });

  app.delete("/api/tracks/:id/lyrics", { preHandler: requireLyricsEditor }, async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid track id" });
    }
    const disabled = { text: "", synced: false, lyricsfile: null, source: null, disabled: true };
    try {
      await prisma.trackLyrics.upsert({
        where: { trackId: id },
        create: { trackId: id, ...disabled },
        update: disabled,
      });
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === "P2003") {
        return reply.code(404).send({ error: "not found" });
      }
      throw error;
    }
    return reply.code(204).send();
  });

  app.post("/api/tracks/:id/lyrics/restore", { preHandler: requireLyricsEditor }, async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid track id" });
    }
    await prisma.trackLyrics.deleteMany({ where: { trackId: id, disabled: true } });
    return reply.code(204).send();
  });

  // Cover art as WebP (smaller than the stored JPEG/PNG). An optional ?size=
  // resizes to a square thumbnail — useful for list/search views. Converted
  // buffers are cached in memory keyed by (id, size) since covers are immutable.
  app.get("/api/cover/:id", async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    const sizeRaw = (req.query as { size?: string }).size;
    const size = sizeRaw ? Math.min(Math.max(parseInt(sizeRaw, 10) || 0, 16), 1024) : 0;

    const cached = getCoverCache(id, size);
    if (cached) {
      reply.header("Content-Type", "image/webp");
      reply.header("Cache-Control", "public, max-age=31536000, immutable");
      return reply.send(cached);
    }

    const cover = await prisma.coverArt.findUnique({ where: { id } });
    if (!cover) return reply.code(404).send({ error: "not found" });

    let img = sharp(Buffer.from(cover.data));
    if (size > 0) {
      img = img.resize(size, size, { fit: "cover" });
    }
    const webp = await img.webp({ quality: 80 }).toBuffer();
    setCoverCache(id, size, webp);

    reply.header("Content-Type", "image/webp");
    reply.header("Cache-Control", "public, max-age=31536000, immutable");
    return reply.send(webp);
  });
}
