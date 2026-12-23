import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { kanaToHangul } from "./kanaToHangul.js";

/**
 * 후리가나 생성. ivLyrics 의 `index.js` 후리가나 경로를 옮긴 것이다.
 *
 * kuromoji 로 형태소 분석해 각 낱말의 읽기를 얻고, 한자가 들어간 낱말에만 루비를 붙인다.
 * 낱말 전체에 읽기를 씌우면 「奪った」 위에 「うばった」 가 통째로 올라가 보기 사납다.
 * 그래서 한자 구간과 뒤따르는 가나(送り仮名)를 갈라, 한자에 해당하는 부분만 떼어 낸다.
 *   奪っ(ウバッ) -> 奪(うば) + っ
 */

export interface RubySegment {
  /** 화면에 그대로 나오는 글자. 이어 붙이면 원문이 된다. */
  base: string;
  /** 위에 작게 올릴 읽기. 한자가 아닌 구간은 비어 있다. */
  ruby: string;
}

const KANJI = /[㐀-䶿一-龯豈-﫿]/u;
const JAPANESE = /[぀-ヿ㐀-䶿一-龯]/u;
/** 옮긴 결과에 한글이 들어 있는지. 없으면 옮길 것이 없었다는 뜻이다. */
const HANGUL = /[가-힣]/u;

/**
 * kuromoji 의 기본 사전(IPADIC)이 틀리는 낱말.
 *
 * 대부분은 정확하지만, 숙자훈처럼 글자 하나하나의 음으로는 읽을 수 없는 말은
 * 사전이 낱글자로 쪼개 버린다. 「二人」이 「に + にん」이 되는 식이다.
 * 가사에 자주 나오면서 실제로 틀리는 것만 확인해서 넣었다. 문맥에 따라 갈리는 말을
 * 넣으면 오히려 틀리므로, 읽기가 사실상 하나로 굳은 것만 둔다.
 */
const READING_OVERRIDES: ReadonlyArray<readonly [string, string]> = [
  ["二人", "ふたり"],
  ["一人", "ひとり"],
  ["明後日", "あさって"],
  ["夕焼け", "ゆうやけ"],
  ["朝焼け", "あさやけ"],
  ["月明かり", "つきあかり"],
  ["宝物", "たからもの"],
];

/** 긴 것부터 맞춰 봐야 「明後日」이 「明日」로 잘리지 않는다. */
const SORTED_OVERRIDES = [...READING_OVERRIDES].sort((a, b) => b[0].length - a[0].length);

const require = createRequire(import.meta.url);
const here = dirname(fileURLToPath(import.meta.url));

interface Token {
  surface_form: string;
  reading?: string;
  pronunciation?: string;
  /** 품사. 조사·조동사는 앞말에 붙여 읽어야 한 낱말로 보인다. */
  pos?: string;
  pos_detail_1?: string;
}

interface Tokenizer {
  tokenize(text: string): Token[];
}

let tokenizerPromise: Promise<Tokenizer | null> | null = null;

/**
 * 사전을 한 번만 읽어 들인다. 30MB 가까운 파일을 곡마다 다시 읽을 수는 없다.
 * 사전을 못 찾거나 로드에 실패하면 null 을 주고, 호출부는 후리가나 없이 넘어간다.
 */
function getTokenizer(): Promise<Tokenizer | null> {
  if (tokenizerPromise) return tokenizerPromise;

  tokenizerPromise = new Promise((resolve) => {
    let kuromoji: { builder(options: { dicPath: string }): { build(callback: (error: Error | null, tokenizer: Tokenizer) => void): void } };
    let dicPath: string;
    try {
      kuromoji = require("kuromoji");
      // 앱 번들 안에서는 dist 옆에, 개발 중에는 node_modules 안에 있다.
      dicPath = join(dirname(require.resolve("kuromoji")), "..", "dict");
    } catch {
      console.warn("[furigana] kuromoji 를 찾지 못해 후리가나를 건너뜁니다.");
      resolve(null);
      return;
    }

    kuromoji.builder({ dicPath }).build((error, tokenizer) => {
      if (error) {
        console.warn("[furigana] 사전을 읽지 못했습니다:", error.message);
        resolve(null);
        return;
      }
      resolve(tokenizer);
    });
  });
  return tokenizerPromise;
}

