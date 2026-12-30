import type { MarkedExtension, Tokens } from 'marked'

// CJK scripts (Hangul, Han, Hiragana, Katakana) attach postpositions and words
// directly to closing punctuation/code spans without intervening spaces.
const CJK_CLASS = '\\p{Script=Hangul}\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}'
const CJK_RE = new RegExp(`[${CJK_CLASS}]`, 'u')

// Punctuation/symbols that may precede a closing `*`/`~~` delimiter immediately
// before a CJK character. Exclude opening brackets/quotes (`Ps`, `Pi`) and any
// punctuation immediately preceded by whitespace/opening brackets so nested
// emphasis such as `**외부 (**내부**) 끝**` and `**외부 "**내부**" 끝**` still opens.
const CLOSABLE_PUNCT_AST = '(?<![\\s\\p{Ps}\\p{Pi}])(?!\\*)(?!\\p{Ps})(?!\\p{Pi})[\\p{P}\\p{S}]'
const CLOSABLE_PUNCT_DEL = '(?<![\\s\\p{Ps}\\p{Pi}])(?!~)(?!\\p{Ps})(?!\\p{Pi})[\\p{P}\\p{S}]'

// Mirrors marked's 6-group `emStrongRDelimAst` structure with two fixes:
// 1. Group 1 allows closable punctuation/symbols before `**`+ + CJK (`**`code`**을`,
//    `**(a)**을`, `**100%**를`, `***(a)***을`) while leaving single `*` strictly CommonMark
//    so multiplication/footnote asterisks (`단가*(수량+1)*환율`, `*(부가세 별도)*참고`) stay literal.
// 2. Single `~` is treated as ordinary Unicode symbol (`\p{S}`), not a word char,
//    so `**`02:22:52Z`**~**`02:23:09Z`**` and `**`foo`**~`bar`` close cleanly.
const EM_STRONG_R_DELIM_AST_CJK = new RegExp(
  '^[^_*]*?__[^_*]*?\\*[^_*]*?(?=__)'
  + '|[^*]+(?=[^*])'
  + `|(?:(?!\\*)[\\p{P}\\p{S}](?=(?:\\*+)(?:[\\s]|$))|${CLOSABLE_PUNCT_AST}(?=\\*{2,}[${CJK_CLASS}]))(\\*+)`
  + '|[^\\s\\p{P}\\p{S}](\\*+)(?!\\*)(?=[\\s\\p{P}\\p{S}]|$)'
  + '|(?!\\*)[\\s\\p{P}\\p{S}](\\*+)(?=[^\\s\\p{P}\\p{S}])'
  + '|[\\s](\\*+)(?!\\*)(?=[\\p{P}\\p{S}])'
  + '|(?!\\*)[\\p{P}\\p{S}](\\*+)(?!\\*)(?=[\\p{P}\\p{S}])'
  + '|[^\\s\\p{P}\\p{S}](\\*+)(?=[^\\s\\p{P}\\p{S}])',
  'gu',
)

// Double-tilde-only closing delimiter matcher with CJK right-flanking support
// (`~~`code`~~을`, `~~(테스트)~~을`). Single `~` is never paired as `<del>`.
const DEL_R_DELIM_DOUBLE_CJK = new RegExp(
  '^[^~]+(?=[^~])'
  + `|(?:(?!~)[\\p{P}\\p{S}](?=~~(?:[\\s]|$))|${CLOSABLE_PUNCT_DEL}(?=~~[${CJK_CLASS}]))(~~)(?!~)`
  + '|[^\\s\\p{P}\\p{S}](~~)(?!~)(?=[\\s\\p{P}\\p{S}]|$)'
  + '|(?!~)[\\s\\p{P}\\p{S}](~~)(?!~)(?=[^\\s\\p{P}\\p{S}])'
  + '|[\\s](~~)(?!~)(?=[\\p{P}\\p{S}])'
  + '|(?!~)[\\p{P}\\p{S}](~~)(?!~)(?=[\\p{P}\\p{S}])'
  + '|[^\\s\\p{P}\\p{S}](~~)(?!~)(?=[^\\s\\p{P}\\p{S}])',
  'gu',
)

