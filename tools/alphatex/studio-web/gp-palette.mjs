import { paletteActions } from './gp-palette-actions.mjs'
import { durations } from './gp-rhythm.mjs'

// Bravura anchors a note at its head, a clef at the staff line, and
// dynamics at the baseline. Give each symbol its own position in the icon.
const glyph = (code, size, y, x = 16) =>
  '<text x="' + x + '" y="' + y + '" font-size="' + size + '" text-anchor="middle">' + String.fromCodePoint(code) + '</text>'
const path = d => '<path d="' + d + '" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>'
const dot = (x, y = 16) => '<circle cx="' + x + '" cy="' + y + '" r="2.1"/>'
const mirror = body => '<g transform="translate(32 0) scale(-1 1)">' + body + '</g>'
const flip = body => '<g transform="translate(0 32) scale(1 -1)">' + body + '</g>'
const words = {
  voice1: '1', voice2: '2', voice3: '3', voice4: '4',
  panelText: '가사', panelChord: '코드', panelCompose: '작곡', panelScale: '음계', panelNotes: '음표',
  panelPassage: '성부', PalmMuted: 'P.M.', LetRing: 'let\nring', HopoOrigin: 'H/P', Tapped: 'T', Slapped: 'slap', Popped: 'pop',
}

function drawings(font) {
  const note = glyph(font.NoteQuarterUp, 21, 25, 10)
  const plus = path('M19 16H29M24 11V21'), minus = path('M19 16H29')
  const bar = path('M4 6V26M28 6V26M4 8H28M4 24H28')
  const insert = path('M3 6V26M15 6V26M3 8H15M3 24H15') + plus
  const repeat = path('M13 5V27') + '<rect x="6" y="4" width="4" height="24"/>' + dot(21, 12) + dot(21, 20)
  const hairpin = path('M28 9L4 16L28 23')
  const slide = path('M11 19L21 13') + glyph(font.NoteheadBlack, 21, 21, 7) + glyph(font.NoteheadBlack, 21, 11, 25)
  const arrow = path('M11 11L16 5L21 11')
  const brush = arrow + path('M16 6V27')
  const arpeggio = arrow + path('M16 6Q11 9 16 12T16 18T16 24Q18 26 16 28')
  const stem = path('M20 5V24') + glyph(font.NoteheadBlack, 28, 24, 16)
  const beams = path('M9 24V8L26 5V21') + glyph(font.NoteheadBlack, 22, 24, 6) + glyph(font.NoteheadBlack, 22, 21, 23)
  const group = number => path('M4 19V12H9M23 12H28V19') + glyph(number, 23, 15)
  const pictures = {
    dot: dot(16), doubleDot: dot(12) + dot(20), tripleDot: dot(8) + dot(16) + dot(24),
    triplet: group(font.TimeSig3), quintuplet: group(font.TimeSig5), septuplet: group(font.TimeSig7),
    tie: glyph(font.NoteQuarterUp, 18, 18, 8) + glyph(font.NoteQuarterUp, 18, 18, 24) + path('M8 23Q16 31 24 23'),
    rest: glyph(font.RestQuarter, 28, 16),
    deleteNote: note + path('M20 12L28 20M28 12L20 20'),
    panelPerformance: path('M4 14V18M9 9V23M14 4V28M19 10V22M24 7V25M29 14V18'),
    addBeat: note + plus, copyBeat: note + glyph(font.NoteQuarterUp, 21, 20, 22), deleteBeat: note + minus,
    AntiAccent: path('M9 7Q2 16 9 25M23 7Q30 16 23 25') + glyph(font.NoteheadBlack, 28, 16),
    Accent: path('M7 10L26 16L7 22'), Staccato: glyph(font.NoteQuarterUp, 17, 26) + dot(16, 5), Muted: glyph(font.NoteheadXBlack, 44, 16),
    Vibrato: path('M3 16Q6 8 9 16T15 16T21 16T27 16L29 13'),
    shiftSlide: slide, legatoSlide: slide + path('M6 15Q10 4 23 5'),
    HarmonicType: glyph(font.NoteheadDiamondWhite, 42, 16), heavyAccent: path('M9 23L16 6L23 23'),
    panelEffects: path('M5 25Q22 25 22 5M17 11L22 5L27 11'),
    crescendo: hairpin, decrescendo: mirror(hairpin),
    PickStrokeUp: glyph(font.StringsUpBow, 32, 20), PickStrokeDown: glyph(font.StringsDownBow, 32, 20),
    BrushUp: brush, BrushDown: flip(brush), ArpeggioUp: arpeggio, ArpeggioDown: flip(arpeggio),
    insertBeforeBar: mirror(insert), insertBar: insert, deleteBar: bar + path('M11 16H21'),
    copyBar: path('M5 21V6H23V10M10 12H28V26H10Z'),
    panelMeasures: glyph(font.TimeSig4, 24, 9) + glyph(font.TimeSig4, 24, 23),
    repeatStart: repeat, repeatEnd: mirror(repeat), doubleBar: path('M13 5V27M19 5V27'),
    panelRange: path('M4 6V26M28 6V26M8 16H24M12 12L8 16L12 20M20 12L24 16L20 20'),
    slash: glyph(font.NoteheadSlashHorizontalEnds, 32, 16),
    stemUp: stem, stemDown: flip(mirror(stem)), stemInvert: path('M10 23V5M6 9L10 5L14 9M22 9V27M18 23L22 27L26 23'),
    beamJoin: beams + path('M9 10L26 7'),
    beamSplit: path('M9 24V8L14 7M21 6L26 5V21') + glyph(font.NoteheadBlack, 22, 24, 6) + glyph(font.NoteheadBlack, 22, 21, 23),
    beamSecondary: beams + path('M9 13L14 12M21 11L26 10'),
    panelNotation: [6, 11, 16, 21, 26].map(y => path('M4 ' + y + 'H28')).join('') + glyph(font.NoteheadBlack, 32, 19),
  }
  // SMuFL individual notes are ordered in up/down pairs after the whole note.
  const sizes = [36, 25, 25, 25, 24, 22, 19, 17, 15]
  Object.keys(durations).forEach((id, i) => {
    pictures['duration' + id] = glyph(i ? 0xe1d3 + (i - 1) * 2 : 0xe1d2, sizes[i], i ? 26 : 16)
  })
  const dynamics = { PPP: font.DynamicPPP, PP: font.DynamicPP, P: font.DynamicPiano, MP: font.DynamicMP,
    MF: font.DynamicMF, F: font.DynamicForte, FF: font.DynamicFF, FFF: font.DynamicFFF }
  for (const [sign, code] of Object.entries(dynamics))
    pictures['dynamic' + sign] = glyph(code, [0, 36, 30, 23][sign.length], 20)
  return pictures
}