/** 카타카나 읽기를 히라가나로. 루비는 히라가나로 다는 것이 관례다. */
function toHiragana(value: string): string {
  return value.replace(/[ァ-ヶ]/gu, (char) =>
    String.fromCharCode(char.charCodeAt(0) - 0x60),
  );
}

const hasKanji = (value: string): boolean => KANJI.test(value);

/** 일본어가 섞여 있는 줄인지. 아니면 형태소 분석 자체를 건너뛴다. */
export const isJapanese = (text: string): boolean => JAPANESE.test(text);

/**
 * 낱말 하나를 루비 조각들로 가른다.
 *
 * 한자 덩어리를 만나면, 그 뒤에 이어지는 가나가 읽기의 어디에서 시작하는지 찾아
 * 그 앞부분을 한자의 읽기로 삼는다. (ivLyrics 와 같은 방식)
 */
function splitToken(surface: string, reading: string): RubySegment[] {
  const segments: RubySegment[] = [];
  let readingIndex = 0;
  let index = 0;

  while (index < surface.length) {
    if (!hasKanji(surface[index]!)) {
      // 가나 구간은 읽기에서도 같은 길이만큼 지나간다.
      let kana = "";
      while (index < surface.length && !hasKanji(surface[index]!)) {
        kana += surface[index]!;
        index += 1;
      }
      segments.push({ base: kana, ruby: "" });
      readingIndex += kana.length;
      continue;
    }

    let kanji = "";
    while (index < surface.length && hasKanji(surface[index]!)) {
      kanji += surface[index]!;
      index += 1;
    }

    // 한자 뒤에 붙는 가나를 읽기 안에서 찾아 경계를 잡는다.
    let trailingKana = "";
    let lookahead = index;
    while (lookahead < surface.length && !hasKanji(surface[lookahead]!)) {
      trailingKana += surface[lookahead]!;
      lookahead += 1;
    }

    const remaining = reading.slice(readingIndex);
    let kanjiReading: string;
    if (trailingKana.length > 0) {
      const suffix = toHiragana(trailingKana);
      // In 歌う (うたう), the final う is okurigana even though the reading
      // also starts with う. Match the suffix at the end of the token first.
      const at = lookahead === surface.length && remaining.endsWith(suffix)
        ? remaining.length - suffix.length
        : remaining.indexOf(suffix, 1);
      kanjiReading = at > 0 ? remaining.slice(0, at) : at === 0 ? "" : remaining;
    } else {
      kanjiReading = remaining;
    }

    segments.push({ base: kanji, ruby: kanjiReading });
    readingIndex += kanjiReading.length;
  }

  return segments;
}

/** 이어지는 같은 성격의 조각을 합쳐 개수를 줄인다. */
function compact(segments: RubySegment[]): RubySegment[] {
  const out: RubySegment[] = [];
  for (const segment of segments) {
    if (!segment.base) continue;
    const last = out[out.length - 1];
    if (last && !last.ruby && !segment.ruby) {
      last.base += segment.base;
      continue;
    }
    out.push({ ...segment });
  }
  return out;
}

/** 예외 표에 걸리는 구간과 그렇지 않은 구간으로 나눈다. */
function splitByOverrides(text: string): { text: string; reading: string | null }[] {
  const chunks: { text: string; reading: string | null }[] = [];
  let buffer = "";
  let index = 0;

  const flush = () => {
    if (buffer) chunks.push({ text: buffer, reading: null });
    buffer = "";
  };

  outer: while (index < text.length) {
    for (const [surface, reading] of SORTED_OVERRIDES) {
      if (text.startsWith(surface, index)) {
        flush();
        chunks.push({ text: surface, reading });
        index += surface.length;
        continue outer;
      }
    }
    buffer += text[index]!;
    index += 1;
  }
  flush();
  return chunks;
}

/**
 * 한 줄을 루비 조각으로 가른다. 일본어가 아니거나 사전이 없으면 null.
 * null 은 "후리가나 없음" 이고, 호출부는 원문을 그대로 쓰면 된다.
 */
