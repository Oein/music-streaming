import { promises as fs } from "node:fs";
import path from "node:path";
import os from "node:os";
import type { FastifyInstance } from "fastify";
import { Prisma } from "@prisma/client";
import { hashPassword, requireAdmin, requireAuth } from "../auth/auth.js";
import { apiTokenListFields, issueApiToken } from "../auth/apiTokens.js";
import { prisma } from "../db/client.js";
import { getScanStatus, scanAll, scanFolder } from "../library/scanner.js";

// Normalize an extensions selection to a stored comma string, or null (= all).
function normalizeExtensions(input: string[] | string | undefined): string | null {
  if (input == null) return null;
  const arr = Array.isArray(input) ? input : input.split(",");
  const cleaned = arr
    .map((e) => e.trim().replace(/^\./, "").toLowerCase())
    .filter(Boolean);
  return cleaned.length > 0 ? cleaned.join(",") : null;
}

export async function adminRoutes(app: FastifyInstance) {
  app.addHook("preHandler", requireAuth);
  app.addHook("preHandler", requireAdmin);

  const userFields = { id: true, username: true, isAdmin: true } as const;

  app.get("/api/admin/users", async (_req, reply) => {
    reply.header("Cache-Control", "no-store");
    return prisma.user.findMany({ orderBy: { username: "asc" }, select: userFields });
  });

  app.post("/api/admin/users", async (req, reply) => {
    const { username, password } = (req.body ?? {}) as { username?: unknown; password?: unknown };
    const name = typeof username === "string" ? username.trim() : "";
    if (!name || name.length > 64 || /\p{Cc}/u.test(name)) {
      return reply.code(400).send({ error: "username must contain 1 to 64 printable characters" });
    }
    if (typeof password !== "string" || password.trim().length < 12 || password.length > 256) {
      return reply.code(400).send({ error: "password must contain 12 to 256 characters" });
    }
    try {
      const user = await prisma.user.create({
        data: { username: name, passwordHash: await hashPassword(password), isAdmin: false },
        select: userFields,
      });
      return reply.code(201).header("Cache-Control", "no-store").send(user);
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === "P2002") {
        return reply.code(409).send({ error: "username already exists" });
      }
      throw error;
    }
  });

  app.get("/api/admin/api-tokens", async (req, reply) => {
    reply.header("Cache-Control", "no-store");
    return prisma.apiToken.findMany({
      where: { userId: req.user!.sub },
      orderBy: { id: "desc" },
      select: apiTokenListFields,
    });
  });

  app.post("/api/admin/api-tokens", async (req, reply) => {
    const { name, days = 30, writeLyrics = false, streamAudio = false } = (req.body ?? {}) as {
      name?: unknown;
      days?: unknown;
      writeLyrics?: unknown;
      streamAudio?: unknown;
    };
    const label = typeof name === "string" ? name.trim() : "";
    if (!label || label.length > 80) {
      return reply.code(400).send({ error: "token name must contain 1 to 80 characters" });
    }
    if (typeof days !== "number" || !Number.isInteger(days) || days < 1 || days > 365 ||
      typeof writeLyrics !== "boolean" || typeof streamAudio !== "boolean") {
      return reply.code(400).send({ error: "invalid token permissions or expiration" });
    }
    const token = await issueApiToken({
      userId: req.user!.sub,
      name: label,
      writeLyrics,
      streamAudio,
      expiresAt: new Date(Date.now() + days * 86_400_000),
    });
    return reply.code(201).header("Cache-Control", "no-store").send(token);
  });

  app.delete("/api/admin/api-tokens/:id", async (req, reply) => {
    const id = Number((req.params as { id: string }).id);
    if (!Number.isSafeInteger(id) || id < 1) {
      return reply.code(400).send({ error: "invalid token id" });
    }
    await prisma.apiToken.deleteMany({ where: { id, userId: req.user!.sub } });
    return reply.code(204).send();
  });

  app.get("/api/admin/folders", async () => {
    return prisma.libraryFolder.findMany({ orderBy: { addedAt: "asc" } });
  });

  app.post("/api/admin/folders", async (req, reply) => {
    const { path: folderPath, extensions } = (req.body ?? {}) as {
      path?: string;
      extensions?: string[] | string;
    };
    if (!folderPath?.trim()) return reply.code(400).send({ error: "path required" });
    const resolved = path.resolve(folderPath.trim());
    try {
      const stat = await fs.stat(resolved);
      if (!stat.isDirectory()) {
        return reply.code(400).send({ error: "path is not a directory" });
      }
    } catch {
      return reply.code(400).send({ error: "path does not exist" });
    }
    const folder = await prisma.libraryFolder.create({
      data: { path: resolved, extensions: normalizeExtensions(extensions) },
    });
    return folder;
  });

  // Update a folder's extension filter.
  app.patch("/api/admin/folders/:id", async (req) => {
    const id = Number((req.params as { id: string }).id);
    const { extensions } = (req.body ?? {}) as {
      extensions?: string[] | string;
    };
    return prisma.libraryFolder.update({
      where: { id },
      data: { extensions: normalizeExtensions(extensions) },
    });
  });

  app.delete("/api/admin/folders/:id", async (req) => {
    const id = Number((req.params as { id: string }).id);
    // deleteMany never throws on a missing row (unlike delete).
    await prisma.libraryFolder.deleteMany({ where: { id } });
    return { ok: true };
  });

  // Trigger a scan (single folder or all). Runs in background; poll status.
  app.post("/api/admin/scan", async (req, reply) => {
    const { folderId } = (req.body ?? {}) as { folderId?: number };
    if (getScanStatus().running) {
      return reply.code(409).send({ error: "scan already running" });
    }
    const run = folderId ? scanFolder(folderId) : scanAll();
    run.catch((e) => app.log.error(e));
    return { started: true };
  });

  app.get("/api/admin/scan/status", async () => getScanStatus());

  app.get("/api/admin/stats", async req => {
    const [albums, tracks, playlists] = await Promise.all([
      prisma.album.count(),
      prisma.track.count(),
      prisma.playlist.count({ where: { userId: req.user!.sub } }),
    ]);
    return { albums, tracks, playlists };
  });

  // Lightweight server-side directory browser to help pick folder paths.
  app.get("/api/admin/browse", async (req, reply) => {
    const dir = (req.query as { path?: string }).path?.trim() || os.homedir();
    const resolved = path.resolve(dir);
    try {
      const entries = await fs.readdir(resolved, { withFileTypes: true });
      const dirs = entries
        .filter((e) => e.isDirectory() && !e.name.startsWith("."))
        .map((e) => ({ name: e.name, path: path.join(resolved, e.name) }))
        .sort((a, b) => a.name.localeCompare(b.name));
      return { path: resolved, parent: path.dirname(resolved), dirs };
    } catch {
      return reply.code(400).send({ error: "cannot read directory" });
    }
  });
}
