import { stringName } from './ascii-tab-values.mjs'
import { beatSpan, beforeBeat, isBeatRange } from './gp-beat-selection.mjs'
import { makeOption } from './gp-option.mjs'
import { diagramDraft } from './gp-diagram-drafts.mjs'
import { atDiagram, checkedDiagram, maxDiagramFrets, maxLabel, pointId, setDiagram, symbols } from './gp-scale-data.mjs'
import { scaleFile, scalePicture } from './gp-scale-svg.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'
import { integer } from './gp-tree.mjs'
import { fretsOf, scaleNames, scaleOf, tonics } from './harmony.mjs'
import { downloadBlob } from './score-download.mjs'
import { selectScale } from './scale-finder-panel.mjs'

const base = { symbol: 'dot', fill: '#214676', ink: '#ffffff' }
const root = { symbol: 'diamond', fill: '#aa3423', ink: '#ffffff' }
const regularWidth = 7

function controls(host) {
  const panel = document.createElement('div')
  panel.className = 'ms-gp-scale'
  panel.innerHTML = `
    <fieldset><legend>이 박의 음계도</legend>
      <label>이름<input data-scale="name" maxlength="80"></label>
      <label>첫 프렛<input data-scale="first" type="number" min="0"></label>
      <label>표시할 칸<input data-scale="frets" type="number" min="1"></label>
      <label>세로로 보기<input data-scale="vertical" type="checkbox"></label>
      <label>프렛 위치점<input data-scale="markers" type="checkbox"></label>
      <div data-scale="preview"></div>
      <output data-scale="status" role="status"></output>
      <button data-scale="save" class="ms-primary">이 박에 적용</button>
      <button data-scale="export">SVG 저장</button><button data-scale="remove">박에서 지우기</button>
    </fieldset>
    <fieldset><legend>지판에 표시하기</legend>
      <label>으뜸음<select data-scale="tonic"></select></label>
      <label>음계<select data-scale="scale"></select></label>
      <button data-scale="populate">음계로 채우기</button><button data-scale="selected">선택한 음 가져오기</button>
      <button data-scale="trim" hidden>범위 밖 점 지우기</button><button data-scale="reset">비우기</button>
    </fieldset>
    <fieldset><legend data-scale="active">누를 곳의 모양</legend>
      <label>모양<select data-scale="symbol"></select></label>
      <label>색<input type="color" data-scale="fill"></label>
      <label>표시할 글자<input data-scale="text" placeholder="기본은 음 이름" maxlength="6"></label>
      <label>글자 색<input type="color" data-scale="ink"></label>
      <button data-scale="drop">선택한 점 지우기</button>
      <p>지판에서 누르면 점을 찍거나 고릅니다. 두 번 누르면 지웁니다. 방향키와 Enter, Delete도 쓸 수 있습니다.</p>
      <p>음계도는 GP 사본에서 Studio로 다시 엽니다. 악보 파일의 음표와 소리는 바뀌지 않습니다.</p>
    </fieldset>`
  host.append(panel)
  return { panel, ...Object.fromEntries([...panel.querySelectorAll('[data-scale]')].map(el => [el.dataset.scale, el])) }
}

export function selectedFrets(staff, pos) {
  const single = !isBeatRange(pos) && (pos.anchor === undefined || pos.anchor === pos.bar)
  const { start, end } = isBeatRange(pos) ? beatSpan(pos)
    : single ? { start: pos, end: pos }
      : { start: { bar: Math.min(pos.bar, pos.anchor), beat: 0 }, end: { bar: Math.max(pos.bar, pos.anchor), beat: Infinity } }
  const positions = new Map()
  for (let bar = start.bar; bar <= end.bar; bar++) {
    const beats = staff.bars[bar].voices[pos.voice]?.beats ?? []
    for (const [beat, item] of beats.entries()) {
      if (beforeBeat({ bar, beat }, start) || beforeBeat(end, { bar, beat })) continue
      for (const note of item.notes) {
        if (!note.isStringed || note.isDead || note.fret < 0) continue
        const point = { string: staff.tuning.length + 1 - note.string, fret: note.fret }
        positions.set(pointId(point), point)
      }
    }
  }
  return [...positions.values()]
}

function frame(positions, total) {
  let first = total - 1, last = 0
  for (const p of positions) {
    first = Math.min(p.fret, first)
    last = Math.max(p.fret, last)
  }
  const frets = Math.min(total, maxDiagramFrets, Math.max(regularWidth, last - first + 1))
  return { first: last < frets ? 0 : Math.min(first, total - frets), frets }
}

