import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { mkdtemp, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import argon2 from "argon2";
import Fastify from "fastify";
import fastifyWebsocket from "@fastify/websocket";

test("API tokens allow only the selected library operations", async (t) => {
  const directory = await mkdtemp(path.join(tmpdir(), "musicplayer-api-tokens-"));
  const databaseUrl = `file:${path.join(directory, "test.db")}`;
  process.env.DATABASE_URL = databaseUrl;
  process.env.JWT_SECRET = randomBytes(32).toString("hex");
  const { prisma } = await import("../dist/db/client.js");
  const { ensureSchema } = await import("../dist/db/ensureSchema.js");
  const { authRoutes } = await import("../dist/routes/auth.js");
  const { adminRoutes } = await import("../dist/routes/admin.js");
  const { libraryRoutes } = await import("../dist/routes/library.js");
  const { streamRoutes } = await import("../dist/routes/stream.js");
  const { playlistRoutes } = await import("../dist/routes/playlists.js");
  const { favoriteRoutes } = await import("../dist/routes/favorites.js");
  const { statsRoutes } = await import("../dist/routes/stats.js");
  const { registerRemoteHub } = await import("../dist/remote/hub.js");
  const app = Fastify();
  t.after(async () => {
    await app.close();
    await prisma.$disconnect();
    await rm(directory, { recursive: true, force: true });
  });

  execFileSync(process.execPath, ["node_modules/prisma/build/index.js", "db", "push", "--skip-generate"], {
    cwd: fileURLToPath(new URL("../", import.meta.url)),
  });
  // Exercise the production startup migration on a library without the new table.
  await prisma.$executeRaw`DROP TABLE "ApiToken"`;
  await ensureSchema();
  await ensureSchema();
  await app.register(fastifyWebsocket);
  await app.register(authRoutes);
  await app.register(adminRoutes);
  await app.register(libraryRoutes);
  await app.register(streamRoutes);
  await app.register(playlistRoutes);
  await app.register(favoriteRoutes);
  await app.register(statsRoutes);
  await app.register(registerRemoteHub);

  const password = randomBytes(24).toString("hex");
  const passwordHash = await argon2.hash(password);
  const owner = await prisma.user.create({ data: { username: "owner", passwordHash } });
  await ensureSchema();
  assert.equal((await prisma.user.findUnique({ where: { id: owner.id } })).isAdmin, true);
  const other = await prisma.user.create({ data: { username: "other", passwordHash, isAdmin: true } });
  const fixture = fileURLToPath(new URL("../testmusic/tone_b.mp3", import.meta.url));
  const file = await stat(fixture);
  const album = await prisma.album.create({ data: { name: "Demo album", groupKey: "demo" } });
  const track = await prisma.track.create({
    data: {
      title: "Demo recording", artist: "Demo artist", albumId: album.id,
      filePath: fixture, format: "mp3", fileSize: file.size, mtimeMs: file.mtimeMs,
    },
  });

  const request = (method, url, credential, body, headers = {}) => app.inject({
    method, url, payload: body,
    headers: credential ? { ...headers, authorization: `Bearer ${credential}` } : headers,
  });
  async function login(username) {
    const response = await request("POST", "/api/auth/login", null, { username, password });
    assert.equal(response.statusCode, 200);
    return response.json().token;
  }
  const jwt = await login(owner.username);
  const otherJwt = await login(other.username);
  const management = "/api/admin/api-tokens";
  const lyrics = `/api/tracks/${track.id}/lyrics`;
  const stream = `/api/stream/${track.id}`;
  const sample = "[00:01.00]夜が明ける\n[00:03.00]A new day";

  async function createToken(permissions) {
    const response = await request("POST", management, jwt, { name: "Lyrics tool", ...permissions });
    assert.equal(response.statusCode, 201);
    assert.equal(response.headers["cache-control"], "no-store");
    const created = response.json();
    assert.match(created.token, /^mpat_[a-zA-Z0-9_-]{43}$/);
    assert.ok(!Object.hasOwn(created, "tokenHash"));
    return created;
  }

  const readOnly = await createToken({});
  const writer = await createToken({ writeLyrics: true, days: 7 });
  const listener = await createToken({ streamAudio: true });

  let memberJwt;
  await t.test("administrators can create members without granting admin access", async () => {
    const users = "/api/admin/users";
    assert.equal((await request("POST", users, null, { username: "member", password })).statusCode, 401);
    assert.equal((await request("POST", users, writer.token, { username: "member", password })).statusCode, 403);
    const created = await request("POST", users, jwt, { username: " member ", password, isAdmin: true });
    assert.equal(created.statusCode, 201);
    assert.deepEqual(Object.keys(created.json()).sort(), ["id", "isAdmin", "username"]);
    assert.equal(created.json().isAdmin, false);
    assert.equal((await request("POST", users, jwt, { username: "member", password })).statusCode, 409);
    assert.equal((await request("POST", users, jwt, { username: "new", password: "short" })).statusCode, 400);
    const stored = await prisma.user.findUnique({ where: { username: "member" } });
    assert.notEqual(stored.passwordHash, password);
    memberJwt = await login("member");
    assert.equal((await request("GET", "/api/tracks", memberJwt)).statusCode, 200);
    assert.equal((await request("GET", users, memberJwt)).statusCode, 403);
    assert.equal((await request("POST", users, memberJwt, { username: "new", password })).statusCode, 403);
    assert.equal((await request("POST", "/api/admin/folders", memberJwt, { path: "/" })).statusCode, 403);
    assert.equal((await request("POST", management, memberJwt, { name: "extra" })).statusCode, 403);
    assert.equal((await request("PUT", lyrics, memberJwt, { lrc: sample })).statusCode, 403);
  });

  await t.test("playlists, favorites and listens belong to individual accounts", async () => {
    const oldPlaylist = await prisma.playlist.create({ data: { name: "Old playlist" } });
    await prisma.favoriteTrack.create({ data: { trackId: track.id } });
    await ensureSchema();
    const playlist = `/api/playlists/${oldPlaylist.id}`;
    assert.equal((await request("GET", playlist, jwt)).statusCode, 200);
    assert.deepEqual((await request("GET", "/api/playlists", memberJwt)).json(), []);
    assert.equal((await request("GET", playlist, memberJwt)).statusCode, 404);
    assert.equal((await request("PATCH", playlist, memberJwt, { name: "Wrong user" })).statusCode, 404);
    assert.equal((await request("POST", `${playlist}/tracks`, memberJwt, { trackId: track.id })).statusCode, 404);
    assert.equal((await request("PUT", `${playlist}/tracks`, memberJwt, { trackIds: [] })).statusCode, 404);
    await request("DELETE", playlist, memberJwt);
    assert.equal((await request("GET", playlist, jwt)).statusCode, 200);

    const favorites = "/api/favorites/ids";
    assert.deepEqual((await request("GET", favorites, jwt)).json(), [track.id]);
    assert.deepEqual((await request("GET", favorites, memberJwt)).json(), []);
    const favorite = `/api/favorites/${track.id}`;
    await request("POST", favorite, memberJwt);
    assert.deepEqual((await request("GET", favorites, memberJwt)).json(), [track.id]);
    await request("DELETE", favorite, memberJwt);
    assert.deepEqual((await request("GET", favorites, jwt)).json(), [track.id]);

    const event = { clientId: "same-device-id", trackId: track.id, day: "2026-12-23", seconds: 42 };
    assert.equal((await request("POST", "/api/stats/listens", jwt, { events: [event] })).statusCode, 200);
    assert.deepEqual((await request("GET", "/api/stats/calendar", memberJwt)).json(), { days: [] });
    assert.equal((await request("POST", "/api/stats/listens", memberJwt, {
      events: [{ ...event, seconds: 68 }],
    })).statusCode, 200);
    assert.equal((await request("GET", "/api/stats/top", jwt)).json().seconds, 42);
    assert.equal((await request("GET", `/api/stats/day/${event.day}`, memberJwt)).json().seconds, 68);
  });

  await t.test("remote devices and commands are scoped to the signed-in user", async () => {
    const sockets = [];
    async function open(credential, deviceId) {
      const socket = await app.injectWS(`/ws?token=${encodeURIComponent(credential)}`);
      sockets.push(socket);
      const devices = once(socket, "message");
      socket.send(JSON.stringify({ type: "hello", deviceId }));
      return { socket, devices: JSON.parse((await devices)[0].toString()).devices };
    }
    try {
      const first = await open(jwt, "owner-device");
      const member = await open(memberJwt, "member-device");
      const second = await open(jwt, "owner-controller");
      assert.deepEqual(first.devices.map(device => device.id), ["owner-device"]);
      assert.deepEqual(member.devices.map(device => device.id), ["member-device"]);
      assert.deepEqual(second.devices.map(device => device.id), ["owner-device", "owner-controller"]);
      const command = new Promise(resolve => {
        function handle(raw) {
          const message = JSON.parse(raw.toString());
          if (message.type === "command") {
            first.socket.off("message", handle);
            resolve(message);
          }
        }
        first.socket.on("message", handle);
      });
      member.socket.send(JSON.stringify({ type: "command", target: "owner-device", command: "pause" }));
      second.socket.send(JSON.stringify({ type: "command", target: "owner-device", command: "play" }));
      assert.equal((await command).from, "owner-controller");
    } finally {
      for (const socket of sockets) socket.terminate();
    }
  });

  await t.test("token management uses the owner's session and reveals a token only once", async () => {
    const list = await request("GET", management, jwt);
    assert.equal(list.statusCode, 200);
    assert.equal(list.json().length, 3);
    for (const item of list.json()) {
      assert.ok(!Object.hasOwn(item, "token") && !Object.hasOwn(item, "tokenHash"));
      assert.ok(Date.parse(item.expiresAt) > Date.now());
    }
    const stored = await prisma.apiToken.findUnique({ where: { id: writer.id } });
    assert.match(stored.tokenHash, /^[a-f0-9]{64}$/);
    assert.notEqual(stored.tokenHash, writer.token);
    assert.deepEqual((await request("GET", management, otherJwt)).json(), []);
    assert.equal((await request("DELETE", `${management}/${writer.id}`, otherJwt)).statusCode, 204);
    assert.equal((await request("POST", management, jwt, { name: "test", days: 0 })).statusCode, 400);
    assert.equal((await request("GET", management, writer.token)).statusCode, 403);
    assert.equal((await request("POST", management, writer.token, { name: "new" })).statusCode, 403);
    assert.equal((await request("DELETE", `${management}/${readOnly.id}`, writer.token)).statusCode, 403);
  });

  await t.test("track search and headers work without exposing filesystem paths", async () => {
    const search = await request("GET", "/api/tracks?q=Demo", readOnly.token);
    assert.equal(search.statusCode, 200);
    assert.equal(search.headers["cache-control"], "no-store");
    assert.equal(search.json()[0].id, track.id);
    assert.ok(!Object.hasOwn(search.json()[0], "filePath"));
    const detail = await request("GET", `/api/albums/${album.id}`, readOnly.token);
    assert.ok(!Object.hasOwn(detail.json().tracks[0], "filePath"));
    assert.equal((await request("GET", `/api/tracks/${track.id}`, jwt)).json().filePath, fixture);
    assert.equal((await request("GET", "/api/tracks", null)).statusCode, 401);
    assert.equal((await request("GET", "/api/tracks", "mpat_invalid")).statusCode, 401);
    assert.equal((await request("GET", `/api/tracks?token=${writer.token}`, null)).statusCode, 401);
    assert.equal((await request("GET", `/api/tracks?token=${jwt}`, null)).statusCode, 200);
    assert.equal((await request("GET", "/api/admin/stats", writer.token)).statusCode, 403);
  });

  await t.test("only a writer can upload timed LRC and it is readable afterward", async () => {
    const text = { "content-type": "text/plain; charset=utf-8" };
    assert.equal((await request("PUT", lyrics, readOnly.token, sample, text)).statusCode, 403);
    assert.equal((await request("PUT", lyrics, listener.token, sample, text)).statusCode, 403);
    assert.equal((await request("PUT", lyrics, writer.token, "no timing", text)).statusCode, 400);
    assert.equal((await request("PUT", lyrics, writer.token, sample.repeat(10000), text)).statusCode, 413);
    const upload = await request("PUT", lyrics, writer.token, sample, text);
    assert.equal(upload.statusCode, 200);
    assert.equal(upload.json().source, "imported");
    assert.equal((await request("GET", lyrics, readOnly.token)).json().synced, sample);
    assert.equal((await request("DELETE", lyrics, writer.token)).statusCode, 403);
    assert.equal((await request("PUT", lyrics, jwt, { lrc: sample })).statusCode, 200);
  });

  await t.test("audio permission serves ranges and revocation or expiration denies new requests", async () => {
    assert.equal((await request("GET", stream, writer.token)).statusCode, 403);
    const partial = await request("GET", stream, listener.token, undefined, { range: "bytes=0-9" });
    assert.equal(partial.statusCode, 206);
    assert.equal(partial.headers["content-type"], "audio/mpeg");
    assert.equal(partial.rawPayload.length, 10);
    assert.equal((await request("POST", "/api/prewarm", listener.token, { ids: [track.id] })).statusCode, 403);
    assert.equal((await request("DELETE", `${management}/${writer.id}`, jwt)).statusCode, 204);
    assert.equal((await request("PUT", lyrics, writer.token, { lrc: sample })).statusCode, 401);
    await prisma.apiToken.update({ where: { id: listener.id }, data: { expiresAt: new Date(0) } });
    assert.equal((await request("GET", stream, listener.token)).statusCode, 401);
  });
});
