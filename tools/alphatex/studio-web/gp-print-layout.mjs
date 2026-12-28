import { renderWithBreaks } from './gp-print-breaks.mjs'
import { concertPlan } from './gp-concert.mjs'
import { appendScales, drawScales } from './gp-print-scales.mjs'
import { printEdge as edge, printStyle, printTrackNames } from './gp-print-style.mjs'
import { paperPage, scorePrintFont } from './score-print-page.mjs'

const ns = 'http://www.w3.org/2000/svg'

// alphaTab's header lists every diagram in the staff's library. For an
// excerpt, hide only the shapes that don't occur in its written measures.
function excerptDiagrams(staff, { first, last }) {
  if (!staff.chords?.size || first === 1 && last === staff.bars.length) return
  const used = new Set()
  for (const bar of staff.bars.slice(first - 1, last))
    for (const voice of bar.voices)
      for (const beat of voice.beats) if (beat.chordId) used.add(beat.chordId)
  for (const [id, chord] of staff.chords) if (!used.has(id)) chord.showDiagram = false
}

// The editor retains the score, its staff flags and its beat identities.
// Use the same model copy as alphaTab's worker, without a GP or MIDI rewrite.
function printCopy(engine, score, settings, options) {
  const { tracks, title, profiles } = options
  const converter = engine.model.JsonConverter
  const copy = converter.jsObjectToScore(converter.scoreToJsObject(score), settings)
  copy.title = title ?? score.title
  printTrackNames(engine, settings, copy, options.trackNames)
  for (const index of tracks) {
    const track = copy.tracks[index]
    if (!track?.staves.length) throw new Error('출력할 트랙의 보표를 확인하세요.')
    const profile = profiles?.[index] ?? options.profile
    if (!['source', 'score-tab', 'score', 'tab', 'numbered', 'slash'].includes(profile))
      throw new Error(track.name + ' 트랙의 보표를 선택하세요.')
    for (const staff of track.staves) {
      excerptDiagrams(staff, options)
      const fretted = staff.isStringed && !staff.isPercussion
      if (profile === 'source') {
        if (!staff.showStandardNotation && !staff.showSlash && !staff.showNumbered && !(fretted && staff.showTablature))
          throw new Error(track.name + ' 트랙에 표시할 보표가 없습니다. 오선보를 선택하세요.')
        continue
      }
      // A global Tab profile would drop a percussion or piano staff from
      // a mixed score. Select the printable staves on each part instead.
      staff.showTablature = fretted && (profile === 'score-tab' || profile === 'tab')
      staff.showNumbered = profile === 'numbered' && !staff.isPercussion
      staff.showSlash = profile === 'slash'
      staff.showStandardNotation = !staff.showNumbered && !staff.showSlash && !(profile === 'tab' && fretted)
    }
  }
  return copy
}

// alphaTab starts counting systems at zero for every excerpt. Preserve
// the break after a partly selected system and continue with the next one.
function beginAt(part, first) {
  let skip = first - 1
  for (const [i, count] of part.systemsLayout.entries()) {
    if (!Number.isInteger(count) || count <= 0)
      throw new Error('악보에 저장된 단 구성을 읽을 수 없습니다. 용지에 맞춤을 선택하세요.')
    if (skip < count) {
      part.systemsLayout = [count - skip, ...part.systemsLayout.slice(i + 1)]
      return
    }
    skip -= count
  }
  const size = part.defaultSystemsLayout
  const offset = size > 0 ? skip % size : 0
  part.systemsLayout = offset ? [size - offset] : []
}

function renderSystems(engine, score, options, settings, lineWidth, tree) {
  const { tracks, first, last, layout, barNumbers } = options
  settings.core.engine = 'svg'
  settings.core.useWorkers = false
  settings.core.enableLazyLoading = false
  const display = settings.display
  display.layoutMode = engine.LayoutMode.Page
  display.staveProfile = engine.StaveProfile.Default
  display.padding = [edge, 0]
  display.startBar = first
  display.barCount = last - first + 1
  if (layout === 'source') display.systemsLayoutMode = engine.SystemsLayoutMode.UseModelLayout
  else if (layout !== 'auto') {
    const count = Number(layout)
    if (!Number.isSafeInteger(count) || count < 1) throw new Error('한 단의 마디 수를 확인하세요.')
    display.barsPerRow = count
  }
  settings.notation.elements.set(engine.NotationElement.BarNumber, barNumbers)
  const copy = printCopy(engine, score, settings, options)
  if (options.concert) concertPlan({ tree, score }, tracks, first, last)?.(copy, engine)
  if (layout === 'source' && first > 1) beginAt(tracks.length === 1 ? copy.tracks[tracks[0]] : copy, first)
  return renderWithBreaks(engine, copy, settings, options, () => renderRows(engine, copy, tracks, settings, lineWidth))
}