function drawButton(doc, id, pictures) {
  const button = doc.createElement('button')
  button.type = 'button'
  button.dataset.palette = id
  button.tabIndex = -1
  if (Object.hasOwn(words, id)) {
    button.textContent = words[id]
    if (['voice1', 'voice2', 'voice3', 'voice4'].includes(id)) button.className = 'is-voice'
    else if (['PalmMuted', 'LetRing', 'HopoOrigin', 'Tapped', 'Slapped', 'Popped'].includes(id))
      button.className = 'is-technique'
  } else {
    if (!Object.hasOwn(pictures, id)) throw new Error('기보 도구의 기호를 찾을 수 없습니다.')
    button.innerHTML = '<svg aria-hidden="true" focusable="false" viewBox="0 0 32 32">' + pictures[id] + '</svg>'
  }
  return button
}

export function editingPalette(host, api) {
  const doc = host.ownerDocument, pictures = drawings(api.engine.model.MusicFontSymbol)
  const buttons = new Map(), sections = []
  let actions = new Map(), tab, part, destroyed = false
  host.setAttribute('role', 'toolbar')
  if (!host.hasAttribute('aria-label')) host.setAttribute('aria-label', '편집 팔레트')
  const horizontal = () => host.classList.contains('is-horizontal')
  const orient = () => host.setAttribute('aria-orientation', horizontal() ? 'horizontal' : 'vertical')
  const observer = new MutationObserver(orient)
  observer.observe(host, { attributes: true, attributeFilter: ['class'] })
  orient()

  function mount(groups) {
    for (const { label, items } of groups) {
      const section = doc.createElement('div')
      section.className = 'ms-gp-palette-set'
      section.setAttribute('role', 'group')
      section.innerHTML = '<div aria-hidden="true"><span></span><small></small></div><div></div>'
      const [heading, grid] = section.children
      heading.firstChild.textContent = label
      for (const { id } of items) {
        const button = drawButton(doc, id, pictures)
        buttons.set(id, button)
        grid.append(button)
      }
      host.append(section)
      sections.push({ section, scope: heading.lastChild })
    }
  }

  function visit(button) {
    if (tab === button) return
    if (tab) tab.tabIndex = -1
    tab = button
    tab.tabIndex = 0
  }
  function update(current, pos) {
    if (destroyed) return
    const groups = paletteActions(current, pos, api)
    const selected = pos.selected !== false
    part = current.tree.parts.get(current.tree.order[pos.track])
    if (!sections.length) mount(groups)
    const focused = doc.activeElement, fresh = new Map()
    for (const [index, group] of groups.entries()) {
      const { section, scope } = sections[index]
      const target = selected ? group.scope : ''
      const name = group.label + (target ? ' · ' + target : '')
      if (section.getAttribute('aria-label') !== name) section.setAttribute('aria-label', name)
      section.classList.toggle('is-range', selected && group.multiple)
      if (scope.textContent !== target) scope.textContent = target
      for (const item of group.items) {
        const button = buttons.get(item.id)
        fresh.set(button, item)
        const reason = selected ? item.reason : '악보 선택 필요'
        const title = item.label + (reason ? ' · ' + reason : '')
        if (button.title !== title) button.title = title
        if (button.getAttribute('aria-label') !== item.label) button.setAttribute('aria-label', item.label)
        if (button.disabled !== !!reason) button.disabled = !!reason
        if (!selected || item.on === undefined) button.removeAttribute('aria-pressed')
        else if (button.getAttribute('aria-pressed') !== String(item.on))
          button.setAttribute('aria-pressed', String(item.on))
      }
    }
    actions = fresh
    if (!selected) return
    if (!tab || tab.disabled) {
      const all = [...buttons.values()], start = all.indexOf(tab) + 1
      visit(all.slice(start).find(button => !button.disabled) ?? all.findLast(button => !button.disabled))
      if (actions.has(focused)) tab.focus()
    }
  }
  const target = event => event.target.closest('button[data-palette]')
  function press(event) {
    const button = target(event)
    if (button && event.button === 0) event.preventDefault()
  }
  function activate(event) {
    const button = target(event)
    if (!actions.has(button) || button.disabled || host.inert || host.hidden) return
    const keyboard = event.detail === 0 && doc.activeElement === button
    const instrument = part
    let opening = false
    try {
      // Committing a fret can replace the snapshot and move the cursor.
      // Resolve the action again against the synchronous update.
      if (!api.commit() || destroyed || host.inert || host.hidden || button.disabled) return
      if (part !== instrument) throw new Error('트랙이 바뀌었습니다. 기호를 다시 선택하세요.')
      const action = actions.get(button)
      action.run()
      opening = action.panel
    } catch (error) { api.fail(error) }
    finally { if (!destroyed && !keyboard && !opening) api.focus() }
  }
  function move(event) {
    const button = target(event)
    if (!button || event.isComposing || event.altKey || event.ctrlKey || event.metaKey) return
    const keys = ['ArrowDown', 'ArrowUp', 'ArrowRight', 'ArrowLeft', 'Home', 'End', 'Escape']
    if (!keys.includes(event.key)) return
    event.preventDefault()
    event.stopPropagation()
    if (event.key === 'Escape') { api.focus(); return }
    const list = [...buttons.values()]
    const columns = horizontal() ? 1 : 4
    const rows = horizontal() ? Number(getComputedStyle(button.parentElement).getPropertyValue('--gp-palette-rows')) || 1 : 1
    const jump = { ArrowDown: columns, ArrowUp: -columns, ArrowRight: rows, ArrowLeft: -rows }
    const direction = event.key === 'End' || jump[event.key] < 0 ? -1 : 1
    let index = event.key === 'Home' ? 0 : event.key === 'End' ? list.length - 1 : list.indexOf(button) + jump[event.key]
    while (list[index]?.disabled) index += direction
    list[index]?.focus()
  }
  function track(event) {
    const button = target(event)
    if (button) visit(button)
  }
  const listeners = { mousedown: press, click: activate, keydown: move, focusin: track }
  for (const [event, fn] of Object.entries(listeners)) host.addEventListener(event, fn)
  function destroy() {
    destroyed = true
    observer.disconnect()
    for (const [event, fn] of Object.entries(listeners)) host.removeEventListener(event, fn)
    for (const { section } of sections) section.remove()
    sections.length = 0
    actions.clear()
    buttons.clear()
    tab = part = undefined
  }
  return { update, destroy }
}
