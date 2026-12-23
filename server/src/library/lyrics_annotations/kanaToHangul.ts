/**
 * 가나를 한글 발음으로 옮긴다.
 *
 * AI 에게 물어보면 줄 단위 문장 하나로 돌아와서, 어느 발음이 어느 단어의 것인지 알 수 없다.
 * 그래서는 Apple Music 처럼 단어 아래에 발음을 맞춰 놓을 수 없다.
 * 가나는 소리와 글자가 거의 일대일이라 표로 옮길 수 있고, 그러면 단어마다 발음이 따로 나온다.
 * 사전을 읽는 일 말고는 바깥에 물어볼 것이 없어 키도 필요 없고 기다릴 일도 없다.
 *
 * 표기는 국립국어원 외래어 표기법이 아니라 노래를 따라 부르기 좋은 쪽을 골랐다.
 * 촉음은 받침으로 받고 뒤를 된소리로 적는다(だって → 닷떼). 실제로 그렇게 들린다.
 */

/** 초성·중성·종성을 조합해 한 글자를 만든다. */
const CHO = ["ㄱ", "ㄲ", "ㄴ", "ㄷ", "ㄸ", "ㄹ", "ㅁ", "ㅂ", "ㅃ", "ㅅ", "ㅆ", "ㅇ", "ㅈ", "ㅉ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ"];
const JUNG = ["ㅏ", "ㅐ", "ㅑ", "ㅒ", "ㅓ", "ㅔ", "ㅕ", "ㅖ", "ㅗ", "ㅘ", "ㅙ", "ㅚ", "ㅛ", "ㅜ", "ㅝ", "ㅞ", "ㅟ", "ㅠ", "ㅡ", "ㅢ", "ㅣ"];
const JONG = ["", "ㄱ", "ㄲ", "ㄳ", "ㄴ", "ㄵ", "ㄶ", "ㄷ", "ㄹ", "ㄺ", "ㄻ", "ㄼ", "ㄽ", "ㄾ", "ㄿ", "ㅀ", "ㅁ", "ㅂ", "ㅄ", "ㅅ", "ㅆ", "ㅇ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ"];

function compose(cho: string, jung: string, jong = ""): string {
  const c = CHO.indexOf(cho);
  const v = JUNG.indexOf(jung);
  const t = JONG.indexOf(jong);
  if (c < 0 || v < 0 || t < 0) return "";
  return String.fromCharCode(0xac00 + (c * 21 + v) * 28 + t);
}

/**
 * 가나 한 글자(요음 포함)의 자음·모음.
 *
 * か·た·ぱ 행은 자리에 따라 다르게 들린다. 보통은 거센소리로 적고(코레카라, 나이테),
 * 촉음 바로 뒤에서만 된소리가 된다(닷떼, 오콧떼). 노래 자막이 그렇게 적는다.
 */
interface Sound {
  /** 보통 자리에서 쓰는 초성. */
  cho: string;
  /** 촉음 바로 뒤에서 쓰는 된소리 초성. 없으면 [cho] 와 같다. */
  tense?: string;
  jung: string;
}

