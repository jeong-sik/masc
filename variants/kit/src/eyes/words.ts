// The words of a page, line by line as they were set. Runs inside the page.
import { type Broken, breaks } from './breaks.ts'
import type { Inside, Rect } from './inside.ts'
import { type Laid, setting, type Setting, type Tint } from './setting.ts'

/** Words in one colour and one size: a line of a text, or what stands in a field. */
export interface Writing {
  /** The place that a fault names: that of the block, or of the field. */
  readonly at: string
  /** That of the element that holds the words. */
  readonly by: string
  readonly chars: number
  readonly text: string
  /** As it is drawn: a drawing that is shown at half its size halves its letters. */
  readonly size: number
  readonly weight: number
  /** The box of the letters alone, in page coordinates in CSS pixels. The box of a line is taller and can be wider. */
  readonly ink: { readonly x: number; readonly y: number; readonly w: number; readonly h: number }
  /** The part of it where they can be seen: in the box that they stand in, and before anything is scrolled. */
  readonly view: Writing['ink']
  /** Points that the letters cover, where they can be seen. None where they cannot be set again. */
  readonly points: readonly Point[]
  /** The same, where letters of another line stand so near that a picture does not tell whose they are. */
  readonly mixed: readonly Point[]
  /** Points beside the letters, clear of all of them. */
  readonly blanks: readonly Point[]
  /** How much the letters cover, in square px, where they can be seen. */
  readonly area: number
  /** Letters of a line that cannot be set again may stand here too. */
  readonly crossed: boolean
  /** The colour of the letters as it is written. */
  readonly colour: string
  /** What they are drawn in: their fill, and their outline where they have one. */
  readonly tints: readonly [Tint, ...Tint[]]
  /** They cast a shadow. */
  readonly cast: boolean
  /** Part of a picture of something, such as a drawn card or screen. */
  readonly drawn: boolean
  /** Part of a control that cannot be used. */
  readonly idle: boolean
  /** Something that stays on the screen lies over it, until the page is scrolled. */
  readonly behind: boolean
  /** It never stops moving, so the place where it stands says nothing. */
  readonly rolls: boolean
  /** How much of it shows before anything is scrolled, from 0 to 1. */
  readonly within: number
}
export interface Line extends Writing {
  /** In page coordinates in CSS pixels. */
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  readonly block: number
  /** The row of its block that it stands in, counted from 0. */
  readonly row: number
  readonly family: string
  /** Letter spacing in em. */
  readonly track: number
  readonly upper: boolean
  /** Its letters are cut out of a gradient or a picture, so they have no one colour. */
  readonly filled: boolean
  /** The word that goes on in the next line. */
  readonly cut: Broken | null
  /** How far it runs past where anything can be seen, in px: under the side of a box that cannot be scrolled, or off such a page. */
  readonly lost: number
  /** The box that it stands in, where it sticks out of one, and how far in px. */
  readonly out: { readonly box: string; readonly by: number } | null
  /** Where the room for it ends on the right, for each room that it runs out of, the nearest first. Nobody sees such an end unless the page shows it elsewhere. */
  readonly past: readonly number[]
  /** What lies between two of its words, in px. */
  readonly space: number
  /** Its author takes it back, in `s` or `del`, so a line through it is meant. */
  readonly withdrawn: boolean
  readonly digits: Laid['digits']
}
export type Point = readonly [number, number]
/** What is known of a line once it is set again. */
export type Again = 'points' | 'mixed' | 'blanks' | 'area' | 'crossed'

export interface Block {
  readonly at: string
  readonly tag: string
  readonly rows: readonly { readonly x: number; readonly right: number; readonly y: number; readonly h: number; readonly chars: number }[]
  readonly size: number
  readonly lead: number | null
  readonly align: string
  readonly hangul: boolean
  readonly vertical: boolean
  /** Its last line came of the width, and was not broken off by hand. */
  readonly wrapped: boolean
  /** The widest space between two words of a justified block, in em. */
  readonly loose: number | null
}

export interface Words {
  readonly lines: readonly Omit<Line, Again>[]
  /** One for each line; undefined where it runs downwards, along a path or in another way that a canvas cannot set. */
  readonly settings: readonly (Setting | undefined)[]
  /** Where the letters of each line can be seen at all before anything is scrolled. */
  readonly windows: readonly Rect[]
  readonly blocks: readonly Block[]
  /** There are more lines than are read. */
  readonly more: boolean
}

