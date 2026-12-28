import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import { gpPrintLayout, gpPrintPage } from '../../../../tools/alphatex/studio-web/gp-print-layout.mjs'

function scoreOf(count, rests = []) {
  const bars = note => Array.from({ length: count }, (_, index) =>
    rests.includes(index + 1) ? ':1 r' : ':4 ' + note + ' r r r').join(' | ')
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Guitar" \\instrument 25 ' + bars('3.1') +
    ' \\track "Keys" \\staff{score} \\tuning piano \\instrument acousticgrandpiano ' + bars('c4'), new engine.Settings())
  const gp = new engine.exporter.Gp7Exporter().export(input.readScore())
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(gp, new engine.Settings())
  score.title = '원곡'
  score.music = '작곡 <A> & %PAGE%'
  score.artist = '연주자'
  score.words = '작사자'
  score.tab = '채보자'
  return score
}

function print(score, changes = {}) {
  const options = {
    title: score.title, tracks: [0], profile: 'score', barNumbers: true, pageNumbers: true,
    first: 1, last: score.masterBars.length, layout: 'auto', paper: 'A4', orientation: 'portrait',
    staff: 7, margin: 12, ...changes,
  }
  const book = gpPrintLayout(engine, score, options)
  return { book, pages: book.pages.map((_, i) => gpPrintPage(book, options, i)) }
}

const snapshot = score => engine.model.JsonConverter.scoreToJson(score)
const groups = pages => pages.flatMap(p => Array.from(p.querySelectorAll('[data-first-bar]')))
const systems = pages => groups(pages).map(g => [Number(g.dataset.firstBar), Number(g.dataset.lastBar)])
function glyphPositions(page, glyph) {
  const symbol = String.fromCodePoint(glyph)
  return [...page.querySelectorAll('g[font-family="MASC Bravura"]')]
    .filter(group => group.textContent.includes(symbol))
    .map(group => group.getAttribute('transform').match(/-?[\d.]+/gu).map(Number))
}

it('prints grouped rests for the opted-in part only and retains written boundaries on request', () => {
  const score = scoreOf(6, [2, 3, 4, 5])
  score.stylesheet.perTrackMultiBarRest = new Set([0])
  const rests = options => print(score, options).pages
    .flatMap(page => glyphPositions(page, engine.model.MusicFontSymbol.RestHBarLeft))
  expect(rests({})).toHaveLength(1)
  expect(rests({ tracks: [1] })).toHaveLength(0)
  expect(rests({ tracks: [0, 1] })).toHaveLength(0)
  expect(rests({ layout: '2' })).toHaveLength(0)
  expect(rests({ breakAfter: '3' })).toHaveLength(0)
  score.stylesheet.multiTrackMultiBarRest = true
  expect(rests({ tracks: [0, 1] })).toHaveLength(2)
  expect(systems(print(score, { layout: '2' }).pages)).toEqual([[1, 2], [3, 4], [5, 6]])
})

it('applies forced and protected bar lines to both staves and makes no edit to the GP', () => {
  const score = scoreOf(9)
  score.tracks[0].lineBreaks = new Set([4])
  score.tracks[1].lineBreaks = new Set([4])
  const before = snapshot(score)
  const { pages } = print(score, { tracks: [0, 1], first: 2, layout: '3', breakAfter: '3, 7', keepAfter: '4 6' })
  expect(systems(pages)).toEqual([[2, 3], [4, 5], [6, 7], [8, 9]])
  for (const row of groups(pages)) {
    const bars = Number(row.dataset.lastBar) - Number(row.dataset.firstBar) + 1
    expect(glyphPositions(row, engine.model.MusicFontSymbol.NoteheadBlack)).toHaveLength(bars * 2)
  }
  expect(snapshot(score)).toEqual(before)
})

it('counts each written rest in saved part and ensemble layouts, including excerpts', () => {
  const score = scoreOf(8, [2, 3, 4, 5, 6])
  score.stylesheet.perTrackMultiBarRest = new Set([0])
  score.stylesheet.multiTrackMultiBarRest = true
  score.tracks[0].systemsLayout = [2, 3, 3]
  score.systemsLayout = [3, 3, 2]
  const before = snapshot(score)
  expect(systems(print(score, { layout: 'source' }).pages)).toEqual([[1, 2], [3, 5], [6, 8]])
  expect(systems(print(score, { tracks: [0, 1], layout: 'source', first: 2, last: 7 }).pages))
    .toEqual([[2, 3], [4, 6], [7, 7]])
  expect(snapshot(score)).toEqual(before)
})

