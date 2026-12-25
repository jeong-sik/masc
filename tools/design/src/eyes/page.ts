// What a drawing turned out to be, read from the laid-out page. The function
// runs inside the page, so it holds everything it uses. Scripts of the drawing
// are off there, and so are timers: it only reads.

export interface Line {
  /** Page coordinates in CSS pixels. */
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  readonly block: number
  readonly chars: number
  readonly text: string
  readonly size: number
  readonly weight: number
  readonly family: string
  /** Letter spacing in em. */
  readonly track: number
  readonly upper: boolean
  /** The box of its letters alone. The box of the line is taller and can be wider. */
  readonly ink: { readonly x: number; readonly y: number; readonly w: number; readonly h: number }
  /** The colour of its letters as it is written, and how much of it shows, from 0 to 1. */
  readonly colour: string
  readonly strength: number
  /** Part of a picture of something, such as a drawn card or screen. */
  readonly drawn: boolean
  /** The line ends inside a Hangul word. */
  readonly cut: boolean
  /** Its box hides part of it. */
  readonly clipped: boolean
}

/** Letters of two lines that run into each other. */
export interface Meeting {
  /** Places in the list of lines. The upper one begins higher. */
  readonly upper: number
  readonly lower: number
  /** How far the lower one would have to go down to clear the upper one, in px. */
  readonly deep: number
  /** Points that belong to the letters of one alone, to see whether both show. */
  readonly ofUpper: readonly Point[]
  readonly ofLower: readonly Point[]
}
export type Point = readonly [number, number]

/** What an author did against a rule, knowing it, and why. */
export interface Meant { readonly kinds: readonly string[]; readonly why: string }

export interface Block {
  readonly at: string
  readonly tag: string
  readonly rows: readonly { readonly x: number; readonly right: number; readonly y: number; readonly h: number; readonly chars: number }[]
  readonly size: number
  readonly lead: number | null
  readonly align: string
  readonly hangul: boolean
  readonly vertical: boolean
  /** The widest space between two words of a justified block, in em. */
  readonly loose: number | null
}

export interface Box {
  readonly at: string
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  readonly fill: string | null
  /** The plain colour around it, or null over a picture or gradient. */
  readonly on: string | null
  readonly gradient: boolean
  readonly border: readonly [number, number, number, number]
  readonly edge: string
  readonly radius: number
  readonly shadow: boolean
  readonly blur: boolean
  readonly chars: number
  /** It runs along with the words, as a marker pen does. */
  readonly inline: boolean
  /** How many framed boxes it sits in. */
  readonly depth: number
}

export interface Facts {
  readonly width: number
  readonly height: number
  /** How far the page runs past the right edge of the screen. */
  readonly spill: number
  readonly spilling: readonly string[]
  readonly page: string
  readonly lines: readonly Line[]
  readonly meetings: readonly Meeting[]
  /** By the place that a fault names. */
  readonly meant: Readonly<Record<string, Meant>>
  readonly blocks: readonly Block[]
  readonly boxes: readonly Box[]
  readonly rows: readonly { readonly at: string; readonly n: number; readonly framed: number; readonly w: number }[]
  readonly gaps: readonly number[]
  readonly controls: readonly { readonly at: string; readonly x: number; readonly y: number; readonly w: number; readonly h: number }[]
  readonly pictures: readonly { readonly at: string; readonly broken: boolean; readonly named: boolean }[]
  /** Boxes with more to the side than they show. */
  readonly sideways: readonly { readonly at: string; readonly by: number }[]
  readonly moves: readonly number[]
  readonly families: readonly { readonly family: string; readonly mark: string }[]
}