export function readWords(tools: Inside): Words {
  const { tenth, paint, hex, style, shown, hidden, isDrawn, isIdle, isKept, under, onPage, areaOf, both, extent, screen, viewIn, isBehind, placeOf } = tools
  const { sizeOf, layOf, inkOf, through, isFilled } = setting(tools), brokenAt = breaks(tools)
  const HANGUL = /[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]/
  const MOST_LINES = 6000
  const ROOM = 0.1        // In em: where only the box of the letters is known, they can end so much before it does.
  const FAR = /^-\d{3,}(\.\d+)?px|^[1-9]\d{2,}(\.\d+)?%/   // Words that a picture stands for are moved out of its box by their indent.

  /** The nearest box around the words whose sides can be seen, as long as nothing between them was placed freely. */
  const frames = new Map<Element, Element | null>()
  const frameOf = (e: Element): Element | null => {
    let is = frames.get(e)
    if (is === undefined) {
      const s = style(e), fill = paint(s.backgroundColor), around = under(e.parentElement)
      const sides = (['Top', 'Right', 'Bottom', 'Left'] as const).filter(k => s[`border${k}Style`] !== 'none' && parseFloat(s[`border${k}Width`]) > 0 && paint(s[`border${k}Color`])[3] > 0.05).length
      const alike = !!around && hex(around) === hex(fill)
      const seen = !s.display.startsWith('inline') || s.display.includes('-') ? sides >= 3 || (fill[3] > 0.05 && !alike) : false
      // A title on the border of its box brings the ground along that hides the line behind it.
      const free = s.position === 'absolute' || s.position === 'fixed' || s.transform !== 'none' || (alike && fill[3] === 1)
      is = e === document.body || !e.parentElement || e instanceof SVGElement || /auto|scroll|hidden|clip/.test(s.overflowX + s.overflowY) ? null
        // The list of a select opens beside it.
        : seen ? e : free || e instanceof HTMLOptionElement ? null : frameOf(e.parentElement)
      frames.set(e, is)
    }
    return is
  }

  /** Where what is around the words ends the room for them, up to the next box with sides. Something that is placed freely, or pulled out of its place, keeps to nothing. */
  const roomsOf = (e: Element): number[] => {
    const ends: number[] = [], last = frameOf(e)
    for (let a: Element | null = e; a?.parentElement && !(a instanceof SVGElement); a = a.parentElement) {
      const s = style(a)
      if (a !== document.body && /auto|scroll|hidden|clip/.test(s.overflowX)) break
      if (!/^(inline|contents)/.test(s.display)) ends.push(a.getBoundingClientRect().right - parseFloat(s.borderRightWidth) - parseFloat(s.paddingRight))
      const isMoved = !!parseFloat(s.left) || Math.min(parseFloat(s.marginLeft), parseFloat(s.marginRight)) < 0 || [s.transform, s.translate, s.rotate, s.scale].some(by => by !== 'none')
      if (a === last || isMoved || /absolute|fixed/.test(s.position)) break
    }
    return ends
  }

  // -- Text, line by line as it was set. --
  interface Row { x: number; right: number; y: number; h: number; chars: number; wrapped: boolean }
  /** Of its last letter: where it begins, along the writing, and its lower side. */
  interface Run { left: number; right: number; top: number; bottom: number; from: number; to: number; at: number; low: number }
  /** Whether a letter goes on with a line. It stands beside the letter before it, as a line that is turned climbs or falls, and further
   *  on: lines that are set too tight are nearly as high. Between letters that are written from the right, numbers run the other way. */
  const goesOn = (last: Run, q: DOMRect, down: boolean, back: boolean) =>
    down ? Math.abs(last.left - q.left) < q.width / 2 && q.top >= last.at - 1 : Math.abs(last.low - q.bottom) < q.height / 2 && (back || q.left >= last.at - 1)
  const lines: Omit<Line, Again>[] = [], settings: (Setting | undefined)[] = [], windows: Rect[] = [], blockOf = new Map<Element, { index: number; rows: Row[]; size: number; chars: number }>()
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
  const range = document.createRange()
  let broken = false, node = walker.nextNode()
  const families = new Map<string, { plain?: Element; hangul?: Element }>()
  for (; node && lines.length < MOST_LINES; node = walker.nextNode()) {
    if (!(node instanceof Text)) { broken ||= node.nodeName === 'BR'; continue }
    const own = node, text = own.data, e = own.parentElement
    if (!e || !text.trim() || e.closest('script,style,noscript,template,title,desc') || isKept(e) || !shown(e) || hidden(e)) continue
    const s = style(e)
    if (FAR.test(s.textIndent)) continue
    let host: Element = e
    while (host.parentElement && host !== document.body && style(host).display.startsWith('inline') && !style(host).display.includes('block')) host = host.parentElement
    const runs: Run[] = [], down = s.writingMode.startsWith('vertical')
    const from = text.search(/\S/), to = text.trimEnd().length
    range.setStart(node, from); range.setEnd(node, to)
    const single = range.getClientRects().length === 1
    if (single) {
      const q = range.getBoundingClientRect()
      if (q.width > 0 && q.height > 0) runs.push({ left: q.left, right: q.right, top: q.top, bottom: q.bottom, from, to, at: 0, low: 0 })
    } else for (let i = 0; i < text.length; i++) {
      if (/\s/.test(text[i]!)) continue
      range.setStart(node, i); range.setEnd(node, i + 1)
      const q = range.getClientRects()[0]
      if (!q || q.width === 0 || q.height === 0) continue
      const last = runs.at(-1), at = down ? q.top : q.left, low = q.bottom
      if (last && goesOn(last, q, down, s.direction === 'rtl')) {
        last.left = Math.min(last.left, q.left); last.right = Math.max(last.right, q.right); last.top = Math.min(last.top, q.top); last.bottom = Math.max(last.bottom, q.bottom)
        last.to = i + 1; last.at = at; last.low = low
      } else runs.push({ left: q.left, right: q.right, top: q.top, bottom: q.bottom, from: i, to: i + 1, at, low })
    }
    if (!runs.length) continue
    const size = sizeOf(e, s), family = s.fontFamily.split(',')[0]!.replace(/["']/g, '').trim(), first = families.get(family) ?? {}
    if (HANGUL.test(text)) first.hangul ??= e
    if (/[A-Za-z0-9]/.test(text) || !HANGUL.test(text)) first.plain ??= e
    families.set(family, first)
    const { fill, outline } = inkOf(e), tints: Line['tints'] = outline ? [through(e, fill), through(e, outline)] : [through(e, fill)]
    const { shut, open: hole, rolls } = viewIn(e), open = both(hole, screen), frame = frameOf(e), sides = frame && onPage(frame.getBoundingClientRect())
    const rooms = down || rolls || s.direction === 'rtl' ? [] : roomsOf(e)
    let block = blockOf.get(host)
    if (!block) { block = { index: blockOf.size, rows: [], size, chars: 0 }; blockOf.set(host, block) }
    const drawn = isDrawn(e), idle = isIdle(e), at = placeOf(host), by = placeOf(e), filled = fill[3] < 1 && isFilled(e), withdrawn = !!e.closest('s, del, strike')
    runs.forEach((q, k) => {
      const before = runs[k - 1], after = runs[k + 1], words = text.slice(q.from, q.to), h = q.bottom - q.top, y = q.top + scrollY
      // A raised figure or a smaller word goes on with the last row, beside its end. The next line of a text does not, nor does the next of its columns.
      const last = (before ? Math.abs(q.top - before.top) > 1 : broken) ? undefined : block.rows.at(-1), LEVEL = 0.4, AFTER = 0.5
      const isBeside = !!last && (s.direction === 'rtl' ? q.right <= last.x + AFTER * size : q.left >= last.right - AFTER * size)
      if (last && isBeside && Math.min(last.y + last.h, y + h) - Math.max(last.y, y) > Math.min(last.h, h) * LEVEL) {
        last.x = Math.min(last.x, q.left); last.right = Math.max(last.right, q.right); last.chars += words.length; last.h = Math.max(last.h, h)
      } else block.rows.push({ x: q.left, right: q.right, y, h, chars: words.length, wrapped: !(before ? /^pre/.test(s.whiteSpace) && text.slice(before.to, q.from).includes('\n') : broken) })
      const { ink: letters, space, setting, digits } = layOf(e, s, words, q)
      const right = letters.x + letters.w, left = letters.x, top = letters.y, bottom = top + letters.h
      const seen = both({ left, top, right, bottom }, open), framed = sides ? both(seen, sides) : seen, view = extent(framed) ? framed : seen
      const past = sides ? Math.max(right - sides.right, sides.left - left, bottom - sides.bottom, sides.top - top) : 0
      settings.push(setting); windows.push(open)
      lines.push({
        x: tenth(q.left + scrollX), y: tenth(q.top + scrollY), w: tenth(q.right - q.left), h: tenth(h), block: block.index, row: block.rows.length - 1, at, by,
        chars: words.replace(/\s+/g, ' ').length, text: words.replace(/\s+/g, ' ').slice(0, 48), size, weight: Number(s.fontWeight), family,
        track: s.letterSpacing === 'normal' ? 0 : Math.round((parseFloat(s.letterSpacing) / parseFloat(s.fontSize)) * 1000) / 1000,
        upper: s.textTransform === 'uppercase', colour: hex(outline && !fill[3] ? outline : fill), tints, ink: letters,
        view: areaOf(view), filled, cast: s.textShadow !== 'none', drawn, idle, behind: isBehind(e, { left, top, right, bottom }), rolls,
        // A line that ends goes on below and back at the side where it began. What follows a large first letter does not.
        cut: after?.from === q.to && !down && !(e instanceof SVGElement) && after.top > q.top && (s.direction === 'rtl' ? after.right > q.left + 1 : after.left < q.right - 1)
          ? brokenAt(own, q.to, host) : null,
        lost: tenth(Math.max(0, Math.max(right - shut.right, shut.left - left, bottom - shut.bottom, shut.top - top) - (setting ? 0 : size * ROOM))),
        within: Math.round(extent(seen) / Math.max(1, letters.w * letters.h) * 100) / 100,
        out: frame && past > 0 ? { box: placeOf(frame), by: tenth(past) } : null, past: rooms.map(one => tenth(one + scrollX)).filter(one => right > one + 1), space, withdrawn, digits,
      })
      block.chars += words.length
    })
    broken = false
  }

  // The space between two words, where every line is stretched to one width.
  const stretched = (e: Element, size: number): number => {
    let widest = 0
    const texts = document.createTreeWalker(e, NodeFilter.SHOW_TEXT)
    for (let node = texts.nextNode() as Text | null; node; node = texts.nextNode() as Text | null) {
      for (const { index } of node.data.matchAll(/(?<=\S)\s(?=\S)/g)) {
        range.setStart(node, index); range.setEnd(node, index + 1)
        widest = Math.max(widest, range.getBoundingClientRect().width / size)
      }
    }
    return Math.round(widest * 100) / 100
  }
  const blocks = [...blockOf].map(([e, b]): Block => {
    const s = style(e)
    return {
      loose: s.textAlign === 'justify' && b.rows.length > 1 ? stretched(e, b.size) : null,
      at: placeOf(e), tag: e.tagName.toLowerCase(), size: b.size, align: s.textAlign, hangul: HANGUL.test(e.textContent ?? ''),
      lead: s.lineHeight === 'normal' ? null : Math.round((parseFloat(s.lineHeight) / parseFloat(s.fontSize)) * 100) / 100,
      vertical: s.writingMode !== 'horizontal-tb', wrapped: b.rows.length > 1 && !!b.rows.at(-1)?.wrapped,
      rows: b.rows.map(r => ({ x: tenth(r.x), right: tenth(r.right), y: tenth(r.y), h: tenth(r.h), chars: r.chars })),
    }
  })
  // These elements tell later which fonts drew the letters. The marks of an earlier frame can lie on others.
  for (const e of document.querySelectorAll('[data-eyes]')) e.removeAttribute('data-eyes')
  const drawn = [...new Set([...families.values()].flatMap(({ plain, hangul }) => [plain, hangul]))]
  drawn.forEach((e, i) => e?.setAttribute('data-eyes', `f${i}`))
  return { lines, settings, windows, blocks, more: !!node }
}