it('prints an excerpt only when it includes the originals of every selected one-bar repeat', () => {
  const score = scoreOf(6, [3, 4]), staff = score.tracks[0].staves[0]
  for (const bar of [2, 3]) staff.bars[bar].simileMark = engine.model.SimileMark.Simple
  score.stylesheet.perTrackMultiBarRest = new Set([0])
  const before = snapshot(score)
  for (const first of [3, 4]) expect(() => print(score, { first, last: 5 })).toThrow(/원래 마디/)
  const { pages } = print(score, { first: 2, last: 4 })
  expect(systems(pages)).toEqual([[2, 4]])
  expect(glyphPositions(pages[0], engine.model.MusicFontSymbol.Repeat1Bar)).toHaveLength(2)
  expect(systems(print(score, { first: 3, last: 4, tracks: [1] }).pages)).toEqual([[3, 4]])
  expect(systems(print(score, { first: 2, last: 2 }).pages)).toEqual([[2, 2]])
  expect(snapshot(score)).toEqual(before)
})

it('keeps a double simile on a lower staff whole in the selected excerpt and in the rendered system', () => {
  const score = scoreOf(6), lower = scoreOf(6, [4, 5]).tracks[1].staves[0]
  score.tracks[1].addStaff(lower)
  const { FirstOfDouble, SecondOfDouble, None } = engine.model.SimileMark
  lower.bars[3].simileMark = FirstOfDouble
  lower.bars[4].simileMark = SecondOfDouble
  const before = snapshot(score)
  const excerpt = { first: 2, last: 5, tracks: [0, 1] }
  for (const part of [{ last: 4 }, { first: 5 }, { breakAfter: '4' }])
    expect(() => print(score, { ...excerpt, ...part })).toThrow(/두 마디 반복/)
  expect(() => print(score, { ...excerpt, first: 3 })).toThrow(/원래 마디/)
  const { pages } = print(score, { ...excerpt, layout: '1', breakAfter: '1', keepAfter: '1' })
  expect(systems(pages)).toEqual([[2, 2], [3, 3], [4, 5]])
  expect(glyphPositions(groups(pages).at(-1), engine.model.MusicFontSymbol.Repeat2Bars)).toHaveLength(1)
  expect(systems(print(score, { first: 4, last: 4, tracks: [0] }).pages)).toEqual([[4, 4]])
  expect(systems(print(score, { first: 2, last: 3, tracks: [1] }).pages)).toEqual([[2, 3]])
  expect(snapshot(score)).toEqual(before)
  lower.bars[4].simileMark = None
  expect(() => print(score, excerpt)).toThrow(/두 마디 반복/)
  expect(systems(print(score, { first: 5, last: 6, tracks: [1] }).pages)).toEqual([[5, 6]])
})

it('preserves excerpt boundaries in the score layout and moves an automatic break off a protected bar', () => {
  const score = scoreOf(18)
  score.systemsLayout = [4, 3, 4, 4, 3]
  const saved = print(score, { layout: 'source', tracks: [0, 1], first: 2, last: 11, breakAfter: '3', keepAfter: '7' })
  expect(systems(saved.pages)).toEqual([[2, 3], [4, 4], [5, 6], [7, 11]])
  const natural = print(score, { paper: 'A5', staff: 10 })
  const ends = systems(natural.pages)
  expect(ends.length).toBeGreaterThan(1)
  const blocked = ends[0][1]
  const revised = print(score, { paper: 'A5', staff: 10, keepAfter: String(blocked) })
  const boundaries = systems(revised.pages)
  expect(boundaries.some(([a, b]) => a <= blocked && b > blocked)).toBe(true)
  expect(boundaries.at(-1)[1]).toBe(18)
})

it('keeps an entire protected group intact and rejects contradictory or invalid instructions', () => {
  const score = scoreOf(6)
  const before = snapshot(score)
  expect(systems(print(score, { layout: '2', keepAfter: '1-3' }).pages)).toEqual([[1, 4], [5, 6]])
  for (const change of [{ breakAfter: '2', keepAfter: '2' }, { breakAfter: '3.5' }, { keepAfter: '6' },
    { breakAfter: '2-1' }, { font: 'url(a)' }, { textScale: 0 }, { staffGap: -1 }, { systemGap: NaN },
    { margins: { left: 170, right: 70, top: 2, bottom: 2 } }, { header: '%UNKNOWN%' }])
    expect(() => print(score, change)).toThrow()
  expect(snapshot(score)).toEqual(before)
})