export function readPage(): Facts {
  const HANGUL = /[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]/
  const MOST_LINES = 6000, CLIPPED = 2
  const tenth = (n: number) => Math.round(n * 10) / 10
  const width = innerWidth

  // -- Colours, as the browser understands them. --
  const cell = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  type Paint = readonly [number, number, number, number]
  const read = new Map<string, Paint>()
  const paint = (css: string): Paint => {
    let known = read.get(css)
    if (!known) {
      cell.clearRect(0, 0, 1, 1); cell.fillStyle = '#000'; cell.fillStyle = css; cell.fillRect(0, 0, 1, 1)
      const [r = 0, g = 0, b = 0, a = 0] = cell.getImageData(0, 0, 1, 1).data
      known = [r, g, b, a / 255]
      read.set(css, known)
    }
    return known
  }
  const over = (top: Paint, under: Paint): Paint => {
    const a = top[3], one = (i: 0 | 1 | 2) => top[i] * a + under[i] * (1 - a)
    return [one(0), one(1), one(2), 1]
  }
  const hex = (c: Paint) => `#${[c[0], c[1], c[2]].map(v => Math.round(v).toString(16).padStart(2, '0')).join('')}`

  const styles = new Map<Element, CSSStyleDeclaration>()
  const style = (e: Element) => { let s = styles.get(e); if (!s) { s = getComputedStyle(e); styles.set(e, s) } return s }
  const shown = (e: Element) => e.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })
  // Text for screen readers alone sits in a box of a pixel or is clipped away.
  const unseen = new Map<Element, boolean>()
  const hidden = (e: Element | null): boolean => {
    if (!e || e === document.body) return false
    let is = unseen.get(e)
    if (is === undefined) {
      const s = style(e), r = e.getBoundingClientRect()
      is = (/hidden|clip/.test(s.overflowX + s.overflowY) && (r.width <= 2 || r.height <= 2)) || (s.position === 'absolute' && /^rect\((0|1)px[, ]+\1px/.test(s.clip)) ||
        /^inset\((50|100)%/.test(s.clipPath) || hidden(e.parentElement)
      unseen.set(e, is)
    }
    return is
  }

  // The canvas takes the colour of html, or else of body.
  const root = document.documentElement
  const canvas = [root, document.body].map(e => paint(style(e).backgroundColor)).find(c => c[3] > 0) ?? ([255, 255, 255, 1] as const)
  const ground = over(canvas, [255, 255, 255, 1])
  const under = (e: Element | null): Paint | null => {
    const stack: Paint[] = []
    for (let p = e; p; p = p.parentElement) {
      const s = style(p)
      if (s.backgroundImage !== 'none') return null
      const c = paint(s.backgroundColor)
      if (c[3] > 0) { stack.push(c); if (c[3] === 1) break }
      // A placed box can lie over something that is not its parent.
      if ((s.position === 'absolute' || s.position === 'fixed') && c[3] < 1) return null
    }
    return stack.reverse().reduce<Paint>((below, c) => over(c, below), ground)
  }

  const meant: Record<string, Meant> = {}
  const placeOf = (e: Element): string => {
    const at = nameOf(e), said = e.closest('[data-meant]')?.getAttribute('data-meant')?.match(/^([\w\s,]+):\s*(\S[^]*)$/)
    if (said) meant[at] = { kinds: said[1]!.split(/[\s,]+/).filter(Boolean), why: said[2]!.trim() }
    return at
  }
  const nameOf = (e: Element): string => {
    // A marked element is named by its mark, which reading and editing take.
    const marked = e.closest('[data-n]')
    if (marked) return `${marked.getAttribute('data-n')!}${marked === e ? '' : ` > ${e.localName}`}`
    const one = (x: Element) => {
      const id = x.id ? `#${x.id}` : '', cls = !id && x.classList[0] ? `.${x.classList[0]}` : ''
      const same = x.parentElement ? [...x.parentElement.children].filter(o => o.tagName === x.tagName && (cls ? o.classList[0] === x.classList[0] : true)) : []
      return `${x.tagName.toLowerCase()}${id || cls}${!id && same.length > 1 ? `:${same.indexOf(x) + 1}` : ''}`
    }
    const parts: string[] = []
    const DEEP = 3
    for (let x: Element | null = e; x && x !== document.body && parts.length < DEEP; x = x.parentElement) { parts.unshift(one(x)); if (x.id) break }
    return parts.join(' > ') || 'body'
  }

  const faint = new Map<Element, number>()
  const opacity = (e: Element | null): number => {
    if (!e) return 1
    let is = faint.get(e)
    if (is === undefined) { is = Number(style(e).opacity) * opacity(e.parentElement); faint.set(e, is) }
    return is
  }
  /** How a line was set, so that it can be set again on a canvas. Undefined where its box was turned or stretched. */
  interface Setting { readonly words: string; readonly font: string; readonly spacing: string; readonly x: number; readonly baseline: number }
  const set: (Setting | undefined)[] = []
  // Where the letters of a line lie, asked of the font that draws them.
  const inkOf = (s: CSSStyleDeclaration, text: string, q: { left: number; right: number; top: number; bottom: number }): { ink: Line['ink']; setting: Setting | undefined } => {
    const whole = { x: tenth(q.left + scrollX), y: tenth(q.top + scrollY), w: tenth(q.right - q.left), h: tenth(q.bottom - q.top) }
    if (s.writingMode !== 'horizontal-tb') return { ink: whole, setting: undefined }
    const words = s.textTransform === 'uppercase' ? text.toUpperCase() : text
    const font = `${s.fontStyle} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`, spacing = s.letterSpacing === 'normal' ? '0px' : s.letterSpacing
    cell.font = font; cell.letterSpacing = spacing
    const m = cell.measureText(words), tall = m.fontBoundingBoxAscent + m.fontBoundingBoxDescent, TURNED = 0.1
    if (Math.abs(q.bottom - q.top - tall) > tall * TURNED) return { ink: whole, setting: undefined }
    const baseline = q.top + m.fontBoundingBoxAscent, left = q.left - m.actualBoundingBoxLeft, right = q.left + m.actualBoundingBoxRight
    return {
      ink: { x: tenth(left + scrollX), y: tenth(baseline - m.actualBoundingBoxAscent + scrollY), w: tenth(right - left), h: tenth(m.actualBoundingBoxAscent + m.actualBoundingBoxDescent) },
      setting: { words, font, spacing, x: q.left + scrollX, baseline: baseline + scrollY },
    }
  }

  // -- Text, line by line as it was set. --
  interface Row { x: number; right: number; y: number; h: number; chars: number }
  const lines: Line[] = [], blockOf = new Map<Element, { index: number; rows: Row[]; size: number; chars: number }>()
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  const range = document.createRange()
  const families = new Map<string, Element>()
  for (let node = walker.nextNode() as Text | null; node && lines.length < MOST_LINES; node = walker.nextNode() as Text | null) {
    const text = node.data, e = node.parentElement
    if (!e || !text.trim() || e.closest('script,style,noscript,template,title') || !shown(e) || hidden(e)) continue
    const s = style(e)
    let host: Element = e
    while (host.parentElement && host !== document.body && style(host).display.startsWith('inline') && !style(host).display.includes('block')) host = host.parentElement
    const runs: { left: number; right: number; top: number; bottom: number; from: number; to: number }[] = []
    range.selectNodeContents(node)
    const single = range.getClientRects().length === 1
    if (single) {
      const q = range.getBoundingClientRect(), from = text.search(/\S/), to = text.trimEnd().length
      if (q.width > 0) runs.push({ left: q.left, right: q.right, top: q.top, bottom: q.bottom, from, to })
    } else for (let i = 0; i < text.length; i++) {
      if (/\s/.test(text[i]!)) continue
      range.setStart(node, i); range.setEnd(node, i + 1)
      const q = range.getClientRects()[0]
      if (!q || q.width === 0) continue
      const last = runs.at(-1)
      if (last && Math.abs(last.bottom - q.bottom) < q.height / 2 && q.left >= last.left - 1) {
        last.right = Math.max(last.right, q.right); last.top = Math.min(last.top, q.top); last.bottom = Math.max(last.bottom, q.bottom); last.to = i + 1
      } else runs.push({ left: q.left, right: q.right, top: q.top, bottom: q.bottom, from: i, to: i + 1 })
    }
    if (!runs.length) continue
    const size = parseFloat(s.fontSize), family = s.fontFamily.split(',')[0]!.replace(/["']/g, '').trim()
    if (!families.has(family)) families.set(family, e)
    const ink = paint(s.webkitTextFillColor || s.color)
    let block = blockOf.get(host)
    if (!block) { block = { index: blockOf.size, rows: [], size, chars: 0 }; blockOf.set(host, block) }
    // The nearest box that hides what does not fit.
    let cage: Element | null = e
    while (cage && cage !== document.body && !/hidden|clip/.test(style(cage).overflowX + style(cage).overflowY)) cage = cage.parentElement
    const wall = cage && cage !== document.body && cage !== root ? cage.getBoundingClientRect() : null
    const drawn = !!e.closest('[role="img"]:not(svg), [aria-hidden="true"]')
    runs.forEach((q, k) => {
      const after = runs[k + 1], words = text.slice(q.from, q.to)
      const h = q.bottom - q.top, { ink: letters, setting } = inkOf(s, words, q)
      const right = letters.x + letters.w - scrollX, left = letters.x - scrollX, top = letters.y - scrollY, bottom = top + letters.h
      set.push(setting)
      lines.push({
        x: tenth(q.left + scrollX), y: tenth(q.top + scrollY), w: tenth(q.right - q.left), h: tenth(h), block: block.index,
        chars: words.replace(/\s+/g, ' ').length, text: words.replace(/\s+/g, ' ').slice(0, 48), size, weight: Number(s.fontWeight), family,
        track: s.letterSpacing === 'normal' ? 0 : Math.round((parseFloat(s.letterSpacing) / size) * 1000) / 1000,
        upper: s.textTransform === 'uppercase', colour: hex(ink), strength: Math.round(ink[3] * opacity(e) * 1000) / 1000, ink: letters,
        drawn,
        // A line that ends goes on below and to the left. A large first letter does not, and neither do letters stacked one by one.
        cut: !!after && after.from === q.to && after.left < q.right - 1 && after.to - q.from > 2 && HANGUL.test(text[q.to - 1] ?? '') && HANGUL.test(text[after.from] ?? ''),
        clipped: !!wall && (right > wall.right + CLIPPED || left < wall.left - CLIPPED || bottom > wall.bottom + CLIPPED || top < wall.top - CLIPPED),
      })
      // A raised figure or a smaller word belongs to the row it overlaps.
      const y = q.top + scrollY
      const row = block.rows.find(o => Math.min(o.y + o.h, y + h) - Math.max(o.y, y) > Math.min(o.h, h) * 0.4)
      if (row) { row.x = Math.min(row.x, q.left); row.right = Math.max(row.right, q.right); row.chars += words.length; row.h = Math.max(row.h, h) }
      else block.rows.push({ x: q.left, right: q.right, y, h, chars: words.length })
      block.chars += words.length
    })
  }
  // -- Letters that run into others. Boxes say little here: a line of small
  // letters can stand inside the box of a tall one. So both are set again. --
  const sheet = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!
  const LARGEST = 480, INKED = 128, CLEAR = 0.03, MOST_POINTS = 24
  const setAgain = ({ words, font, spacing, x, baseline }: Setting, area: Line['ink'], scale: number): Uint8Array => {
    sheet.canvas.width = Math.ceil(area.w * scale); sheet.canvas.height = Math.ceil(area.h * scale)
    sheet.scale(scale, scale)
    sheet.font = font; sheet.letterSpacing = spacing
    sheet.fillText(words, x - area.x, baseline - area.y)
    const { data } = sheet.getImageData(0, 0, sheet.canvas.width, sheet.canvas.height)
    return Uint8Array.from({ length: data.length / 4 }, (_, i) => (data[i * 4 + 3]! > INKED ? 1 : 0))
  }
  const meetings: Meeting[] = []
  const meet = (upper: number, lower: number) => {
    const a = lines[upper]!, b = lines[lower]!, one = set[upper], other = set[lower]
    const x = Math.max(a.ink.x, b.ink.x), right = Math.min(a.ink.x + a.ink.w, b.ink.x + b.ink.w)
    const y = Math.min(a.ink.y, b.ink.y), bottom = Math.max(a.ink.y + a.ink.h, b.ink.y + b.ink.h)
    if (!one || !other || right - x < 1) return
    const area = { x, y, w: right - x, h: bottom - y }, scale = Math.min(1, LARGEST / Math.max(area.w, area.h))
    const first = setAgain(one, area, scale), second = setAgain(other, area, scale)
    const w = Math.ceil(area.w * scale), h = Math.ceil(area.h * scale), clear = Math.min(a.size, b.size) * CLEAR * scale
    let deep = 0, shared = 0
    for (let c = 0; c < w; c++) {
      let low = -1, high = -1
      for (let r = 0; r < h; r++) { const i = r * w + c; if (first[i]) low = r; if (second[i] && high < 0) high = r; if (first[i] && second[i]) shared++ }
      if (low >= 0 && high >= 0) deep = Math.max(deep, low - high + 1 + clear)
    }
    if (!shared) return
    const alone = (mine: Uint8Array, others: Uint8Array): Point[] => {
      const all: Point[] = []
      mine.forEach((is, i) => { if (is && !others[i]) all.push([Math.round(x + ((i % w) + 0.5) / scale), Math.round(y + (Math.floor(i / w) + 0.5) / scale)]) })
      const step = Math.max(1, Math.floor(all.length / MOST_POINTS))
      return all.filter((_, i) => i % step === 0)
    }
    meetings.push({ upper, lower, deep: tenth(deep / scale), ofUpper: alone(first, second), ofLower: alone(second, first) })
  }
  const down = lines.map((_, i) => i).sort((p, q) => lines[p]!.ink.y - lines[q]!.ink.y)
  down.forEach((upper, i) => {
    const a = lines[upper]!.ink
    for (let k = i + 1; k < down.length; k++) {
      const b = lines[down[k]!]!.ink
      if (b.y >= a.y + a.h) break
      if (b.x < a.x + a.w && a.x < b.x + b.w) meet(upper, down[k]!)
    }
  })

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
  const blocks: Block[] = [...blockOf].map(([e, b]) => {
    const s = style(e)
    return {
      loose: s.textAlign === 'justify' && b.rows.length > 1 ? stretched(e, b.size) : null,
      at: placeOf(e), tag: e.tagName.toLowerCase(), size: b.size, align: s.textAlign, hangul: HANGUL.test(e.textContent ?? ''),
      lead: s.lineHeight === 'normal' ? null : Math.round((parseFloat(s.lineHeight) / parseFloat(s.fontSize)) * 100) / 100,
      vertical: s.writingMode !== 'horizontal-tb',
      rows: b.rows.map(r => ({ x: tenth(r.x), right: tenth(r.right), y: tenth(r.y), h: tenth(r.h), chars: r.chars })),
    }
  })

  // -- Boxes that show themselves. --
  const boxes: Box[] = [], framedAt = new Map<Element, number>(), rows: { at: string; n: number; framed: number; w: number }[] = []
  const controls: { at: string; x: number; y: number; w: number; h: number }[] = [], pictures: { at: string; broken: boolean; named: boolean }[] = []
  const gaps: number[] = [], moves = new Set<number>(), spilling: string[] = [], sideways: { at: string; by: number }[] = []
  const seconds = (list: string) => list.split(',').map(t => (t.trim().endsWith('ms') ? parseFloat(t) : parseFloat(t) * 1000))
  for (const e of document.body.querySelectorAll('*')) {
    const moving = style(e)
    if (moving.transitionDuration !== '0s') for (const t of seconds(moving.transitionDuration)) if (t > 0) moves.add(t)
    if (moving.animationName !== 'none') for (const t of seconds(moving.animationDuration)) if (t > 0) moves.add(t)
    if (e.parentElement?.closest('svg')) continue
    if (!shown(e) || hidden(e)) continue
    const r = e.getBoundingClientRect()
    if (r.width < 1 || r.height < 1) continue
    const s = style(e), fill = paint(s.backgroundColor), tag = e.tagName.toLowerCase()
    const side = (k: 'Top' | 'Right' | 'Bottom' | 'Left') => (s[`border${k}Style`] === 'none' || paint(s[`border${k}Color`])[3] < 0.05 ? 0 : parseFloat(s[`border${k}Width`]))
    const border = [side('Top'), side('Right'), side('Bottom'), side('Left')] as const
    const shadow = s.boxShadow !== 'none', gradient = s.backgroundImage.includes('gradient(')
    const framed = border.filter(Boolean).length >= 3 || shadow || (fill[3] > 0.05 && parseFloat(s.borderTopLeftRadius) > 0)
    const above = e.parentElement ? framedAt.get(e.parentElement) ?? 0 : 0
    framedAt.set(e, above + (framed && r.width > 120 && r.height > 48 ? 1 : 0))
    if (fill[3] > 0.02 || gradient || shadow || border.some(Boolean)) {
      const around = under(e.parentElement)
      boxes.push({
        at: placeOf(e), x: tenth(r.left + scrollX), y: tenth(r.top + scrollY), w: tenth(r.width), h: tenth(r.height),
        fill: fill[3] > 0.02 ? hex(over(fill, around ?? ground)) : null, on: around && hex(around), gradient, border, inline: s.display === 'inline',
        edge: hex(paint(border[3] ? s.borderLeftColor : s.borderTopColor)), radius: Math.min(parseFloat(s.borderTopLeftRadius) || 0, r.height / 2),
        shadow, blur: (s.backdropFilter || 'none') !== 'none', chars: (e.textContent ?? '').trim().length, depth: above,
      })
    }
    if (/auto|scroll/.test(s.overflowX) && e.scrollWidth > e.clientWidth + 1) sideways.push({ at: placeOf(e), by: e.scrollWidth - e.clientWidth })
    if (tag === 'img') pictures.push({ at: placeOf(e), broken: (e as HTMLImageElement).complete && (e as HTMLImageElement).naturalWidth === 0, named: e.hasAttribute('alt') })
    if (tag === 'button' || (tag === 'a' && e.hasAttribute('href') && !s.display.startsWith('inline')) || tag === 'input' || tag === 'select' || e.getAttribute('role') === 'button') controls.push({ at: placeOf(e), x: tenth(r.left + scrollX), y: tenth(r.top + scrollY), w: tenth(r.width), h: tenth(r.height) })
    if (r.right > width + 1 && spilling.length < 5 && !(e.parentElement && e.parentElement.getBoundingClientRect().right > width + 1) && r.right + scrollX <= root.scrollWidth + 1) spilling.push(placeOf(e))
    // Siblings of one width side by side, and the space between siblings.
    const kids = [...e.children].filter(k => shown(k)).map(k => ({ k, r: k.getBoundingClientRect() })).filter(k => k.r.width > 0 && k.r.height > 0)
    for (let i = 1; i < kids.length; i++) {
      const a = kids[i - 1]!.r, b = kids[i]!.r
      const down = b.top - a.bottom, along = b.left - a.right
      if (down >= 1 && b.left < a.right && a.left < b.right) gaps.push(tenth(down))
      else if (along >= 1 && b.top < a.bottom && a.top < b.bottom) gaps.push(tenth(along))
    }
    const first = kids[0]
    const FEWEST = 3, MOST = 6, NARROWEST = 80
    if (first && kids.length >= FEWEST && kids.length <= MOST && first.r.width > NARROWEST && kids.every(k => Math.abs(k.r.top - first.r.top) < 3 && Math.abs(k.r.width - first.r.width) < 3)) {
      const framedKids = kids.filter(({ k }) => {
        const t = style(k), sides = (['Top', 'Right', 'Bottom', 'Left'] as const).filter(d => t[`border${d}Style`] !== 'none' && parseFloat(t[`border${d}Width`]) > 0).length
        return paint(t.backgroundColor)[3] > 0.05 || sides >= 3 || t.boxShadow !== 'none'
      }).length
      rows.push({ at: placeOf(e), n: kids.length, framed: framedKids, w: tenth(first.r.width) })
    }
  }
  // The marks of an earlier frame can lie on other elements.
  for (const e of document.querySelectorAll('[data-eyes]')) e.removeAttribute('data-eyes')
  const marked = [...families].map(([family, e], i) => { const mark = `f${i}`; e.setAttribute('data-eyes', mark); return { family, mark } })
  return {
    width, height: Math.ceil(root.scrollHeight), spill: Math.max(0, root.scrollWidth - width), spilling, page: hex(ground),
    lines, meetings, meant, blocks, boxes, rows, gaps, controls, pictures, sideways, moves: [...moves], families: marked,
  }
}
