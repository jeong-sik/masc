// Which words a specimen sets. They are those of the foundation: its line about
// itself, and the reasons of its decisions. A size where no reason fits says how
// large it is, as founders set the name of a size in that size.
import type { Span } from '../src/expression.ts'

const HANGUL = /[\u3131-\u318e\uac00-\ud7a3]/
export const isHangul = (text: string): boolean => HANGUL.test(text)

// -- How wide words are. Without a font this is a guess on the wide side: a
// syllable of Hangul fills its em, and Latin letters come to more than half. --

const WIDE = /[\u1100-\u11ff\u2e80-\u9fff\uac00-\ud7ff\uf900-\ufaff\uff00-\uff60]/, SLIM = /[\s.,:;'|!()ijl]/, BROAD = /[A-Z0-9@%&mw]/
export const ems = (text: string): number => [...text].reduce((n, c) => n + (WIDE.test(c) ? 1 : SLIM.test(c) ? 0.34 : BROAD.test(c) ? 0.7 : 0.58), 0)

/** In how many lines it stands in a room of so many em, or Infinity where one of its words is wider than that. */
export function linesOf(text: string, room: number): number {
  const SPACE = 0.34
  let lines = 1, at = 0
  for (const word of text.split(/\s+/)) {
    const wide = ems(word)
    if (wide > room) return Infinity
    if (at && at + SPACE + wide > room) { lines++; at = wide } else at += (at ? SPACE : 0) + wide
  }
  return lines
}

/** The room that words of a size have on the narrowest screen and on the widest, in px. */
export interface Room { readonly narrow: number; readonly wide: number }
export const linesAt = (text: string, { narrow, wide }: Span, room: Room): number => Math.max(linesOf(text, room.narrow / narrow), linesOf(text, room.wide / wide))

// -- The line about the foundation, as a title and what follows it. --

export interface Said { readonly title: string; readonly rest: string | undefined }
const STOP = /[.:;,](?=\s|$)/

/** The first clause is the title. In Korean what a clause is about stands at its end, so of one that is too long the last words are taken. */
export function saidOf(about: string, size: Span, room: Room): Said {
  const MOST = 3, at = about.search(STOP), first = (at < 0 ? about : about.slice(0, at)).trim(), rest = at < 0 ? '' : about.slice(at + 1).trim()
  if (linesAt(first, size, room) <= MOST) return { title: first, rest: rest || undefined }
  const clauses = about.split(/[.:;,](?:\s+|$)/).filter(Boolean)
  for (const clause of clauses) {
    const words = clause.split(/\s+/), found = words.map((_, i) => words.slice(i).join(' ')).find(tail => linesAt(tail, size, room) < MOST)
    if (found !== undefined) return { title: found, rest: about }
  }
  return { title: first.split(/\s+/).at(-1) ?? first, rest: about }
}

// -- Numbers in words. --

const ONES = ['', '하나', '둘', '셋', '넷', '다섯', '여섯', '일곱', '여덟', '아홉'], TENS = ['', '열', '스물', '서른', '마흔', '쉰', '예순', '일흔', '여든', '아흔']
const DIGITS = ['', '', '이', '삼', '사', '오', '육', '칠', '팔', '구']
const THOUSAND = 1000
/** 340 is 삼백마흔. None for what is not a whole number below a thousand. */
export function inKorean(n: number): string | undefined {
  if (!Number.isInteger(n) || n < 1 || n >= THOUSAND) return undefined
  const hundreds = Math.floor(n / 100), tens = Math.floor((n % 100) / 10)
  return `${hundreds ? `${DIGITS[hundreds]}백` : ''}${TENS[tens]}${ONES[n % 10]}`
}

/** How large a size is, in words where the page is Korean: 마흔여섯에서 쉰여섯. None for a size that is no whole number. */
export function sizeInWords({ narrow, wide }: Span, lang: string): string | undefined {
  const korean = lang.startsWith('ko'), [from, to] = [narrow, wide].map(n => (korean ? inKorean(n) : Number.isInteger(n) ? String(n) : undefined))
  if (from === undefined || to === undefined) return undefined
  return narrow === wide ? from : korean ? `${from}에서 ${to}` : `${from} to ${to}`
}
