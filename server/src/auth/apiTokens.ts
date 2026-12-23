import { createHash, randomBytes } from "node:crypto";
import { prisma } from "../db/client.js";

export const apiTokenPrefix = "mpat_";
export type ApiTokenScope = "libraryRead" | "writeLyrics" | "streamAudio";

export const apiTokenListFields = {
  id: true,
  name: true,
  writeLyrics: true,
  streamAudio: true,
  createdAt: true,
  expiresAt: true,
} as const;

function hashToken(token: string): string {
  return createHash("sha256").update(token).digest("hex");
}

export async function issueApiToken(options: {
  userId: number;
  name: string;
  expiresAt: Date;
  writeLyrics: boolean;
  streamAudio: boolean;
}) {
  const token = apiTokenPrefix + randomBytes(32).toString("base64url");
  const record = await prisma.apiToken.create({
    data: { ...options, tokenHash: hashToken(token) },
    select: apiTokenListFields,
  });
  return { ...record, token };
}

export async function lookupApiToken(token: string) {
  if (!/^mpat_[a-zA-Z0-9_-]{43}$/.test(token)) return null;
  return prisma.apiToken.findFirst({
    where: { tokenHash: hashToken(token), expiresAt: { gt: new Date() }, user: { isAdmin: true } },
    select: { writeLyrics: true, streamAudio: true },
  });
}
