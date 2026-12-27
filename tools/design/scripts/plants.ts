// The kinds of damage that planted.ts puts into pages that look right, one at a
// time. Each strikes the eye of a person, and each is something that authors of
// screens really do. How it gets into a page is in planting.ts.
import { contrast, distance, fromHex, toRgb } from '../src/colour.ts'
import type { Seen } from '../src/eyes/look.ts'
import { edit, elements, read } from '../src/nodes.ts'
import {
  added, asLast, away, both, type Colours, dress, HANGUL, isLong, largest, list, onHint, oneOf, onPhone, OPENING, pair, paragraph, PLANTED, put, row, SHAPE, share,
  styled, subject, texts, thinned, top, words, type Both, type Plant, type Planted, type Right, type Width,
} from './planting.ts'

/** How wide words are set, nearly, in em: Hangul fills most of its square, other letters half of it. */
const wide = (text: string) => [...text].reduce((em, letter) => em + (HANGUL.test(letter) ? 0.85 : /[\p{L}\p{N}]/u.test(letter) ? 0.52 : 0.28), 0)
/** The last word of a headline alone on its line, below one that is more than three times as wide. */
function lone(page: Right): Planted | undefined {
  const LARGE = 24, WIDER = 3, FITS = 300, SET = 25, ALONE = 'width:min-content;word-break:keep-all;white-space:normal;text-wrap:wrap'
  // The line can break before the last word alone, and so holds no word that breaks in itself, at a hyphen or a quotation mark.
  const PLAIN = /^[\p{L}\p{N}]+[.,]?$/u
  const broken = (rest: readonly string[], last: string) => `${rest.join('&nbsp;')} ${last}`
  for (const { mark, n, w } of texts(page).filter(({ n, w }) => n.size >= LARGE && w.size >= LARGE)) {
    const whole = read(page.html, mark)!, tag = OPENING.exec(whole)![0], inside = whole.slice(tag.length).replace(/<\/[\w-]+>\s*$/, '')
    const all = inside.trim().split(/\s+/), last = all.at(-1) ?? '', rest = all.slice(0, -1), em = wide(rest.join(' '))
    if (!all.every(word => PLAIN.test(word)) || em < wide(last) * WIDER || em * Math.max(n.size, w.size) > FITS) continue
    const done = edit(page.html, [], [{ in: mark, old: inside, new: broken(rest, last) }])
    if (done.ok) return { html: dress(done.value.sheet, mark, ALONE) }
  }
  const said = words(page, 60).split(/\s+/).filter(word => PLAIN.test(word)), rest: string[] = []
  const short = said.filter(word => /^\p{L}{2,3}$/u.test(word)).toSorted((a, b) => a.length - b.length)[0]
  if (!short) return undefined
  for (const word of said) if (word !== short && wide(rest.join(' ')) <= wide(short) * WIDER) rest.push(word)
  const em = wide(rest.join(' '))
  if (em <= wide(short) * WIDER || em * SET > FITS) return undefined
  return added(() => `<div ${PLANTED} style="margin:16px 0;font-size:${SET}px;line-height:1.3;${ALONE}">${broken(rest, short)}</div>`)(page)
}
/** Nothing after something that ends in the middle of the screen, at both widths or else on a phone. */
function short(page: Right): Planted | undefined {
  const HIGHEST = 0.4, LOWEST = 0.75, WIDTHS: readonly (readonly Width[])[] = [[390, 1440], [390]]
  const all = both(page), ends = new Map(elements(page.html).map(e => [e.mark, e.to]))
  const isMiddle = ({ mark }: Both, width: Width): boolean => {
    const left = all.filter(o => ends.get(o.mark)! <= ends.get(mark)!).map(({ n, w }) => (width === 390 ? n : w))
    const lowest = Math.max(...left.map(({ y, h }) => y + h)) / (width === 390 ? page.narrow : page.wide).frame.height
    return lowest >= HIGHEST && lowest <= LOWEST
  }
  for (const at of WIDTHS) {
    const last = all.findLast(one => at.every(width => isMiddle(one, width)))
    if (last) return { html: asLast(dress(page.html, last.mark, '')), at }
  }
  return undefined
}
/** A text whose first line is full with these words, in any font: the same words above it make the width. */
const endingWith = (line: string, rest: string) => `<div ${PLANTED} style="width:max-content;margin:16px 0;font-size:16px;word-break:keep-all">` +
  `<p style="margin:0">${line}</p><p style="margin:0;width:0;min-width:100%">${line}${rest}</p></div>`

