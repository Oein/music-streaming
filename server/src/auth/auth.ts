import argon2 from "argon2";
import jwt from "jsonwebtoken";
import type { FastifyReply, FastifyRequest } from "fastify";
import { config } from "../config.js";
import { prisma } from "../db/client.js";
import { apiTokenPrefix, lookupApiToken, type ApiTokenScope } from "./apiTokens.js";

export interface TokenPayload {
  sub: number;
  username: string;
  isAdmin?: boolean;
}

declare module "fastify" {
  interface FastifyContextConfig {
    apiTokenScope?: ApiTokenScope;
  }
  interface FastifyRequest {
    user?: TokenPayload;
    apiTokenAuthenticated?: boolean;
  }
}

export async function verifyPassword(username: string, password: string) {
  const user = await prisma.user.findUnique({ where: { username } });
  if (!user) return null;
  const ok = await argon2.verify(user.passwordHash, password);
  return ok ? user : null;
}

export function hashPassword(password: string) {
  return argon2.hash(password);
}

export function signToken(payload: TokenPayload): string {
  return jwt.sign(payload, config.jwtSecret, { expiresIn: "30d" });
}

export function verifyToken(token: string): TokenPayload | null {
  try {
    const payload = jwt.verify(token, config.jwtSecret);
    if (typeof payload === "string" || typeof payload.sub !== "number" ||
        !Number.isSafeInteger(payload.sub) || payload.sub < 1 || typeof payload.username !== "string") {
      return null;
    }
    return { sub: payload.sub, username: payload.username, isAdmin: payload.isAdmin === true };
  } catch {
    return null;
  }
}

// Fastify preHandler that rejects unauthenticated requests.
export async function requireAuth(req: FastifyRequest, reply: FastifyReply) {
  const bearer = /^Bearer +(\S+)$/i.exec(req.headers.authorization ?? "")?.[1];
  if (bearer?.startsWith(apiTokenPrefix)) {
    const token = await lookupApiToken(bearer);
    if (!token) return reply.code(401).send({ error: "invalid or expired API token" });
    const scope = req.routeOptions.config.apiTokenScope;
    if (!scope || (scope !== "libraryRead" && !token[scope])) {
      return reply.code(403).send({ error: "API token cannot access this operation" });
    }
    reply.header("Cache-Control", "no-store");
    req.apiTokenAuthenticated = true;
    return;
  }

  // Session JWTs may also arrive in a query parameter from media players.
  const queryToken = (req.query as { token?: unknown } | undefined)?.token;
  const session = bearer ?? (typeof queryToken === "string" ? queryToken : null);
  const payload = session ? verifyToken(session) : null;
  if (!payload) {
    reply.code(401).send({ error: "unauthorized" });
    return;
  }
  req.user = payload;
}

export async function requireAdmin(req: FastifyRequest, reply: FastifyReply) {
  const user = req.user && await prisma.user.findUnique({
    where: { id: req.user.sub }, select: { isAdmin: true },
  });
  if (!user?.isAdmin) return reply.code(403).send({ error: "administrator access required" });
}

export async function requireLyricsEditor(req: FastifyRequest, reply: FastifyReply) {
  if (req.apiTokenAuthenticated && req.routeOptions.config.apiTokenScope === "writeLyrics") return;
  return requireAdmin(req, reply);
}
