import { prisma } from "./client.js";

// The production image runs `node dist/index.js` without the Prisma CLI, so
// `prisma db push` never runs there. Tables added after the first deploy are
// created here on startup instead. Each statement is the DDL Prisma generates
// for schema.prisma (`prisma migrate diff --from-empty --to-schema-datamodel
// prisma/schema.prisma --script`), made idempotent, so a later `db push` sees
// no difference. Keep it in sync when these models change.
const STATEMENTS = [
  `CREATE TABLE IF NOT EXISTS "TrackLyrics" (
    "trackId" INTEGER NOT NULL PRIMARY KEY,
    "text" TEXT NOT NULL,
    "synced" BOOLEAN NOT NULL,
    "lyricsfile" TEXT,
    "source" TEXT,
    "disabled" BOOLEAN NOT NULL DEFAULT false,
    CONSTRAINT "TrackLyrics_trackId_fkey" FOREIGN KEY ("trackId") REFERENCES "Track" ("id") ON DELETE CASCADE ON UPDATE CASCADE
  )`,
  `CREATE TABLE IF NOT EXISTS "ListenEvent" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "clientId" TEXT NOT NULL,
    "trackId" INTEGER,
    "title" TEXT NOT NULL,
    "artist" TEXT,
    "albumId" INTEGER,
    "albumName" TEXT,
    "day" TEXT NOT NULL,
    "startedAt" DATETIME NOT NULL,
    "seconds" REAL NOT NULL,
    "counted" BOOLEAN NOT NULL DEFAULT false,
    "device" TEXT,
    "updatedAt" DATETIME NOT NULL,
    CONSTRAINT "ListenEvent_trackId_fkey" FOREIGN KEY ("trackId") REFERENCES "Track" ("id") ON DELETE SET NULL ON UPDATE CASCADE
  )`,
  `CREATE INDEX IF NOT EXISTS "ListenEvent_day_idx" ON "ListenEvent"("day")`,
  `CREATE INDEX IF NOT EXISTS "ListenEvent_trackId_idx" ON "ListenEvent"("trackId")`,
  `CREATE TABLE IF NOT EXISTS "ApiToken" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "userId" INTEGER NOT NULL,
    "name" TEXT NOT NULL,
    "tokenHash" TEXT NOT NULL,
    "writeLyrics" BOOLEAN NOT NULL DEFAULT false,
    "streamAudio" BOOLEAN NOT NULL DEFAULT false,
    "createdAt" DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "expiresAt" DATETIME NOT NULL,
    CONSTRAINT "ApiToken_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User" ("id") ON DELETE CASCADE ON UPDATE CASCADE
  )`,
  `CREATE UNIQUE INDEX IF NOT EXISTS "ApiToken_tokenHash_key" ON "ApiToken"("tokenHash")`,
  `CREATE INDEX IF NOT EXISTS "ApiToken_userId_idx" ON "ApiToken"("userId")`,
];

async function ensureAccountSchema(): Promise<void> {
  await prisma.$transaction(async tx => {
    const users = await tx.$queryRaw<{ name: string }[]>`PRAGMA table_info("User")`;
    if (!users.some(({ name }) => name === "isAdmin")) {
      await tx.$executeRaw`ALTER TABLE "User" ADD COLUMN "isAdmin" BOOLEAN`;
    }
    // All unclassified accounts predate account creation through the admin UI.
    await tx.$executeRaw`UPDATE "User" SET "isAdmin" = true WHERE "isAdmin" IS NULL`;

    const legacyOwner = await tx.user.findFirst({
      where: { isAdmin: true }, orderBy: { id: "asc" }, select: { id: true },
    });
    for (const table of ["Playlist", "FavoriteTrack", "ListenEvent"] as const) {
      const columns = await tx.$queryRaw<{ name: string }[]>`SELECT name FROM pragma_table_info(${table})`;
      if (!columns.some(({ name }) => name === "userId")) {
        await tx.$executeRawUnsafe(`ALTER TABLE "${table}" ADD COLUMN "userId" INTEGER REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE`);
      }
      if (legacyOwner) {
        await tx.$executeRawUnsafe(`UPDATE "${table}" SET "userId" = ? WHERE "userId" IS NULL`, legacyOwner.id);
      }
    }
    await tx.$executeRaw`CREATE INDEX IF NOT EXISTS "Playlist_userId_idx" ON "Playlist"("userId")`;
    await tx.$executeRaw`CREATE UNIQUE INDEX IF NOT EXISTS "FavoriteTrack_userId_trackId_key" ON "FavoriteTrack"("userId", "trackId")`;
    await tx.$executeRaw`CREATE UNIQUE INDEX IF NOT EXISTS "ListenEvent_userId_clientId_key" ON "ListenEvent"("userId", "clientId")`;
    await tx.$executeRaw`CREATE INDEX IF NOT EXISTS "ListenEvent_userId_day_idx" ON "ListenEvent"("userId", "day")`;
    await tx.$executeRaw`DROP INDEX IF EXISTS "FavoriteTrack_trackId_key"`;
    await tx.$executeRaw`DROP INDEX IF EXISTS "ListenEvent_clientId_key"`;
  }, { timeout: 30_000 });
}

export async function ensureSchema(): Promise<void> {
  for (const sql of STATEMENTS) await prisma.$executeRawUnsafe(sql);
  await ensureAccountSchema();
  const columns = await prisma.$queryRaw<{ name: string }[]>`PRAGMA table_info("TrackLyrics")`;
  if (!columns.some(({ name }) => name === "lyricsfile")) {
    await prisma.$executeRaw`ALTER TABLE "TrackLyrics" ADD COLUMN "lyricsfile" TEXT`;
  }
  if (!columns.some(({ name }) => name === "source")) {
    await prisma.$executeRaw`ALTER TABLE "TrackLyrics" ADD COLUMN "source" TEXT`;
  }
  if (!columns.some(({ name }) => name === "disabled")) {
    await prisma.$executeRaw`ALTER TABLE "TrackLyrics" ADD COLUMN "disabled" BOOLEAN NOT NULL DEFAULT false`;
  }
}
