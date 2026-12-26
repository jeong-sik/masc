// The words of a page, line by line as they were set. Runs inside the page.
import type { Inside, Rect } from './inside.ts'

export interface Line {
  /** Page coordinates in CSS pixels. */
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  readonly block: number
  /** The place of its block. */
  readonly at: string
  readonly chars: number
  readonly text: string
  /** As it is drawn: a drawing that is shown at half its size halves its letters. */
  readonly size: number
  readonly weight: number
  readonly family: string
  /** Letter spacing in em. */
  readonly track: number
  readonly upper: boolean
  /** The box of its letters alone. The box of the line is taller and can be wider. */
  readonly ink: { readonly x: number; readonly y: number; readonly w: number; readonly h: number }
  /** Points that its letters cover, where they can be seen. None where the line cannot be set again. */
  readonly points: readonly Point[]
  /** The same, where letters of another line stand so near that a picture does not tell whose they are. */
  readonly mixed: readonly Point[]
  /** Points beside its letters, clear of all of them. */
  readonly blanks: readonly Point[]
  /** How much its letters cover, in square px, where they can be seen. */
  readonly area: number
  /** The colour of its letters as it is written, and how much of it shows, from 0 to 1. */
  readonly colour: string
  readonly strength: number
  /** Its letters are cut out of a gradient or a picture, so they have no one colour. */
  readonly filled: boolean
  /** Part of a picture of something, such as a drawn card or screen. */
  readonly drawn: boolean
  /** The line ends inside a Hangul word. */
  readonly cut: boolean
  /** How far it runs past where anything can be seen, in px: under the side of a box that cannot be scrolled, or off such a page. */
  readonly lost: number
  /** How much of it shows before anything is scrolled, from 0 to 1. */
  readonly within: number
  /** The box that it stands in, where it sticks out of one, and how far in px. */
  readonly out: { readonly box: string; readonly by: number } | null
}
export type Point = readonly [number, number]
/** What is known of a line once it is set again. */
export type Again = 'points' | 'mixed' | 'blanks' | 'area'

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

/** How a line was set, so that it can be set again on a canvas: `place` takes a letter from the start of its baseline to the page. */
export interface Setting { readonly words: string; readonly font: string; readonly spacing: string; readonly gap: string; readonly place: readonly [number, number, number, number, number, number] }

export interface Words {
  readonly lines: readonly Omit<Line, Again>[]
  /** One for each line; undefined where it runs downwards, along a path or in another way that a canvas cannot set. */
  readonly settings: readonly (Setting | undefined)[]
  /** Where the letters of each line should be seen: in its box, and before anything is scrolled. */
  readonly windows: readonly Rect[]
  readonly blocks: readonly Block[]
  readonly families: readonly { readonly family: string; readonly marks: readonly string[] }[]
  /** There are more lines than are read. */
  readonly more: boolean
}