// Separates adjacent runs of `~` and `` ` `` so marked's `inline.gfm.text`
// (`^([`~]+|[^`~])...`) never swallows an opening backtick after an unmatched `~`
// (e.g. `(`02:22:52Z`~`02:23:09Z` 실측)`) or `~~` after an unmatched `` ` ``.
const TILDE_BACKTICK_BOUNDARY_RE = /^(?:~+(?=`)|`+(?=~))/

const ASCII_WORD_OR_ESC_RE = /[A-Za-z0-9_\\]/
const MATH_AFTER_DISALLOWED_RE = /[A-Za-z0-9_{]/
const PLAIN_CURRENCY_RE = /^\d+(?:[.,]\d+)?$/

function firstCodePointUtf16Length(value: string): number {
  const cp = value.codePointAt(0)
  if (cp === undefined) return 0
  return cp > 0xffff ? 2 : 1
}

/**
 * Replaces valid inline `$...$` math spans with same-length `[aaa...]` placeholders
 * inside marked's `emStrongMask` buffer so `*` inside math (`**$a * b$**을`) never
 * disrupts surrounding emphasis matching. Mirrors `inlineMathExtension` boundaries.
 */
function maskInlineMath(src: string): string {
  if (!src.includes('$')) return src
  let out = ''
  let cursor = 0
  let i = 0
  while (i < src.length) {
    if (src[i] !== '$') {
      i += 1
      continue
    }
    if (src[i + 1] === '$') {
      i += 2
      continue
    }
    const before = i > 0 ? src[i - 1]! : ''
    const next = src[i + 1] ?? ''
    if ((before && ASCII_WORD_OR_ESC_RE.test(before)) || !next || /\s/.test(next)) {
      i += 1
      continue
    }
    let j = i + 1
    let closedAt = -1
    while (j < src.length) {
      const ch = src[j]!
      if (ch === '\n') break
      if (ch === '\\') {
        j += 2
        continue
      }
      if (ch === '$') {
        const prev = src[j - 1]!
        const after = src[j + 1] ?? ''
        if (!/\s/.test(prev) && !MATH_AFTER_DISALLOWED_RE.test(after)) {
          const inner = src.slice(i + 1, j).trim()
          if (inner && !PLAIN_CURRENCY_RE.test(inner)) {
            closedAt = j
          }
        }
        break
      }
      j += 1
    }
    if (closedAt !== -1) {
      out += src.slice(cursor, i)
      out += `[${'a'.repeat(closedAt - i - 1)}]`
      cursor = closedAt + 1
      i = cursor
    } else {
      i += 1
    }
  }
  return cursor === 0 ? src : out + src.slice(cursor)
}

/**
 * Shared `MarkedExtension` fixing Korean/CJK Markdown rendering defects across
 * all HTML-rendering `Marked` instances:
 * 1. Disables single-tilde `~...~` strikethrough (preserves ranges like `02:22Z~02:23Z`
 *    and `10~20개`) while keeping double-tilde `~~...~~` with CJK right-flanking.
 * 2. Prevents `inline.gfm.text` from merging unmatched `~` with an immediately
 *    following `` ` `` (preserves `` `02:22:52Z`~`02:23:09Z` ``).
 * 3. Enables CJK-friendly `*` emphasis flanking so `**`code`**을`, `**(테스트)**을`,
 *    `**100%**를`, and `앞**`code`**뒤` render cleanly while leaving `_`, URLs,
 *    escaped `\*`, code spans, and ASCII `a**(b)**c` strictly CommonMark-compliant.
 */
export const cjkMarkdownExtension: MarkedExtension = {
  tokenizer: {
    del(src: string, maskedSrc: string, prevChar = ''): Tokens.Del | undefined {
      if (!src.startsWith('~~') || src.startsWith('~~~')) return undefined
      const match = this.rules.inline.delLDelim.exec(src)
      if (!match) return undefined
      const isPunctAfter = Boolean(match[1])
      if (isPunctAfter && prevChar && !this.rules.inline.punctuation.exec(prevChar) && !CJK_RE.test(prevChar)) {
        return undefined
      }
      const lLength = 2
      let open = lLength
      DEL_R_DELIM_DOUBLE_CJK.lastIndex = 0
      const slice = maskedSrc.slice(-1 * src.length + lLength)
      let rMatch: RegExpExecArray | null
      while ((rMatch = DEL_R_DELIM_DOUBLE_CJK.exec(slice)) !== null) {
        const delim = rMatch[1] || rMatch[2] || rMatch[3] || rMatch[4] || rMatch[5] || rMatch[6]
        if (!delim) continue
        const rLength = delim.length
        if (rLength !== lLength) continue
        if (rMatch[3] || rMatch[4]) {
          open += rLength
          continue
        }
        open -= rLength
        if (open > 0) continue
        const leadLen = firstCodePointUtf16Length(rMatch[0])
        const raw = src.slice(0, lLength + rMatch.index + leadLen + rLength)
        const text = raw.slice(lLength, -lLength)
        return {
          type: 'del',
          raw,
          text,
          tokens: this.lexer.inlineTokens(text),
        }
      }
      return undefined
    },

    emStrong(src: string, maskedSrc: string, prevChar = ''): Tokens.Em | Tokens.Strong | false | undefined {
      if (src[0] !== '*') return false
      const match = this.rules.inline.emStrongLDelim.exec(src)
      if (!match || (!match[1] && !match[2])) return undefined
      const lLength = [...match[0]].length - 1
      const isPunctAfter = Boolean(match[1])
      if (
        isPunctAfter
        && prevChar
        && !this.rules.inline.punctuation.exec(prevChar)
        && !(lLength >= 2 && CJK_RE.test(prevChar))
      ) {
        return undefined
      }
      let open = lLength
      let other = 0
      EM_STRONG_R_DELIM_AST_CJK.lastIndex = 0
      const slice = maskedSrc.slice(-1 * src.length + lLength)
      let rMatch: RegExpExecArray | null
      while ((rMatch = EM_STRONG_R_DELIM_AST_CJK.exec(slice)) !== null) {
        const delim = rMatch[1] || rMatch[2] || rMatch[3] || rMatch[4] || rMatch[5] || rMatch[6]
        if (!delim) continue
        const rLength = delim.length
        if (rMatch[3] || rMatch[4]) {
          open += rLength
          continue
        }
        if ((rMatch[5] || rMatch[6]) && lLength % 3 && !((lLength + rLength) % 3)) {
          other += rLength
          continue
        }
        open -= rLength
        if (open > 0) continue
        const take = Math.min(rLength, rLength + open + other)
        const leadLen = firstCodePointUtf16Length(rMatch[0])
        const raw = src.slice(0, lLength + rMatch.index + leadLen + take)
        if (Math.min(lLength, take) % 2) {
          const text = raw.slice(1, -1)
          return {
            type: 'em',
            raw,
            text,
            tokens: this.lexer.inlineTokens(text),
          }
        }
        const text = raw.slice(2, -2)
        return {
          type: 'strong',
          raw,
          text,
          tokens: this.lexer.inlineTokens(text),
        }
      }
      return undefined
    },

    inlineText(src: string): Tokens.Text | false {
      const boundary = TILDE_BACKTICK_BOUNDARY_RE.exec(src)
      if (!boundary) return false
      const run = boundary[0]
      return {
        type: 'text',
        raw: run,
        text: run,
        escaped: this.lexer.state.inRawBlock,
      }
    },
  },
}

/**
 * Companion hook for `Marked` instances that also register `inlineMathExtension`.
 */
export const inlineMathMaskHook: MarkedExtension = {
  hooks: {
    emStrongMask: maskInlineMath,
  },
}