export async function buildFurigana(text: string): Promise<RubySegment[] | null> {
  if (!text.trim() || !isJapanese(text)) return null;
  const tokenizer = await getTokenizer();
  if (!tokenizer) return null;

  const segments: RubySegment[] = [];
  // 예외 표에 걸리는 구간을 먼저 떼어 내고, 남은 조각만 형태소 분석에 넘긴다.
  for (const chunk of splitByOverrides(text)) {
    if (chunk.reading !== null) {
      segments.push(...splitToken(chunk.text, chunk.reading));
      continue;
    }
    for (const token of tokenizer.tokenize(chunk.text)) {
      const surface = token.surface_form;
      const rawReading = token.reading ?? token.pronunciation ?? "";
      if (!hasKanji(surface) || !rawReading) {
        segments.push({ base: surface, ruby: "" });
        continue;
      }
      segments.push(...splitToken(surface, toHiragana(rawReading)));
    }
  }

  const compacted = compact(segments);
  // 루비가 하나도 안 붙었으면 굳이 조각으로 나눠 보낼 필요가 없다.
  return compacted.some((segment) => segment.ruby) ? compacted : null;
}

/** 원문 한 덩어리와 그 아래에 붙일 한글 발음. */
export interface PhoneticSegment {
  base: string;
  phonetic: string;
}

/**
 * 한 줄을 낱말 단위로 끊고 각 낱말 아래에 붙일 한글 발음을 만든다.
 *
 * AI 에게 물으면 줄 하나가 통째로 돌아와서 어느 발음이 어느 낱말의 것인지 알 수 없다.
 * 그래서는 Apple Music 처럼 낱말 아래에 발음을 맞춰 놓을 수 없다.
 * 여기서는 형태소 분석이 이미 알고 있는 읽기를 그대로 쓰므로 낱말과 발음이 어긋나지 않고,
 * 바깥에 물어볼 일이 없어 키도 기다림도 없다.
 */
export async function buildHangulPhonetic(text: string): Promise<PhoneticSegment[] | null> {
  if (!text.trim() || !isJapanese(text)) return null;
  const tokenizer = await getTokenizer();
  if (!tokenizer) return null;

  const out: PhoneticSegment[] = [];
  let base = "";
  let reading = "";
  let lastPos = "";

  const flush = (): void => {
    if (!base) return;
    const phonetic = kanaToHangul(reading);
    // 옮길 소리가 없는 것에는 발음을 붙이지 않는다.
    //
    // 라틴 글자나 기호, 숫자는 가나가 아니라서 그대로 되돌아온다. 그것을 아래에 또 적으면
    // 같은 말이 두 줄이 되어 읽는 데 방해만 된다. 한글이 하나도 없거나 원문과 같으면 비운다.
    const worth = HANGUL.test(phonetic) && phonetic !== base;
    out.push({ base, phonetic: worth ? phonetic : "" });
    base = "";
    reading = "";
  };

  for (const chunk of splitByOverrides(text)) {
    if (chunk.reading !== null) {
      flush();
      out.push({ base: chunk.text, phonetic: kanaToHangul(chunk.reading) });
      continue;
    }

    for (const token of tokenizer.tokenize(chunk.text)) {
      const surface = token.surface_form;
      if (!surface) continue;

      // 공백은 낱말의 경계다. 그 자리에서 끊고 공백 자체도 자리를 지킨다.
      if (!surface.trim()) {
        flush();
        lastPos = "";
        out.push({ base: surface, phonetic: "" });
        continue;
      }

      // 앞말에 붙여 한 덩어리로 읽어야 할 것들.
      //
      // 사전은 문법 단위로 잘게 끊는다. 「乾いた」가 「乾い」+「た」로, 「夏日」이 두 명사로
      // 갈리는 식이다. 그대로 두면 발음도 조각조각 흩어져 읽기 어렵다.
      // 조사·조동사·접미사는 앞에 붙이고, 명사가 이어지면 한 낱말로 본다.
      const attaches = base.length > 0 && (
        token.pos === "助詞"
        || token.pos === "助動詞"
        || token.pos_detail_1 === "接尾"
        || token.pos_detail_1 === "非自立"
        || (lastPos === "名詞" && token.pos === "名詞")
        || (lastPos === "動詞" && token.pos === "動詞")
      );
      if (!attaches) flush();
      lastPos = token.pos ?? "";

      base += surface;
      // 사전이 읽기를 모르는 글자(라틴·기호)는 적힌 그대로 읽는다.
      reading += token.reading && token.reading !== "*" ? token.reading : surface;
    }
  }
  flush();
  return out.length > 0 ? out : null;
}