function renderRows(engine, copy, tracks, settings, lineWidth) {
  const renderer = new engine.rendering.ScoreRenderer(settings)
  renderer.width = lineWidth
  const rows = []
  let failure, complete = false
  renderer.error.on(error => { failure = error })
  renderer.partialRenderFinished.on(row => rows.push(row))
  renderer.renderFinished.on(() => { complete = true })
  try {
    renderer.renderScore(copy, tracks)
    if (failure) throw failure
    if (!complete) throw new Error('악보 조판이 끝나지 않았습니다.')
    // A forced bar count can make the fixed parts of a line wider than
    // the requested viewport. Include the final bar line when fitting it.
    let system = 0
    return rows.map(row => {
      if (row.firstMasterBarIndex === -1) return row
      const end = renderer.boundsLookup.staffSystems[system++]?.bars.at(-1)?.realBounds
      if (!end) throw new Error((row.firstMasterBarIndex + 1) + '마디의 보표 위치를 확인할 수 없습니다.')
      return { ...row, width: Math.max(row.width, Math.round(end.x + end.w + edge)) }
    })
  } finally {
    renderer.destroy()
  }
}

// alphaTab's page layout emits one vector drawing per complete system,
// plus drawings for the title, tuning, chord diagrams, credits and imprint.
// Keep front and back matter next to their music, even at a page break.
function systemsOf(rows, first, last) {
  const systems = [], heading = []
  let next = first - 1
  for (const row of rows) {
    if (typeof row.renderResult !== 'string' || !row.renderResult || !(row.height > 0) ||
        !Number.isFinite(row.width) || !Number.isFinite(row.height))
      throw new Error('악보에 그릴 수 없는 단이 있습니다.')
    if (row.firstMasterBarIndex === -1) {
      if (systems.length) systems.at(-1).rows.push(row)
      else heading.push(row)
      continue
    }
    if (row.firstMasterBarIndex !== next || row.lastMasterBarIndex < next || row.lastMasterBarIndex >= last)
      throw new Error((next + 1) + '마디부터 인쇄할 순서를 확인할 수 없습니다.')
    systems.push({ rows: [...heading, row], first: next + 1, last: row.lastMasterBarIndex + 1 })
    heading.length = 0
    next = row.lastMasterBarIndex + 1
  }
  if (next !== last) throw new Error((next + 1) + '마디부터 악보가 그려지지 않았습니다.')
  return systems
}

export function gpPrintLayout(engine, score, options, tree) {
  const { first, last, tracks } = options
  if (!tracks.length) throw new Error('트랙을 하나 이상 고르세요.')
  if (tracks.some(i => !Number.isInteger(i) || !score.tracks[i]) || new Set(tracks).size !== tracks.length)
    throw new Error('출력할 트랙을 다시 선택하세요.')
  if (!Number.isInteger(first) || !Number.isInteger(last) || first < 1 || last > score.masterBars.length || first > last)
    throw new Error('1~' + score.masterBars.length + '마디 사이에서 시작과 끝을 선택하세요.')
  const settings = new engine.Settings()
  const style = printStyle(engine, score, options, settings)
  const { left, top, text, lineWidth, available } = style
  const rows = renderSystems(engine, score, options, settings, lineWidth, tree)
  const pages = [[]]
  let y = 0, reduced = false
  for (const system of systemsOf(rows, first, last)) {
    const h = system.rows.reduce((sum, row) => sum + row.height, 0)
    const w = system.rows.reduce((max, row) => Math.max(max, row.width), lineWidth)
    const scale = Math.min(1, available / h, lineWidth / w)
    if (scale < 1) reduced = true
    if (y && y + h * scale > available) {
      pages.push([])
      y = 0
    }
    pages.at(-1).push({ ...system, x: left + (lineWidth - w * scale) / 2, y: top + text.top + y, scale })
    y += h * scale
  }
  const book = { ...style, pages, reduced, scorePages: pages.length, diagramCount: 0 }
  if (options.scales) appendScales(tree, score, options, book)
  return book
}