const TABLE: Record<string, Sound> = {
  あ: { cho: "ㅇ", jung: "ㅏ" }, い: { cho: "ㅇ", jung: "ㅣ" }, う: { cho: "ㅇ", jung: "ㅜ" },
  え: { cho: "ㅇ", jung: "ㅔ" }, お: { cho: "ㅇ", jung: "ㅗ" },

  か: { cho: "ㅋ", tense: "ㄲ", jung: "ㅏ" }, き: { cho: "ㅋ", tense: "ㄲ", jung: "ㅣ" },
  く: { cho: "ㅋ", tense: "ㄲ", jung: "ㅜ" }, け: { cho: "ㅋ", tense: "ㄲ", jung: "ㅔ" },
  こ: { cho: "ㅋ", tense: "ㄲ", jung: "ㅗ" },
  が: { cho: "ㄱ", jung: "ㅏ" }, ぎ: { cho: "ㄱ", jung: "ㅣ" }, ぐ: { cho: "ㄱ", jung: "ㅜ" },
  げ: { cho: "ㄱ", jung: "ㅔ" }, ご: { cho: "ㄱ", jung: "ㅗ" },

  さ: { cho: "ㅅ", jung: "ㅏ" }, し: { cho: "ㅅ", jung: "ㅣ" }, す: { cho: "ㅅ", jung: "ㅡ" },
  せ: { cho: "ㅅ", jung: "ㅔ" }, そ: { cho: "ㅅ", jung: "ㅗ" },
  ざ: { cho: "ㅈ", jung: "ㅏ" }, じ: { cho: "ㅈ", jung: "ㅣ" }, ず: { cho: "ㅈ", jung: "ㅡ" },
  ぜ: { cho: "ㅈ", jung: "ㅔ" }, ぞ: { cho: "ㅈ", jung: "ㅗ" },

  た: { cho: "ㅌ", tense: "ㄸ", jung: "ㅏ" }, ち: { cho: "ㅊ", tense: "ㅉ", jung: "ㅣ" },
  つ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅡ" }, て: { cho: "ㅌ", tense: "ㄸ", jung: "ㅔ" },
  と: { cho: "ㅌ", tense: "ㄸ", jung: "ㅗ" },
  だ: { cho: "ㄷ", jung: "ㅏ" }, ぢ: { cho: "ㅈ", jung: "ㅣ" }, づ: { cho: "ㅈ", jung: "ㅡ" },
  で: { cho: "ㄷ", jung: "ㅔ" }, ど: { cho: "ㄷ", jung: "ㅗ" },

  な: { cho: "ㄴ", jung: "ㅏ" }, に: { cho: "ㄴ", jung: "ㅣ" }, ぬ: { cho: "ㄴ", jung: "ㅜ" },
  ね: { cho: "ㄴ", jung: "ㅔ" }, の: { cho: "ㄴ", jung: "ㅗ" },

  は: { cho: "ㅎ", jung: "ㅏ" }, ひ: { cho: "ㅎ", jung: "ㅣ" }, ふ: { cho: "ㅎ", jung: "ㅜ" },
  へ: { cho: "ㅎ", jung: "ㅔ" }, ほ: { cho: "ㅎ", jung: "ㅗ" },
  ば: { cho: "ㅂ", jung: "ㅏ" }, び: { cho: "ㅂ", jung: "ㅣ" }, ぶ: { cho: "ㅂ", jung: "ㅜ" },
  べ: { cho: "ㅂ", jung: "ㅔ" }, ぼ: { cho: "ㅂ", jung: "ㅗ" },
  ぱ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅏ" }, ぴ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅣ" },
  ぷ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅜ" }, ぺ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅔ" },
  ぽ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅗ" },

  ま: { cho: "ㅁ", jung: "ㅏ" }, み: { cho: "ㅁ", jung: "ㅣ" }, む: { cho: "ㅁ", jung: "ㅜ" },
  め: { cho: "ㅁ", jung: "ㅔ" }, も: { cho: "ㅁ", jung: "ㅗ" },

  や: { cho: "ㅇ", jung: "ㅑ" }, ゆ: { cho: "ㅇ", jung: "ㅠ" }, よ: { cho: "ㅇ", jung: "ㅛ" },

  ら: { cho: "ㄹ", jung: "ㅏ" }, り: { cho: "ㄹ", jung: "ㅣ" }, る: { cho: "ㄹ", jung: "ㅜ" },
  れ: { cho: "ㄹ", jung: "ㅔ" }, ろ: { cho: "ㄹ", jung: "ㅗ" },

  わ: { cho: "ㅇ", jung: "ㅘ" }, を: { cho: "ㅇ", jung: "ㅗ" },

  // 요음. 앞 글자의 자음에 반모음이 붙은 하나의 소리다.
  きゃ: { cho: "ㅋ", tense: "ㄲ", jung: "ㅑ" }, きゅ: { cho: "ㅋ", tense: "ㄲ", jung: "ㅠ" },
  きょ: { cho: "ㅋ", tense: "ㄲ", jung: "ㅛ" },
  ぎゃ: { cho: "ㄱ", jung: "ㅑ" }, ぎゅ: { cho: "ㄱ", jung: "ㅠ" }, ぎょ: { cho: "ㄱ", jung: "ㅛ" },
  しゃ: { cho: "ㅅ", jung: "ㅑ" }, しゅ: { cho: "ㅅ", jung: "ㅠ" }, しょ: { cho: "ㅅ", jung: "ㅛ" },
  じゃ: { cho: "ㅈ", jung: "ㅑ" }, じゅ: { cho: "ㅈ", jung: "ㅠ" }, じょ: { cho: "ㅈ", jung: "ㅛ" },
  ちゃ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅑ" }, ちゅ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅠ" },
  ちょ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅛ" },
  にゃ: { cho: "ㄴ", jung: "ㅑ" }, にゅ: { cho: "ㄴ", jung: "ㅠ" }, にょ: { cho: "ㄴ", jung: "ㅛ" },
  ひゃ: { cho: "ㅎ", jung: "ㅑ" }, ひゅ: { cho: "ㅎ", jung: "ㅠ" }, ひょ: { cho: "ㅎ", jung: "ㅛ" },
  びゃ: { cho: "ㅂ", jung: "ㅑ" }, びゅ: { cho: "ㅂ", jung: "ㅠ" }, びょ: { cho: "ㅂ", jung: "ㅛ" },
  ぴゃ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅑ" }, ぴゅ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅠ" },
  ぴょ: { cho: "ㅍ", tense: "ㅃ", jung: "ㅛ" },
  みゃ: { cho: "ㅁ", jung: "ㅑ" }, みゅ: { cho: "ㅁ", jung: "ㅠ" }, みょ: { cho: "ㅁ", jung: "ㅛ" },
  りゃ: { cho: "ㄹ", jung: "ㅑ" }, りゅ: { cho: "ㄹ", jung: "ㅠ" }, りょ: { cho: "ㄹ", jung: "ㅛ" },

  // 외래어에 쓰는 것들.
  ふぁ: { cho: "ㅎ", jung: "ㅏ" }, ふぃ: { cho: "ㅎ", jung: "ㅣ" }, ふぇ: { cho: "ㅎ", jung: "ㅔ" },
  ふぉ: { cho: "ㅎ", jung: "ㅗ" }, うぃ: { cho: "ㅇ", jung: "ㅟ" }, うぇ: { cho: "ㅇ", jung: "ㅞ" },
  てぃ: { cho: "ㅌ", tense: "ㄸ", jung: "ㅣ" }, でぃ: { cho: "ㄷ", jung: "ㅣ" },
  とぅ: { cho: "ㅌ", tense: "ㄸ", jung: "ㅜ" }, どぅ: { cho: "ㄷ", jung: "ㅜ" },
  しぇ: { cho: "ㅅ", jung: "ㅔ" }, じぇ: { cho: "ㅈ", jung: "ㅔ" }, ちぇ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅔ" },
  つぁ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅏ" }, つぉ: { cho: "ㅊ", tense: "ㅉ", jung: "ㅗ" },
};