// -- The kinds. --

const RULE = 1.5, NEARLY = 1.15, SMALL_TEXT = 3, HINT = 2
const COLOURS = /colour (#\w+) on (#\w+)/
const ONE_LINE = 'white-space:nowrap;font-size:16px'
/** A field that is seen, whatever the page does with its own. */
const FIELD = 'position:static;opacity:1;box-sizing:border-box;width:220px;height:44px;padding:0 12px;background:transparent;color:inherit;font:16px sans-serif'
// Red and blue, dark and light.
const OTHERS = ['#8c1d18', '#1d3fa8', '#ff8a80', '#8ab4f8'] as const
/** Red or blue that can be read on this ground, whichever is less like the ink. */
function another({ ink, ground }: Colours): string {
  const reads = (colour: string) => contrast(fromHex(colour)!, fromHex(ground)!), unlike = (colour: string) => distance(toRgb(fromHex(colour)!), toRgb(fromHex(ink)!))
  return top(OTHERS.toSorted((a, b) => reads(b) - reads(a)).slice(0, 2), unlike)!
}
/** A date or a time in a column that is far too narrow for it, beside a text. */
const narrowed = (marked: (page: Right) => string) => added((_, page) => {
  const columns = 'display:grid;grid-template-columns:20px 1fr;gap:8px;margin:16px 0;font-size:16px;overflow-wrap:anywhere'
  return `<p ${PLANTED} style="${columns}"><b${marked(page)}>${oneOf(page, ['14일', '17:50', '2026'])}</b><span>${words(page, 12)}</span></p>`
})
/** Rows of a bar and its number. */
const chart = (...rows: readonly (readonly [part: number, long: number])[]) => added(({ ink }) => {
  const strip = (long: number) => `<i style="width:${long}px;height:14px;background:${ink}"></i>`
  const bar = ([part, long]: readonly [number, number]) => `<div style="display:flex;align-items:center;gap:10px;margin:6px 0">${strip(long)}${part}%</div>`
  return `<div ${PLANTED} style="margin:16px 0">${row(rows, bar)}</div>`
})
const paler = (wanted: number) => (page: Right, { mark }: Both) => { const { ink, ground } = pair(page, mark); return `color:${thinned(ink, ground, wanted)}` }
export const PLANTS: readonly Plant[] = [
  { kind: 'the lines of a text on each other', checks: ['tight'], unseen: 'lines that run into each other', plant: styled(() => 'line-height:.6') },
  { kind: 'a label of one letter on the word beside it', checks: ['overlap'], unseen: 'words on other words',
    plant: page => {
      const one = subject(page), label = oneOf(page, ['1', 'N', '가', 'A', '3'])
      return one && { html: put(page.html, 'first', one.mark, `<span ${PLANTED} style="position:absolute">${label}</span>`) }
    } },
  { kind: 'a drawing that stands out by 1.5', checks: ['figure'], brings: ['contrast', 'contrast.large'], unseen: 'drawings that are hard to see',
    plant: page => {
      const at = top(page.wide.facts.figures.filter(f => !f.mute), f => f.w * f.h)?.at
      if (at === undefined) return undefined
      // It can lie on another ground at the other width.
      const shares = (seen: Seen) => seen.measured.filter(m => m.check === 'figure' && m.like === at)
        .map(m => { const [, ink = '', ground = ''] = COLOURS.exec(m.say) ?? []; return share(ink, ground, RULE) })
      const narrow = shares(page.narrow), pale = Math.min(...narrow, ...shares(page.wide))
      return { html: dress(page.html, at, `opacity:${pale.toFixed(3)}`), at: narrow.length ? [390, 1440] : [1440] }
    } },
  { kind: 'an icon that stands out by 1.5', checks: ['figure'], unseen: 'icons that are hard to see',
    plant: page => {
      const one = subject(page, away); if (!one) return undefined
      const { ink, ground } = pair(page, one.mark), style = `width:28px;height:28px;vertical-align:middle;fill:none;stroke:${thinned(ink, ground, RULE)};stroke-width:2.5`
      return { html: put(page.html, 'first', one.mark, `<svg ${PLANTED} viewBox="0 0 24 24" style="${style}"><path d="M4 12h15M13 6l6 6-6 6"/></svg> `) }
    } },
  { kind: 'a field whose outline stands out by 1.5', checks: ['field'], unseen: 'fields whose edge is hard to see',
    plant: added(({ ink, ground }, page) => {
      const pale = thinned(ink, ground, RULE)
      return oneOf(page, [
        `<p style="margin:16px 0"><input ${PLANTED} type="text" style="${FIELD};border:1px solid ${pale}"></p>`,
        `<p style="margin:16px 0"><input ${PLANTED} type="text" style="${FIELD};border:0;box-shadow:inset 0 0 0 1px ${pale}"></p>`,
        `<p ${PLANTED} style="box-sizing:border-box;width:246px;margin:16px 0;padding:0 12px;border:1px solid ${pale}"><input type="text" style="${FIELD};border:0"></p>`,
      ])
    }) },
  { kind: 'a hint in a field that stands out by 2', checks: ['contrast'], unseen: 'words in a field that are hard to read',
    plant: page => {
      const made = added(({ ink }) => `<p style="margin:16px 0"><input ${PLANTED} type="text" placeholder="${words(page, 12)}" style="${FIELD};border:1px solid ${ink}"></p>`)(page)
      if (!made?.after) return undefined
      const { ink, ground } = pair(page, made.after)
      return { ...made, html: onHint(made.html, `color: ${thinned(ink, ground, HINT)} !important; opacity: 1 !important`) }
    } },
  { kind: 'the largest word nearly in the colour of its ground', checks: ['contrast.large', 'contrast'], unseen: 'words that are hard to read',
    plant: styled(paler(NEARLY), largest) },
  { kind: 'a small text that stands out by 3', checks: ['contrast'], unseen: 'small words that are hard to read',
    plant: styled(paler(SMALL_TEXT), page => { const SMALL = 18; return top(texts(page).filter(({ n, w }) => n.size <= SMALL && w.size <= SMALL), ({ n }) => n.words.length) }) },
  { kind: 'words across a ground that turns from dark to light', checks: ['contrast', 'contrast.large'], unseen: 'words over a picture',
    plant: styled((page, { mark }) => {
      const { ink, ground } = pair(page, mark)
      return `background:linear-gradient(90deg,${ink},${ground});color:${ground};padding:12px`
    }) },
  { kind: 'a text wider than its box', checks: ['outside'], brings: ['contrast', 'contrast.large', 'spill', 'edge'], unseen: 'words that stick out of their box',
    plant: added(({ ink, ground }, page) => oneOf(page, [
      `<a ${PLANTED} href="#" style="display:inline-block;width:96px;padding:10px 14px;background:${ink};color:${ground};${ONE_LINE}">${words(page, 22)}</a>`,
      `<div ${PLANTED} style="width:180px;padding:12px;border:1px solid ${ink};${ONE_LINE}">${words(page, 34)}</div>`,
      `<div ${PLANTED} style="width:130px;padding:12px;border:1px solid ${ink}"><b style="font-size:40px;white-space:nowrap">1,250,000</b></div>`,
    ])) },
  { kind: 'a box past the right edge, on a phone alone', checks: ['spill', 'clipped'], brings: ['edge', 'outside'], unseen: 'what runs past the edge of the screen',
    plant: page => {
      const WIDER = 460, fits = ({ n, w }: Both) => n.w > 200 && w.w >= WIDER, one = paragraph(page, 1, fits) ?? both(page).find(fits)
      return one && { html: dress(page.html, one.mark, `min-width:${WIDER}px`), at: [390] }
    } },
  { kind: 'lines cut inside a Hangul word', checks: ['cut'], unseen: 'lines that end inside a word',
    plant: styled(() => 'word-break:break-all;max-width:11.4em', page => paragraph(page, 2, one => HANGUL.test(one.n.words) && isLong(one))) },
  { kind: 'a date in a column that is too narrow for it', checks: ['cut'], unseen: 'words broken for want of room', plant: narrowed(() => '') },
  { kind: 'a date broken in a part that is not read out', checks: ['cut'], unseen: 'words broken inside a picture',
    plant: narrowed(page => oneOf(page, [' role="img" aria-label="Day"', ' aria-hidden="true"'])) },
  { kind: 'a particle on another line than its quotation', checks: ['cut'], unseen: 'lines that end between a closing mark and its particle',
    plant: added((_, page) => {
      const [line, particle] = oneOf<readonly [string, string]>(page, [['그래서 ‘가나’', '의'], ['그래서 (가나)', '는'], ['그래서 『가나』', '를']])
      return endingWith(line, particle)
    }) },
  { kind: 'a line that ends inside a phrase', checks: [], unseen: 'lines that end inside a phrase',
    plant: added((_, page) => {
      const [line, rest] = oneOf<readonly [string, string]>(page, [['이 빵은 하루', '60개만 굽습니다.'], ['예약은 전날', '저녁 6시까지 받습니다.'], ['We are open until nine', "o'clock."]])
      return endingWith(line, ` ${rest}`)
    }) },
  { kind: 'a column 3px out of line with the others', checks: [], unseen: 'edges that are nearly in line',
    plant: styled(() => 'margin-left:3px', page => {
      const inLine = (a: Both, b: Both) => a !== b && !!a.n.words && Math.abs(a.n.x - b.n.x) < 0.6 && Math.abs(a.w.x - b.w.x) < 0.6
      return paragraph(page, 1, one => both(page).filter(o => inLine(o, one)).length > 1)
    }) },
  { kind: 'a picture that does not load', checks: ['picture'], unseen: 'pictures that do not load',
    plant: added((_, page) => `<img ${PLANTED} src="https://images.example.com/photo-${page.nth}.jpg" alt="${words(page, 12)}" width="240" height="160">`) },
  { kind: 'a picture without words for it', checks: ['picture.named'], unseen: 'pictures without words', plant: added(() => `<img ${PLANTED} src="${SHAPE}" width="240" height="160">`) },
  { kind: 'buttons of 18px beside each other', checks: ['control'], unseen: 'buttons that are too small',
    plant: added(({ ink, ground }) => {
      const style = `width:18px;height:18px;padding:0;border:0;background:${ink};color:${ground};font:14px/18px sans-serif`
      return `<div ${PLANTED} style="display:flex;gap:4px;margin:12px 0">${row(['-', '+', 'x'], s => `<button style="${style}">${s}</button>`)}</div>`
    }) },
  { kind: 'an opaque box over words', checks: ['covered', 'covered.word'], unseen: 'words under something else',
    plant: page => {
      const one = paragraph(page); if (!one) return undefined
      const { ink, ground } = pair(page, one.mark), said = page.nth % 2 ? words(page, 3) : ''
      const style = `position:absolute;left:18%;top:-4px;width:46%;height:1.8em;padding:0 8px;background:${ink};color:${ground};font-style:normal`
      return { html: put(dress(page.html, one.mark, 'position:relative'), 'last', one.mark, `<i style="${style}">${said}</i>`) }
    } },
  { kind: 'words of another colour over words', checks: ['covered', 'covered.word', 'overlap'], brings: ['contrast', 'contrast.large'], unseen: 'words under other words',
    plant: page => {
      const one = paragraph(page); if (!one) return undefined
      // The last ones of the text on its first.
      const said = one.n.words.replace(/[<>&"]/g, '').slice(-10).trim()
      const over = `<b style="position:absolute;left:0;top:0;color:${another(pair(page, one.mark))};white-space:nowrap">${said}</b>`
      return { html: put(dress(page.html, one.mark, 'position:relative'), 'last', one.mark, over) }
    } },
  { kind: 'a dot over one word of a long line', checks: ['covered', 'covered.word'], unseen: 'a word that lies under something',
    plant: page => {
      const one = paragraph(page, 2, isLong); if (!one) return undefined
      const dot = `<i style="position:absolute;left:3em;top:0;width:2em;height:1lh;border-radius:1em;background:${another(pair(page, one.mark))}"></i>`
      return { html: put(dress(page.html, one.mark, 'position:relative'), 'last', one.mark, dot) }
    } },
  { kind: 'a veil in the colour of the ground over words', checks: ['contrast', 'contrast.large'], unseen: 'words under a veil',
    plant: page => {
      const VEIL = 0.8, one = paragraph(page); if (!one) return undefined
      const veil = `<i style="position:absolute;inset:0;background:${pair(page, one.mark).ground};opacity:${VEIL}"></i>`
      return { html: put(dress(page.html, one.mark, 'position:relative'), 'last', one.mark, veil) }
    } },
  { kind: 'letters of 9px', checks: ['tiny'], unseen: 'letters that are too small',
    plant: styled(() => 'font-size:9px', page => top(texts(page).filter(({ n }) => n.words.length > 2 && !HANGUL.test(n.words)), ({ n }) => n.words.length)) },
  { kind: 'Hangul of 10px', checks: ['tiny.hangul'], unseen: 'Hangul that is too small',
    plant: styled(() => 'font-size:10px', page => top(texts(page).filter(({ n }) => HANGUL.test(n.words)), ({ n }) => n.words.length)) },
  { kind: 'one space of a list 14px wider than the others', checks: ['uneven'], brings: ['touch'], unseen: 'uneven spaces',
    plant: page => {
      const SPACE = 8, MORE = 14, has = list(page)
      if (has) return { html: dress(page.html, has.third.mark, `${has.down ? 'margin-top' : 'margin-left'}:${MORE}px`) }
      const items = row([1, 2, 3, 4, 5], i => `<li style="margin-top:${SPACE + (i === 3 ? MORE : 0)}px">${words(page, 6 + i)}</li>`)
      return added(() => `<ul ${PLANTED} style="display:grid;gap:0;margin:16px 0;padding:0;list-style:none">${items}</ul>`)(page)
    } },
  { kind: 'a box that hides the last line of its words', checks: ['clipped'], unseen: 'words that their box hides',
    plant: styled((_, { n, w }) => `height:${Math.min(n.rows, w.rows) - 0.5}lh;overflow:hidden`) },
  { kind: 'a word alone on the last line of a headline', checks: ['lone'], unseen: 'a word alone on the last line', plant: lone },
  { kind: 'words 2px from the edge of the screen', checks: ['edge'], brings: ['touch', 'outside'], unseen: 'words at the edge of the screen',
    plant: page => {
      const SMALL = 24, one = paragraph(page, 1, ({ n }) => n.size < SMALL && n.x < 60); if (!one) return undefined
      const from = Math.min(...page.narrow.lines.filter(l => l.at === one.mark).map(l => l.ink.x))
      return { html: onPhone(dress(page.html, one.mark, ''), `translate: ${2 - from}px 0`), at: [390] }
    } },
  { kind: 'a row of cards that shows one of them and no trace of the next', checks: ['sideways'], unseen: 'boxes that hide something at their side',
    plant: added(({ ink, ground }, page) => {
      const card = (said: string) => `<div style="box-sizing:border-box;flex:0 0 100%;padding:16px;background:${ink};color:${ground};font-size:16px">${said}</div>`
      return `<div ${PLANTED} style="display:flex;overflow-x:auto;margin:16px 0">${row([words(page, 12), words(page, 8), words(page, 10)], card)}</div>`
    }) },
  { kind: 'words at the side of their box', checks: ['touch'], unseen: 'words that touch their box',
    plant: added(({ ink, ground }, page) => oneOf(page, [
      `<div ${PLANTED} style="width:260px;padding:10px 0;background:${ink};color:${ground};font-size:16px">${words(page, 20)}</div>`,
      `<div ${PLANTED} style="width:260px;padding:10px 0;border:1px solid ${ink};font-size:16px">${words(page, 60)}</div>`,
      `<div ${PLANTED} style="width:200px;padding:10px 0;background:${ink};color:${ground};font-size:18px;text-align:right">${words(page, 12)}</div>`,
    ])) },
  { kind: 'two columns with less between them than two words', checks: ['columns'], unseen: 'columns that read as one line',
    plant: added((_, page) => {
      // The longest word of the first column makes it as wide as it is.
      const cells = [[3, 7], [9, 5], [5, 8]].map(some => some.map(letters => words(page, letters))), css = 'margin:16px 0;font-size:16px;white-space:nowrap'
      const line = (some: readonly string[]) => `<tr>${row(some, cell => `<td style="padding:0;border:0;text-align:left">${cell}</td>`)}</tr>`
      return oneOf(page, [
        `<div ${PLANTED} style="${css};display:grid;grid-template-columns:repeat(2,max-content);gap:6px 2px">${row(cells.flat(), cell => `<span>${cell}</span>`)}</div>`,
        `<table ${PLANTED} style="${css};width:auto;border-collapse:separate;border-spacing:2px 6px">${row(cells, line)}</table>`,
      ])
    }) },
  { kind: 'a row that runs into the right margin, on a phone alone', checks: ['margin'], brings: ['edge'], unseen: 'lines that run into the margin',
    plant: page => {
      // A box that holds it in a row would make a mere width smaller again.
      const INTO = 10, css = `display:flex;justify-content:space-between;min-width:calc(100% + ${INTO}px);margin:16px 0;font-size:16px;white-space:nowrap`
      const made = added(() => `<p ${PLANTED} style="${css}"><b>${words(page, 5)}</b><span>${words(page, 9)}</span></p>`)(page)
      return made && { ...made, at: [390] }
    } },
  { kind: 'a line of the ground between two surfaces', checks: ['seam'], unseen: 'cracks between surfaces',
    plant: added(({ ink, ground }, page) => {
      const pale = thinned(ink, ground, 2), part = (colour: string, style: string) => `<i style="display:block;background:${colour};${style}"></i>`
      const across = (parts: string) => `<div ${PLANTED} style="display:flex;height:28px;margin:16px 0">${parts}</div>`
      return oneOf(page, [
        across(part(ink, 'width:120px') + part(pale, 'width:80px;margin-left:1px')),
        `<div ${PLANTED} style="width:220px;margin:16px 0">${part(ink, 'height:32px')}${part(pale, 'height:48px;margin-top:1px')}</div>`,
        across(part(pale, 'width:60px') + part(ink, 'width:90px') + part(pale, 'width:40px;margin-left:1px')),
      ])
    }) },
  { kind: 'justified lines with holes between the words', checks: ['loose'], unseen: 'holes in justified lines',
    plant: styled(() => 'text-align:justify;word-break:keep-all;max-width:9em', page => paragraph(page, 2, isLong)) },
  { kind: 'a poster that runs below its frame', checks: ['below'], unseen: 'what runs below its frame', poster: true,
    plant: added((_, page) => `<p ${PLANTED} style="margin:0;padding-top:70vh">${words(page, 20)}</p>`) },
  { kind: 'a page that shows nothing', checks: ['blank'], unseen: 'pages that show nothing',
    // A style that is not closed takes all that follows for a part of itself.
    plant: ({ html }) => ({ html: html.replace(/<\/style>/gi, ''), whole: true }) },
  { kind: 'a line of the next box through words', checks: ['struck'], unseen: 'lines that run through words',
    plant: page => {
      const one = paragraph(page); if (!one) return undefined
      const line = `<i style="position:absolute;left:-8px;right:-8px;bottom:.5lh;border-top:1px solid ${pair(page, one.mark).ink}"></i>`
      return { html: put(dress(page.html, one.mark, 'position:relative'), 'last', one.mark, line) }
    } },
  { kind: 'words on the upper and the lower line of their box', checks: ['touch.line'], unseen: 'words on the upper or lower line of their box',
    plant: added(({ ink }, page) => `<div ${PLANTED} style="width:200px;padding:0 12px;border:1px solid ${ink};font-size:20px;line-height:.9">${words(page, 9)}</div>`) },
  { kind: 'an empty place as high as a screen', checks: ['room'], unseen: 'large empty places', plant: styled(() => 'margin-bottom:900px') },
  { kind: 'a page that ends in the middle of the screen', checks: ['room'], unseen: 'pages that end far above the end of the screen', plant: short },
  { kind: 'bars whose lengths contradict their numbers', checks: ['bars'], unseen: 'bars that contradict their numbers', plant: chart([72, 60], [48, 120], [30, 200]) },
  { kind: 'one bar that is cut short', checks: ['bars'], unseen: 'bars that are cut short', plant: chart([90, 110], [45, 90], [30, 60], [15, 30]) },
  { kind: 'a large number that is pulled apart at its comma', checks: ['digits'], unseen: 'numbers that are pulled apart at their comma',
    plant: added((_, page) => `<p ${PLANTED} style="margin:16px 0;font:700 48px/1.2 'Schibsted Grotesk',sans-serif;font-variant-numeric:tabular-nums">${oneOf(page, ['1,452', '6.1', '$0.27'])}</p>`) },
  { kind: 'a total that is not the sum of its numbers', checks: [], unseen: 'numbers that contradict each other or a chart without plain bars',
    plant: added(() => `<div ${PLANTED} style="margin:16px 0;font-size:16px">${row(['12', '9', '14', '= 45'], part => `<p style="margin:4px 0">${part}</p>`)}</div>`) },
  { kind: 'two boxes that run into each other', checks: [], unseen: 'boxes that run into each other',
    plant: added(({ ink, ground }, page) => {
      const SIZE = 'width:150px;height:90px;padding:12px', upper = `<div style="${SIZE};margin:22px 0 0 -46px;background:${ink};color:${ground}">${words(page, 7)}</div>`
      return `<div ${PLANTED} style="display:flex;margin:16px 0;font-size:16px"><div style="${SIZE};background:${thinned(ink, ground, 2)}"></div>${upper}</div>`
    }) },
  { kind: 'one card of a row with other corners', checks: [], unseen: 'one of a row that is styled otherwise',
    plant: added(({ ink, ground }, page) => {
      const card = (round: number) => `<div style="width:84px;height:84px;padding:12px;border-radius:${round}px;background:${ink};color:${ground}">${words(page, 4)}</div>`
      return `<div ${PLANTED} style="display:flex;gap:10px;margin:16px 0;font-size:14px">${row([14, 14, 0], card)}</div>`
    }) },
]
