type Syllable = { text: string; startTime: number; endTime: number };
type TimedLine = { text: string; startTime: number; endTime?: number };

/**
 * ivLyrics 의 `PseudoKaraokeService` 포트. (LyricsService.js)
 *
 * LRCLIB 에는 줄 단위 시각만 있는 가사가 대부분이라, 그대로 두면 글자별 카라오케가
 * 영영 발동하지 않는다. 그래서 줄의 [시작, 끝] 을 글자마다의 "발음 길이" 비율로 나눠
 * 음절 타이밍을 지어낸다. 실제 발성과 정확히 맞지는 않지만, 줄이 통째로 켜졌다 꺼지는
 * 것보다 노래를 따라가기 훨씬 쉽다.
 *
 * 가중치 규칙은 원본을 따른다 — 한글 복모음·받침, 일본어 작은 가나·장음, 한자 조사,
 * 라틴 모음군 처럼 실제로 길게 발음되는 지점에 시간을 더 준다.
 */

const HANGUL_START = 0xac00;
const HANGUL_END = 0xd7a3;
const JUNGSEONG_COUNT = 21;
const JONGSEONG_COUNT = 28;

/** 두 소리가 이어지는 복모음. 단모음보다 길게 끈다. */
const COMPLEX_VOWELS = new Set([9, 10, 11, 14, 15, 16, 19]);

/** ㄴ ㄹ ㅁ ㅇ 처럼 소리가 이어지는 받침. */
const SUSTAIN_FINALS = new Set([4, 8, 16, 21, 27]);

/** 앞말에 붙어 짧게 지나가는 조사. */
const KOREAN_PARTICLES = new Set([
  "은", "는", "이", "가", "을", "를", "도", "만", "에", "엔",
  "로", "으로", "와", "과", "랑", "이랑", "한테", "께", "의", "야",
]);

const JAPANESE_SMALL_KANA = /[ゃゅょぁぃぅぇぉゎャュョァィゥェォヮヵヶ]/u;
const JAPANESE_PARTICLES = new Set(["は", "が", "を", "に", "へ", "と", "も", "で", "の", "ね", "よ", "か", "な", "さ"]);
const HAN_PARTICLES = new Set(["的", "了", "吗", "呢", "啊", "呀", "吧", "啦", "嘛", "着", "过"]);
const LATIN_CONNECTORS = new Set(["a", "an", "the", "to", "of", "in", "on", "at", "for", "and", "or", "but"]);