export function scaleTools(context) {
  const { host, tree, score, pos, place, apply } = context
  let instrument
  try {
    instrument = writtenInstrument(tree, score, pos)
    if (!instrument || place.bar.simileMark) throw new Error('프렛이 있는 악기에서 반복 기호가 없는 마디를 고르세요.')
  } catch (error) {
    const message = document.createElement('p')
    message.textContent = error.message
    host.append(message)
    diagramDraft(context, 'scale')
    return
  }
  const { tuning, capo, frets } = instrument, strings = tuning.length, total = frets - capo + 1
  const name = p => stringName(tuning[p.string - 1] + capo + p.fret)
  const saved = atDiagram(tree, score, pos)
  const picked = selectedFrets(place.staff, pos)
  const range = saved ?? frame(picked, total)
  const section = tree.harmony.get(place.master)
  const ui = controls(host)
  const styled = p => ({ ...base, ...p, text: name(p) })
  let points = new Map((saved?.points ?? picked.map(styled)).map(p => [pointId(p), p]))
  let current
  ui.name.value = saved?.name ?? (pos.bar + 1) + '마디 ' + (pos.beat + 1) + '번째 박'
  ui.first.value = String(range.first)
  ui.first.max = String(total - 1)
  ui.frets.value = String(range.frets)
  ui.frets.max = String(Math.min(total, maxDiagramFrets))
  ui.markers.checked = saved?.markers ?? true
  ui.vertical.checked = saved?.vertical ?? false
  ui.tonic.append(...tonics.map(t => makeOption(t, t)))
  ui.scale.append(...scaleNames.map(s => makeOption(s, s)))
  ui.tonic.value = section?.tonic ?? 'C'
  selectScale(ui.scale, section?.scale ?? 'major')
  ui.symbol.append(...Object.entries(symbols).map(([key, label]) => makeOption(label, key)))
  ui.remove.disabled = !saved
  ui.selected.disabled = !picked.length
  function status(message, warning = false) {
    ui.status.textContent = message
    ui.status.classList.toggle('is-error', warning)
  }
  function protect(action) {
    return () => {
      try { action() }
      catch (error) { status(error.message, true) }
    }
  }
  function bounds() {
    const first = integer(ui.first.valueAsNumber, 0, total - 1, '첫 프렛')
    const frets = integer(ui.frets.valueAsNumber, 1, Math.min(maxDiagramFrets, total - first), '표시할 칸')
    return { first, frets, contains: p => p.fret >= first && p.fret < first + frets }
  }
  function read(preview = false) {
    if (!preview && [...ui.text.value].length > maxLabel) throw new Error('글자는 세 자까지 적을 수 있습니다.')
    const { first, frets, contains } = bounds()
    const visible = [...points.values()].filter(contains)
    if (!preview && visible.length !== points.size) throw new Error('범위 밖의 점을 지우거나 표시할 프렛을 조절하세요.')
    return checkedDiagram({ name: ui.name.value, strings, first, frets, vertical: ui.vertical.checked,
      markers: ui.markers.checked, points: visible })
  }
  function select(id) {
    current = id
    const point = points.get(id)
    ui.drop.disabled = !point
    ui.active.textContent = point ? point.string + '번 줄 · ' + point.fret + '프렛' : '누를 곳의 모양'
    for (const key of ['ink', 'fill', 'symbol', 'text']) ui[key].value = (point ?? base)[key] ?? ''
  }
  function paint(focus) {
    const diagram = read(true)
    const outside = points.size - diagram.points.length
    ui.trim.hidden = !outside
    status(diagram.points.length + '개 표시' + (outside ? ' · 범위 밖 ' + outside + '개' : ''), !!outside)
    const left = ui.preview.scrollLeft, top = ui.preview.scrollTop
    const svg = scalePicture(diagram, { active: current, name, pick })
    ui.preview.replaceChildren(svg)
    ui.preview.scrollLeft = left
    ui.preview.scrollTop = top
    if (focus) svg.querySelector('[data-point="' + focus + '"]')?.focus({ preventScroll: true })
  }
  const appearance = () => ({ symbol: ui.symbol.value, fill: ui.fill.value, ink: ui.ink.value })
  function pick(place, remove, focus) {
    protect(() => {
      const id = pointId(place)
      if (remove) {
        points.delete(id)
        select()
      } else {
        if (!points.has(id)) points.set(id, { ...place, ...appearance(), text: current ? name(place) : ui.text.value || name(place) })
        select(id)
      }
      paint(focus ? id : null)
    })()
  }
  for (const key of ['fill', 'ink', 'symbol', 'text']) ui[key].oninput = protect(() => {
    if ([...ui.text.value].length > maxLabel) throw new Error('글자는 세 자까지 적을 수 있습니다.')
    if (current) {
      points.set(current, { ...points.get(current), ...appearance(), text: ui.text.value })
      paint()
    }
  })
  for (const key of ['first', 'frets', 'vertical', 'markers', 'name']) ui[key].onchange = protect(() => {
    if (current && !bounds().contains(points.get(current))) select()
    paint()
  })
  function replace(list) {
    points = new Map(list.map(p => [pointId(p), p]))
    select()
    paint()
  }
  ui.selected.onclick = protect(() => {
    const { first, frets } = frame(picked, total)
    ui.first.value = String(first)
    ui.frets.value = String(frets)
    replace(picked.map(styled))
  })
  ui.populate.onclick = protect(() => {
    const scale = scaleOf({ tonic: ui.tonic.value, scale: ui.scale.value })
    const { contains } = bounds()
    const tones = new Map(scale.notes.map(note => [note.pc, note]))
    ui.name.value = scale.tonic + ' ' + scale.scale
    replace(fretsOf(instrument).filter(contains).flatMap(({ string, fret, pitch }) => {
      const tone = tones.get(pitch % 12)
      return tone ? [{ string, fret, text: tone.name, ...((tone === scale.notes[0]) ? root : base) }] : []
    }))
  })
  ui.reset.onclick = protect(() => replace([]))
  ui.trim.onclick = protect(() => replace(read(true).points))
  ui.drop.onclick = protect(() => { points.delete(current); select(); paint() })
  ui.remove.onclick = () => apply(setDiagram(pos, null))
  ui.export.onclick = protect(() => {
    const diagram = read()
    downloadBlob(scaleFile(diagram), diagram.name + '.svg')
  })
  select()
  protect(paint)()
  const save = diagramDraft(context, 'scale', {
    panel: ui.panel, instrument,
    read() {
      // The preview omits points outside the window. A draft must retain
      // them and raw field values, even halfway through an invalid edit.
      const style = { ...appearance(), text: ui.text.value }
      const selected = points.get(current)
      const original = selected ? { ...selected, fill: selected.fill.toLowerCase(), ink: selected.ink.toLowerCase() }
        : { ...base, text: '' }
      const brush = Object.keys(style).some(k => style[k] !== original[k]) ? style : null
      const all = [...points.values()].map(({ string, fret, symbol, fill, ink, text }) =>
        ({ string, fret, symbol, fill, ink, text })).sort((a, b) => a.string - b.string || a.fret - b.fret)
      return { current, value: {
        name: ui.name.value, first: ui.first.value, frets: ui.frets.value,
        vertical: ui.vertical.checked, markers: ui.markers.checked,
        tonic: ui.tonic.value, scale: ui.scale.value, points: all, brush,
      } }
    },
    load({ value, current: active }) {
      for (const key of ['name', 'first', 'frets', 'tonic']) ui[key].value = value[key]
      selectScale(ui.scale, value.scale)
      for (const key of ['vertical', 'markers']) ui[key].checked = value[key]
      points = new Map(value.points.map(p => [pointId(p), p]))
      select(active)
      if (value.brush) for (const [key, input] of Object.entries(value.brush)) ui[key].value = input
      ui.preview.replaceChildren()
      protect(() => {
        paint()
        if ([...ui.text.value].length > maxLabel) throw new Error('글자는 세 자까지 적을 수 있습니다.')
      })()
    },
  })
  ui.save.onclick = protect(() => save(setDiagram(pos, read())))
}