export function readWords({ root, tenth, paint, hex, style, shown, hidden, opacity, under, viewIn, placeOf }: Inside): Words {
  const HANGUL = /[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]/
  const MOST_LINES = 6000, NARROWER = 0.5, TURNED = 0.1
  const cell = document.createElement('canvas').getContext('2d')!

  // -- How letters are turned and stretched on the way to the screen, by everything around them. --
  type Turn = readonly [number, number, number, number]
  const turns = new Map<Element, Turn>()
  const turnOf = (e: Element | null): Turn => {
    if (!e || e === root) return [1, 0, 0, 1]
    let is = turns.get(e)
    if (!is) {
      const inDrawing = e instanceof SVGGraphicsElement && e.ownerSVGElement ? e.getScreenCTM() : null
      if (inDrawing) is = [inDrawing.a, inDrawing.b, inDrawing.c, inDrawing.d]
      else {
        const { rotate, scale, transform } = style(e), above = turnOf(e.parentElement)
        const own = new DOMMatrix([rotate === 'none' ? '' : `rotate(${rotate})`, scale === 'none' ? '' : `scale(${scale.replace(' ', ',')})`, transform === 'none' ? '' : transform].join(' ').trim())
        const [a, b, c, d] = above
        is = [a * own.a + c * own.b, b * own.a + d * own.b, a * own.c + c * own.d, b * own.c + d * own.d]
      }
      turns.set(e, is)
    }
    return is
  }
  const zoomOf = (e: Element) => (e instanceof SVGElement ? 1 : (e as Element & { currentCSSZoom?: number }).currentCSSZoom ?? 1)

  // Where the letters of a line lie, asked of the font that draws them.
  interface Laid { readonly ink: Line['ink']; readonly setting: Setting | undefined }
  const layOf = (e: Element, s: CSSStyleDeclaration, text: string, q: { left: number; right: number; top: number; bottom: number }): Laid => {
    const whole = { ink: { x: tenth(q.left + scrollX), y: tenth(q.top + scrollY), w: tenth(q.right - q.left), h: tenth(q.bottom - q.top) }, setting: undefined }
    if (s.writingMode !== 'horizontal-tb' || e.closest('textPath')) return whole
    const words = s.textTransform === 'uppercase' ? text.toUpperCase() : text
    const font = `${s.fontStyle} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`, spacing = s.letterSpacing === 'normal' ? '0px' : s.letterSpacing
    cell.font = font; cell.letterSpacing = spacing
    const [a, b, c, d] = turnOf(e).map(v => v * zoomOf(e)) as [number, number, number, number], lying = Math.abs(a) >= Math.abs(b), w = q.right - q.left, h = q.bottom - q.top
    // A justified line is as wide as its block because of the spaces between its words.
    const spaces = words.split(/\s/).length - 1, given = s.wordSpacing === 'normal' ? 0 : parseFloat(s.wordSpacing), plain = cell.measureText(words)
    const gap = `${s.textAlign === 'justify' && spaces && lying ? Math.max(given, (w / Math.abs(a) - plain.width) / spaces) : given}px`
    cell.wordSpacing = gap
    const m = cell.measureText(words), up = m.fontBoundingBoxAscent, tall = up + m.fontBoundingBoxDescent
    cell.wordSpacing = '0px'
    // The page sets some lines narrower or wider than a canvas does. The longer side of the box tells by how much.
    const fit = lying ? (w - Math.abs(c) * tall) / (Math.abs(a) * m.width) : (h - Math.abs(d) * tall) / (Math.abs(b) * m.width)
    const off = lying ? Math.abs(b) * m.width * fit + Math.abs(d) * tall - h : Math.abs(a) * m.width * fit + Math.abs(c) * tall - w
    if (!(fit > NARROWER && fit < 1 / NARROWER) || Math.abs(off) > tall * Math.hypot(c, d) * TURNED + 1) return whole
    // The middle of the box is the middle of the line, however it is turned.
    const lead = [a * fit, b * fit] as const, below = tall / 2 - up
    const x = (q.left + q.right) / 2 + scrollX - lead[0] * m.width / 2 - c * below, y = (q.top + q.bottom) / 2 + scrollY - lead[1] * m.width / 2 - d * below
    const corners = [-m.actualBoundingBoxLeft, m.actualBoundingBoxRight].flatMap(u => [-m.actualBoundingBoxAscent, m.actualBoundingBoxDescent].map(v => [x + lead[0] * u + c * v, y + lead[1] * u + d * v] as const))
    const xs = corners.map(p => p[0]), ys = corners.map(p => p[1]), left = Math.min(...xs), top = Math.min(...ys)
    return {
      ink: { x: tenth(left), y: tenth(top), w: tenth(Math.max(...xs) - left), h: tenth(Math.max(...ys) - top) },
      setting: { words, font, spacing, gap, place: [lead[0], lead[1], c, d, x, y] },
    }
  }
  const inkOf = (e: Element, s: CSSStyleDeclaration) => {
    if (!(e instanceof SVGElement)) return paint(s.webkitTextFillColor || s.color)
    const [colour, share] = s.fill === 'none' ? [s.stroke, s.strokeOpacity] : [s.fill, s.fillOpacity]
    // A gradient has no one colour to read.
    const [r, g, b, a] = colour.startsWith('url(') || colour === 'none' ? [0, 0, 0, 0] as const : paint(colour)
    return [r, g, b, a * Number(share)] as const
  }
  const isFilled = (e: Element): boolean => {
    if (e instanceof SVGElement) return style(e).fill.startsWith('url(')
    return style(e).webkitBackgroundClip.includes('text') || (!!e.parentElement && isFilled(e.parentElement))
  }

  /** The nearest box around the words whose sides can be seen, as long as nothing between them was placed freely. */
  const frames = new Map<Element, Element | null>()
  const frameOf = (e: Element): Element | null => {
    let is = frames.get(e)
    if (is === undefined) {
      const s = style(e), fill = paint(s.backgroundColor), around = under(e.parentElement)
      const sides = (['Top', 'Right', 'Bottom', 'Left'] as const).filter(k => s[`border${k}Style`] !== 'none' && parseFloat(s[`border${k}Width`]) > 0 && paint(s[`border${k}Color`])[3] > 0.05).length
      const seen = !s.display.startsWith('inline') || s.display.includes('-') ? sides >= 3 || (fill[3] > 0.05 && (!around || hex(around) !== hex(fill))) : false
      is = e === document.body || !e.parentElement || e instanceof SVGElement || /auto|scroll|hidden|clip/.test(s.overflowX + s.overflowY) ? null
        : seen ? e : s.position === 'absolute' || s.position === 'fixed' || s.transform !== 'none' ? null : frameOf(e.parentElement)
      frames.set(e, is)
    }
    return is
  }

  // -- Text, line by line as it was set. --
  interface Row { x: number; right: number; y: number; h: number; chars: number; wrapped: boolean }
  const lines: Omit<Line, Again>[] = [], settings: (Setting | undefined)[] = [], windows: Rect[] = [], blockOf = new Map<Element, { index: number; rows: Row[]; size: number; chars: number }>()
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
  const range = document.createRange()
  let broken = false, node = walker.nextNode()
  const families = new Map<string, { plain?: Element; hangul?: Element }>()
  for (; node && lines.length < MOST_LINES; node = walker.nextNode()) {
    if (!(node instanceof Text)) { broken ||= node.nodeName === 'BR'; continue }
    const text = node.data, e = node.parentElement
    if (!e || !text.trim() || e.closest('script,style,noscript,template,title,desc') || !shown(e) || hidden(e)) continue
    const s = style(e)
    let host: Element = e
    while (host.parentElement && host !== document.body && style(host).display.startsWith('inline') && !style(host).display.includes('block')) host = host.parentElement
    // `at` is where the last letter begins.
    const runs: { left: number; right: number; top: number; bottom: number; from: number; to: number; at: number }[] = []
    const from = text.search(/\S/), to = text.trimEnd().length
    range.setStart(node, from); range.setEnd(node, to)
    const single = range.getClientRects().length === 1
    if (single) {
      const q = range.getBoundingClientRect()
      if (q.width > 0) runs.push({ left: q.left, right: q.right, top: q.top, bottom: q.bottom, from, to, at: q.left })
    } else for (let i = 0; i < text.length; i++) {
      if (/\s/.test(text[i]!)) continue
      range.setStart(node, i); range.setEnd(node, i + 1)
      const q = range.getClientRects()[0]
      if (!q || q.width === 0) continue
      const last = runs.at(-1)
      // A line goes on to the right of its last letter. The height alone does not tell: lines that are set too tight are nearly as high.
      if (last && Math.abs(last.bottom - q.bottom) < q.height / 2 && q.left >= last.at - 1) {
        last.right = Math.max(last.right, q.right); last.top = Math.min(last.top, q.top); last.bottom = Math.max(last.bottom, q.bottom); last.to = i + 1; last.at = q.left
      } else runs.push({ left: q.left, right: q.right, top: q.top, bottom: q.bottom, from: i, to: i + 1, at: q.left })
    }
    if (!runs.length) continue
    const [a, b, c, d] = turnOf(e), written = parseFloat(s.fontSize), size = Math.round(written * zoomOf(e) * Math.sqrt(Math.abs(a * d - b * c)) * 100) / 100
    const family = s.fontFamily.split(',')[0]!.replace(/["']/g, '').trim(), first = families.get(family) ?? {}
    if (HANGUL.test(text)) first.hangul ??= e
    if (/[A-Za-z0-9]/.test(text) || !HANGUL.test(text)) first.plain ??= e
    families.set(family, first)
    const ink = inkOf(e, s), { shut, open } = viewIn(e), frame = frameOf(e), sides = frame?.getBoundingClientRect()
    let block = blockOf.get(host)
    if (!block) { block = { index: blockOf.size, rows: [], size, chars: 0 }; blockOf.set(host, block) }
    const drawn = !!e.closest('[role="img"]:not(svg), [aria-hidden="true"]'), at = placeOf(host), filled = ink[3] < 1 && isFilled(e)
    runs.forEach((q, k) => {
      const before = runs[k - 1], after = runs[k + 1], words = text.slice(q.from, q.to)
      const h = q.bottom - q.top, { ink: letters, setting } = layOf(e, s, words, q)
      const right = letters.x + letters.w, left = letters.x, top = letters.y, bottom = top + letters.h
      const seenWide = Math.min(right, open.right) - Math.max(left, open.left), seenHigh = Math.min(bottom, open.bottom) - Math.max(top, open.top)
      const past = sides ? Math.max(right - scrollX - sides.right, sides.left - left + scrollX, (bottom - scrollY - sides.bottom), (sides.top - top + scrollY)) : 0
      settings.push(setting)
      windows.push(!sides ? open : {
        left: Math.max(open.left, sides.left + scrollX), right: Math.min(open.right, sides.right + scrollX),
        top: Math.max(open.top, sides.top + scrollY), bottom: Math.min(open.bottom, sides.bottom + scrollY),
      })
      lines.push({
        x: tenth(q.left + scrollX), y: tenth(q.top + scrollY), w: tenth(q.right - q.left), h: tenth(h), block: block.index, at,
        chars: words.replace(/\s+/g, ' ').length, text: words.replace(/\s+/g, ' ').slice(0, 48), size, weight: Number(s.fontWeight), family,
        track: s.letterSpacing === 'normal' ? 0 : Math.round((parseFloat(s.letterSpacing) / written) * 1000) / 1000,
        upper: s.textTransform === 'uppercase', colour: hex(ink), strength: Math.round(ink[3] * opacity(e) * 1000) / 1000, ink: letters,
        filled, drawn,
        // A line that ends goes on below and to the left. A large first letter does not, and neither do letters stacked one by one.
        cut: !!after && after.from === q.to && after.left < q.right - 1 && after.to - q.from > 2 && HANGUL.test(text[q.to - 1] ?? '') && HANGUL.test(text[after.from] ?? ''),
        lost: tenth(Math.max(0, right - shut.right, shut.left - left, bottom - shut.bottom, shut.top - top)),
        within: seenWide > 0 && seenHigh > 0 ? Math.round((seenWide * seenHigh) / Math.max(1, letters.w * letters.h) * 100) / 100 : 0,
        out: frame && past > 0 ? { box: placeOf(frame), by: tenth(past) } : null,
      })
      // A raised figure or a smaller word belongs to the row it overlaps, and the next line of a text never to an earlier one.
      const y = q.top + scrollY
      const row = before && q.top > before.top + 1 ? undefined : block.rows.find(o => Math.min(o.y + o.h, y + h) - Math.max(o.y, y) > Math.min(o.h, h) * 0.4)
      if (row) { row.x = Math.min(row.x, q.left); row.right = Math.max(row.right, q.right); row.chars += words.length; row.h = Math.max(row.h, h) }
      else block.rows.push({ x: q.left, right: q.right, y, h, chars: words.length, wrapped: !(before ? /^pre/.test(s.whiteSpace) && text.slice(before.to, q.from).includes('\n') : broken) })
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
  // The marks of an earlier frame can lie on other elements.
  for (const e of document.querySelectorAll('[data-eyes]')) e.removeAttribute('data-eyes')
  let marks = 0
  const mark = (e: Element): string => { const has = e.getAttribute('data-eyes'); if (has) return has; const now = `f${marks++}`; e.setAttribute('data-eyes', now); return now }
  return { lines, settings, windows, blocks, more: !!node, families: [...families].map(([family, { plain, hangul }]) => ({ family, marks: [...new Set([plain, hangul].flatMap(e => (e ? [mark(e)] : [])))] })) }
}