/** ん 의 받침. 뒤에 오는 소리에 따라 달라진다. */
function nasalJong(next: Sound | null): string {
  if (!next) return "ㄴ";
  const cho = next.cho;
  if (["ㅂ", "ㅃ", "ㅁ"].includes(cho)) return "ㅁ";
  if (["ㄱ", "ㄲ", "ㅋ"].includes(cho)) return "ㅇ";
  return "ㄴ";
}

/** 가타카나를 히라가나로. 표는 히라가나 하나로 둔다. */
function toHiragana(text: string): string {
  return text.replace(/[ァ-ヶ]/gu, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));
}

const SMALL_Y = new Set(["ゃ", "ゅ", "ょ"]);
const SMALL_VOWEL = new Set(["ぁ", "ぃ", "ぅ", "ぇ", "ぉ"]);

/**
 * 가나로 적힌 읽기를 한글 발음으로 옮긴다.
 * 가나가 아닌 글자(한자·라틴·기호)는 그대로 둔다.
 */
export function kanaToHangul(reading: string): string {
  const kana = toHiragana(reading);
  // 먼저 소리 단위로 끊는다. 요음은 두 글자가 한 소리다.
  const units: { sound: Sound | null; raw: string }[] = [];
  for (let i = 0; i < kana.length; i += 1) {
    const current = kana[i] ?? "";
    const next = kana[i + 1] ?? "";
    const pair = current + next;
    if (next && (SMALL_Y.has(next) || SMALL_VOWEL.has(next)) && TABLE[pair]) {
      units.push({ sound: TABLE[pair], raw: pair });
      i += 1;
      continue;
    }
    units.push({ sound: TABLE[current] ?? null, raw: current });
  }

  let out = "";
  // 촉음 바로 뒤인가. 여기서만 된소리로 적는다.
  let afterSokuon = false;

  for (let i = 0; i < units.length; i += 1) {
    const unit = units[i];
    if (!unit) continue;
    const { sound, raw } = unit;

    if (raw === "っ" || raw === "ッ") {
      // 촉음. 앞 글자에 받침을 얹는다. 앞이 없으면 버린다.
      if (out) out = out.slice(0, -1) + addJong(out.slice(-1), "ㅅ");
      afterSokuon = true;
      continue;
    }
    if (raw === "ん" || raw === "ン") {
      const following = units[i + 1]?.sound ?? null;
      if (out) out = out.slice(0, -1) + addJong(out.slice(-1), nasalJong(following));
      else out += "ㄴ";
      afterSokuon = false;
      continue;
    }
    if (raw === "ー") {
      // 장음은 한글로 늘려 적지 않는다.
      continue;
    }
    if (!sound) {
      out += raw;
      afterSokuon = false;
      continue;
    }

    out += compose(afterSokuon ? sound.tense ?? sound.cho : sound.cho, sound.jung);
    afterSokuon = false;
  }
  return out;
}

/** 한글 한 글자를 자모로 푼다. */
function decompose(syllable: string): { cho: string; jung: string; jong: string } {
  const code = syllable.charCodeAt(0) - 0xac00;
  if (code < 0 || code > 11171) return { cho: "", jung: "", jong: "" };
  return {
    cho: CHO[Math.floor(code / (21 * 28))] ?? "",
    jung: JUNG[Math.floor((code % (21 * 28)) / 28)] ?? "",
    jong: JONG[code % 28] ?? "",
  };
}

/** 한글 한 글자에 받침을 얹는다. 이미 받침이 있으면 그대로 둔다. */
function addJong(syllable: string, jong: string): string {
  const { cho, jung, jong: existing } = decompose(syllable);
  if (!cho || existing) return syllable;
  return compose(cho, jung, jong) || syllable;
}
