import korean from "@romanize/korean";
import { pinyin } from "pinyin-pro";
import { toHiragana, toKatakana, toRomaji } from "wanakana";
import { config } from "../../config.js";
import { buildFurigana, buildHangulPhonetic, isJapanese } from "./furigana.js";
import { buildPseudoSyllables } from "./pseudoKaraoke.js";

export const pronunciationModes = [
  "none", "furigana", "hangul", "romaji", "hiragana", "katakana", "romaja", "pinyin",
] as const;
export const translationLanguages = [
  "", "ko", "en", "ja", "zh-CN", "zh-TW", "es", "fr", "de", "it", "ru", "pt", "vi", "th", "id",
] as const;

type Pronunciation = typeof pronunciationModes[number];
export type AnnotationInput = { text: string; startTime?: number; endTime?: number };
type Reading = { base: string; text: string };

async function readLine(text: string, mode: Pronunciation): Promise<{
  readings?: Reading[];
  pronunciation?: string;
}> {
  if (mode === "none" || !text.trim()) return {};
  if (mode === "romaja") {
    return /\p{Script=Hangul}/u.test(text) ? { pronunciation: korean.romanize(text) } : {};
  }
  if (mode === "pinyin") {
    return /\p{Script=Han}/u.test(text) && !/[\p{Script=Hiragana}\p{Script=Katakana}]/u.test(text)
      ? { pronunciation: pinyin(text) } : {};
  }
  if (!isJapanese(text)) return {};
  if (mode === "hangul") {
    const parts = await buildHangulPhonetic(text);
    return parts?.some(part => part.phonetic) && parts.map(part => part.base).join("") === text
      ? { readings: parts.map(({ base, phonetic }) => ({ base, text: phonetic })) } : {};
  }
  const parts = await buildFurigana(text);
  if (mode === "furigana") {
    return parts && parts.map(part => part.base).join("") === text
      ? { readings: parts.map(({ base, ruby }) => ({ base, text: ruby })) } : {};
  }

  const kana = parts ? parts.map(part => part.ruby || part.base).join("") : text;
  const pronunciation = mode === "romaji" ? toRomaji(kana)
    : mode === "hiragana" ? toHiragana(kana, { passRomaji: true })
    : toKatakana(kana, { passRomaji: true });
  return pronunciation !== text ? { pronunciation } : {};
}

const translated = new Map<string, string>();
const pending = new Map<string, Promise<string>>();
let retryAfter = 0;

async function requestTranslation(text: string, language: string, signal: AbortSignal): Promise<string> {
  const key = config.googleTranslateApiKey;
  const url = key ? new URL("https://translation.googleapis.com/language/translate/v2")
    : new URL("https://translate.googleapis.com/translate_a/single");
  if (!key) {
    url.search = new URLSearchParams({ client: "gtx", sl: "auto", tl: language, dt: "t", q: text }).toString();
  }
  const response = await fetch(url, key ? {
    method: "POST", signal,
    headers: { "Content-Type": "application/json", "X-Goog-Api-Key": key },
    body: JSON.stringify({ q: text, target: language, format: "text" }),
  } : { signal });
  if (response.status === 429) {
    retryAfter = Date.now() + Math.max(60, Number(response.headers.get("Retry-After")) || 0) * 1000;
  }
  if (!response.ok) throw new Error(`Translation provider returned ${response.status}`);
  if (key) {
    const data = await response.json() as { data?: { translations?: { translatedText?: string }[] } };
    return data.data?.translations?.[0]?.translatedText?.trim() ?? "";
  }
  const data: unknown = await response.json();
  return Array.isArray(data) && Array.isArray(data[0])
    ? data[0].map(segment => Array.isArray(segment) && typeof segment[0] === "string" ? segment[0] : "").join("").trim()
    : "";
}

async function translateLine(text: string, language: string, signal: AbortSignal): Promise<string> {
  const key = JSON.stringify([language, text]);
  const cached = translated.get(key);
  if (cached !== undefined) return cached;
  const existing = pending.get(key);
  if (existing) return existing;
  if (Date.now() < retryAfter) return "";

  const job = (async () => {
    const translation = await requestTranslation(text, language, signal);
    if (translated.size >= 1024) translated.delete(translated.keys().next().value!);
    translated.set(key, translation === text ? "" : translation);
    return translated.get(key)!;
  })().finally(() => pending.delete(key));
  pending.set(key, job);
  return job;
}

export async function annotateLyrics(lines: AnnotationInput[], mode: Pronunciation, language: string) {
  // Limit concurrency as in Toss Panel. A failed supplemental line leaves the
  // original in place, and no translation is requested unless the user enables it.
  const signal = AbortSignal.timeout(9000);
  const result: Array<{
    readings?: Reading[];
    pronunciation?: string;
    translation?: string;
    syllables?: ReturnType<typeof buildPseudoSyllables>;
  }> = new Array(lines.length);
  let index = 0;

  async function worker() {
    while (index < lines.length) {
      const i = index++;
      const { text, startTime, endTime } = lines[i];
      const reading = await readLine(text, mode);
      const syllables = startTime === undefined ? undefined : buildPseudoSyllables({ text, startTime, endTime });
      const translation = language && !signal.aborted && text.trim() && !/^[♪♫~\-—\s]+$/u.test(text)
        ? await translateLine(text, language, signal).catch(() => "") : undefined;
      result[i] = { ...reading, translation, syllables };
    }
  }

  await Promise.all(Array.from({ length: Math.min(lines.length, 6) }, worker));
  return result;
}