it('places headers, part names and page numbers inside independent paper margins as plain text', () => {
  const score = scoreOf(7)
  const { pages, book } = print(score, {
    layout: '1', tracks: [0, 1], paper: 'A5', title: '<script>제목</script>', staff: 9,
    margins: { left: 18, right: 7, top: 9, bottom: 13 }, font: 'serif', textScale: 125,
    header: '%TITLE% · %ARTIST% · %MUSIC%', footer: '%WORDS% · %TABBER% · %TRACKS% · %PAGE%/%PAGES%',
  })
  expect(pages.length).toBeGreaterThan(1)
  const unit = book.width / 148
  for (const [i, page] of pages.entries()) {
    expect(page.getAttribute('width')).toBe('148mm')
    expect(page.getAttribute('height')).toBe('210mm')
    const header = page.querySelector('[data-page-text=header]')
    const footer = page.querySelector('[data-page-text=footer]')
    expect(header.textContent).toBe('<script>제목</script> · 연주자 · 작곡 <A> & %PAGE%')
    expect(footer.textContent).toBe('작사자 · 채보자 · Guitar · Keys · ' + (i + 1) + '/' + pages.length)
    expect(page.querySelector('script')).toBeNull()
    expect(page.querySelector('[data-page-text=number]')).toBeNull()
    expect(header.getAttribute('font-family')).toContain('Georgia')
    expect(Number(header.getAttribute('font-size'))).toBe(15)
    expect(Number(header.getAttribute('x'))).toBeCloseTo(18 * unit)
    expect(Number(header.getAttribute('y'))).toBeGreaterThan(9 * unit)
    expect(Number(footer.getAttribute('y'))).toBeLessThan(book.height - 13 * unit)
    const first = book.pages[i][0]
    expect(first.x).toBeGreaterThanOrEqual(18 * unit - 0.001)
    expect(first.x).toBeLessThan(18 * unit + 1)
    expect(first.y).toBeGreaterThan(Number(header.getAttribute('y')))
  }
})

it('lays out notation, TAB text and the next system with the selected type and spacing', () => {
  const score = scoreOf(2), before = snapshot(score)
  const base = { profile: 'score-tab', layout: '1', paper: 'A3', staffGap: 0, systemGap: 1 }
  const a = print(score, base), b = print(score, { ...base, font: 'mono', tabScale: 150, staffGap: 8, systemGap: 10 })
  const symbol = engine.model.MusicFontSymbol.SixStringTabClef
  const top = engine.model.MusicFontSymbol.NoteheadBlack
  const gap = p => glyphPositions(p, symbol)[0][1] - glyphPositions(p, top)[0][1]
  const first = groups(a.pages)[0], second = groups(b.pages)[0]
  expect(gap(second)).toBeGreaterThan(gap(first))
  expect(b.book.pages[0][1].y).toBeGreaterThan(a.book.pages[0][1].y)
  const fret = [...second.querySelectorAll('text')].find(text => text.textContent === '3')
  expect(fret.style.fontFamily).toContain('monospace')
  expect(Number.parseFloat(fret.style.fontSize)).toBeCloseTo(new engine.Settings().display.resources.tablatureFont.size * 1.5)
  expect(glyphPositions(second, top)).toHaveLength(1)
  expect(snapshot(score)).toEqual(before)
})

it('draws numbered scale degrees and rhythmic slashes in place of the staff, leaving the original readable', () => {
  const score = scoreOf(2), before = snapshot(score)
  const options = { barNumbers: false, credits: false }
  const numbered = groups(print(score, { ...options, profile: 'numbered' }).pages)[0]
  const slash = groups(print(score, { ...options, profile: 'slash' }).pages)[0]
  const symbols = engine.model.MusicFontSymbol
  for (const group of [numbered, slash]) {
    expect(glyphPositions(group, symbols.NoteheadBlack)).toHaveLength(0)
    expect(glyphPositions(group, symbols.SixStringTabClef)).toHaveLength(0)
    expect(group.textContent).not.toContain(score.title)
  }
  expect(glyphPositions(slash, symbols.NoteheadSlashHorizontalEnds)).toHaveLength(2)
  const degrees = [...numbered.querySelectorAll('text')].filter(n => n.textContent === '5')
  expect(degrees.length).toBeGreaterThanOrEqual(2)
  expect(snapshot(score)).toEqual(before)
})