function add(parent, tag, attributes) {
  const node = document.createElementNS(ns, tag)
  for (const [key, value] of Object.entries(attributes)) node.setAttribute(key, String(value))
  parent.append(node)
  return node
}

const shapes = new Set(['g', 'text', 'rect', 'path'])
const geometry = new Set(['x', 'y', 'width', 'height', 'd', 'transform', 'text-anchor', 'stroke-width'])
const ink = /^(?:#[a-f\d]{6}|rgba\([\d.,\s]+\)|transparent|none)$/iu

// Copy only the vector primitives emitted by alphaTab's CssFontSvgCanvas.
// A standalone download cannot rely on the Dashboard stylesheet. In
// particular, a small note's percentage size is relative to the music font.
function drawing(parent, raw, fontSize) {
  const svg = new DOMParser().parseFromString(raw, 'image/svg+xml').documentElement
  if (svg?.localName !== 'svg' || svg.querySelector('parsererror')) throw new Error('악보 그림을 읽지 못했습니다.')
  function append(source, target) {
    if (source.namespaceURI !== ns || !shapes.has(source.localName)) throw new Error('지원하지 않는 악보 그림입니다.')
    const el = add(target, source.localName, {})
    for (const { name, value } of source.attributes) {
      if (geometry.has(name) || (name === 'fill' || name === 'stroke') && ink.test(value)) el.setAttribute(name, value)
    }
    if (source.getAttribute('class') === 'at') {
      el.setAttribute('font-family', scorePrintFont)
      el.setAttribute('font-size', String(fontSize))
    }
    if (source.hasAttribute('style')) {
      const css = source.style
      if (css.stroke === 'none') el.setAttribute('stroke', 'none')
      if (css.fill === 'none') el.setAttribute('fill', 'none')
      if (css.font) el.style.font = css.font
      if (css.fontSize) el.style.fontSize = css.fontSize
      const baseline = css.getPropertyValue('dominant-baseline')
      if (baseline) el.setAttribute('dominant-baseline', baseline)
    }
    if (source.localName === 'text') el.textContent = source.textContent
    else for (const child of source.children) append(child, el)
  }
  for (const child of svg.children) append(child, parent)
}

function pageLabels(sheet, book, index) {
  const { text, left, top, height, bottom, lineWidth } = book
  const { header, footer, number } = text.labels(index + 1, book.pages.length)
  const y = height - bottom - edge
  const reserved = number ? Math.min(lineWidth / 2, (number.length + 1) * text.size) : 0
  function label(part, value, x, y, room, anchor = 'start') {
    if (!value.trim()) return
    const node = add(sheet, 'text', { x, y, 'data-page-text': part, 'font-family': text.family,
      'font-size': text.size, 'text-anchor': anchor })
    node.textContent = value
    if (value.length * text.size > room) {
      node.setAttribute('textLength', String(room))
      node.setAttribute('lengthAdjust', 'spacingAndGlyphs')
    }
  }
  label('header', header, left, top + text.size, lineWidth)
  label('footer', footer, left, y, lineWidth - reserved)
  label('number', number, left + lineWidth, y, reserved, 'end')
}

export function gpPrintPage(book, { tracks, title }, index) {
  const sheet = paperPage(book, title, index)
  sheet.setAttribute('font-family', book.text.family)
  sheet.dataset.tracks = tracks.join(' ')
  if (index >= book.scorePages) drawScales(sheet, book, book.pages[index], add)
  else for (const system of book.pages[index]) {
    const block = add(sheet, 'g', {
      transform: 'translate(' + system.x + ' ' + system.y + ') scale(' + system.scale + ')',
      'data-first-bar': system.first, 'data-last-bar': system.last,
    })
    let offset = 0
    for (const row of system.rows) {
      const group = add(block, 'g', { transform: 'translate(0 ' + offset + ')' })
      drawing(group, row.renderResult, book.fontSize)
      offset += row.height
    }
  }
  pageLabels(sheet, book, index)
  return sheet
}