const PUNCTUATION = /[.,!?;:'"()[\]{}\-—–…·]/u;
const HANGUL = /[가-힯ᄀ-ᇿ㄰-㆏]/u;
const KANA = /[぀-ヿㇰ-ㇿー]/u;
const HAN = /[㐀-䶿一-鿿豈-﫿]/u;

/** 글자 하나가 한 박을 차지하는 문자 계열. */
const isPerCharScript = (char: string): boolean =>
  HANGUL.test(char) || KANA.test(char) || HAN.test(char);

const clamp = (value: number, min: number, max: number): number =>
  Math.max(min, Math.min(max, value));

/**
 * 줄을 발음 단위로 쪼갠다.
 * 한글·가나·한자는 글자 하나씩, 라틴은 단어째로, 공백은 따로 둔다.
 */
export function tokenizeLine(text: string): string[] {
  const units: string[] = [];
  let buffer = "";

  const flush = () => {
    if (buffer) units.push(buffer);
    buffer = "";
  };

  for (const char of Array.from(text)) {
    if (/\s/u.test(char)) {
      flush();
      units.push(char);
      continue;
    }
    if (isPerCharScript(char)) {
      flush();
      units.push(char);
      continue;
    }
    buffer += char;
  }
  flush();
  return units;
}

function hangulWeight(text: string, repeated: number): number {
  let weight = 0;
  for (const char of Array.from(text)) {
    const code = char.codePointAt(0)!;
    if (code < HANGUL_START || code > HANGUL_END) {
      weight += 1;
      continue;
    }
    const offset = code - HANGUL_START;
    const jungseong = Math.floor(offset / JONGSEONG_COUNT) % JUNGSEONG_COUNT;
    const jongseong = offset % JONGSEONG_COUNT;

    let charWeight = 1;
    if (COMPLEX_VOWELS.has(jungseong)) charWeight += 0.25;
    if (jongseong !== 0) charWeight += SUSTAIN_FINALS.has(jongseong) ? 0.3 : 0.12;
    weight += charWeight;
  }
  if (KOREAN_PARTICLES.has(text)) weight *= 0.7;
  return clamp(weight + repeated * 0.2, 0.55, 6.8);
}

function japaneseWeight(text: string, repeated: number): number {
  let weight = 0;
  for (const char of Array.from(text)) {
    // 拗音(ゃゅょ)은 앞 글자에 붙어 한 박을 이루므로 절반만 센다.
    if (JAPANESE_SMALL_KANA.test(char)) weight += 0.5;
    // 장음은 앞소리를 늘인다.
    else if (char === "ー") weight += 0.7;
    else weight += 1;
  }
  if (JAPANESE_PARTICLES.has(text)) weight *= 0.7;
  return clamp(weight + repeated * 0.2, 0.5, 6.8);
}

function hanWeight(text: string, repeated: number): number {
  const weight = Array.from(text).length * 1.05;
  const adjusted = HAN_PARTICLES.has(text) ? weight * 0.7 : weight;
  return clamp(adjusted + repeated * 0.2, 0.6, 6.8);
}

/** ivLyrics 의 `getUnitWeight`. */
export function getUnitWeight(unitText: string): number {
  const trimmed = unitText.trim();
  if (!trimmed) return Math.max(0.2, unitText.length * 0.15);

  const chars = Array.from(trimmed);
  let repeated = 0;
  for (let index = 1; index < chars.length; index += 1) {
    if (chars[index] === chars[index - 1]) repeated += 1;
  }

  if (chars.every((char) => PUNCTUATION.test(char))) {
    return Math.max(0.22, chars.length * 0.18);
  }
  if (chars.every((char) => HANGUL.test(char))) return hangulWeight(trimmed, repeated);
  if (chars.every((char) => KANA.test(char))) return japaneseWeight(trimmed, repeated);
  if (chars.every((char) => HAN.test(char))) return hanWeight(trimmed, repeated);

  const normalized = trimmed.toLowerCase();
  const letters = (normalized.match(/[a-z]/gu) ?? []).length;
  const digits = (normalized.match(/[0-9]/gu) ?? []).length;
  if (letters + digits === 0) return clamp(chars.length * 0.8, 0.5, 6.8);

  // 라틴 문자는 모음 덩어리 수가 음절 수에 가장 가깝다.
  const vowelGroups = (normalized.match(/[aeiouy]+/gu) ?? []).length;
  const pronunciationUnits = Math.max(vowelGroups, Math.ceil(letters / 3.4), digits);
  const connectorPenalty = LATIN_CONNECTORS.has(normalized) ? 0.72 : 1;
  // 길게 끄는 어미.
  const longEndingBoost = /(ing|ed|er|est|oo|ee|ah|oh)$/iu.test(trimmed) ? 0.42 : 0;
  return clamp(
    (pronunciationUnits * 0.95 + longEndingBoost + repeated * 0.15) * connectorPenalty,
    0.75,
    6.8,
  );
}

/** 줄 하나에 대한 의사 음절. 타이밍을 만들 수 없으면 null. */
export function buildPseudoSyllables(line: TimedLine): Syllable[] | null {
  const text = line.text ?? "";
  if (!text.trim()) return null;

  const startTime = Number.isFinite(line.startTime) ? line.startTime : 0;
  const rawEnd = line.endTime;
  const endTime = Number.isFinite(rawEnd) && (rawEnd as number) > startTime
    ? (rawEnd as number)
    : startTime + DEFAULT_LINE_MS;

  const units = tokenizeLine(text);
  if (units.length === 0) return null;

  const duration = Math.max(1, endTime - startTime);
  const weights = units.map(getUnitWeight);
  const total = weights.reduce((sum, weight) => sum + weight, 0) || units.length;

  let accumulated = 0;
  return units.map((unitText, index) => {
    const unitStart = startTime + (duration * accumulated) / total;
    accumulated += weights[index] ?? 1;
    // 마지막 단위는 반올림 오차 없이 줄 끝에 정확히 닿게 한다.
    const unitEnd = index === units.length - 1
      ? endTime
      : startTime + (duration * accumulated) / total;
    return {
      text: unitText,
      startTime: Math.round(unitStart),
      endTime: Math.max(Math.round(unitStart) + 1, Math.round(unitEnd)),
    };
  });
}

const DEFAULT_LINE_MS = 2500;