// Separate the diagrams from the renderer's coordinates, so a long
// horizontal neck cannot cover lyrics or a voice on the next system.
export function showDiagrams(host, { tree, score }, pos, choose) {
  const cards = []
  const bar = score.tracks[pos.track].staves[pos.staff].bars[pos.bar]
  if (tree.diagrams.size) for (const voice of bar.voices) for (const beat of voice.beats) {
    const target = { ...pos, voice: voice.index, beat: beat.index, note: 0 }
    const diagram = atDiagram(tree, score, target)
    if (!diagram) continue
    const card = document.createElement('button'), label = document.createElement('span')
    const here = pos.voice === target.voice && pos.beat === target.beat
    label.textContent = (pos.bar + 1) + '마디\n' + (target.voice + 1) + '성부\n' + (target.beat + 1) + '번째 박'
    card.setAttribute('aria-current', String(here))
    card.title = diagram.name
    card.append(scalePicture(diagram), label)
    card.onclick = () => choose({ voice: target.voice, beat: target.beat, note: 0 })
    cards.push(card)
  }
  host.hidden = !cards.length
  host.replaceChildren(...cards)
  const current = host.querySelector('[aria-current=true]')
  if (current && current.offsetLeft + current.offsetWidth > host.scrollLeft + host.clientWidth)
    host.scrollLeft = current.offsetLeft + current.offsetWidth - host.clientWidth
  else if (current && current.offsetLeft < host.scrollLeft) host.scrollLeft = current.offsetLeft
}
