import { chordBoard } from './chord-board.mjs'
import { degreeFields } from './chord-degree-fields.mjs'
import { chordBody } from './chord-formula.mjs'
import { chordRequest, chordShapes, fretSequence, inspectShape } from './chord-shapes.mjs'
import { chordSuffixes, readChord, tonics } from './harmony.mjs'
import { pitchName } from './piano-roll.mjs'
import { makeOption } from './gp-option.mjs'
import { diagramDraft } from './gp-diagram-drafts.mjs'
import { chordFingers, linkChord, setChord } from './gp-chord.mjs'
import { beatPositions, checkWindow, diagramInstrument, fingerGroups, fingerNames, fretRows,
  notesFor, positionsOf, startFret, suggestedFingers } from './gp-chord-shape.mjs'

const inversion = i => i < 0 ? '별도 베이스' : i ? i + '전위' : '기본형'
const names = tonics.map(name => readChord(name).notes[0])

function controls(host) {
  const panel = document.createElement('section')
  panel.className = 'ms-gp-chord'
  panel.innerHTML = `
    <fieldset>
      <legend>이 박의 코드</legend>
      <label>코드 이름<input data-gp-chord="name" placeholder="Dm7 또는 G/B" autocomplete="off"></label>
      <label hidden>읽지 못한 운지 교체 허용<input type="checkbox" data-gp-chord="replace"></label>
      <button type="button" data-gp-chord="search">운지 찾기</button>
      <button type="button" data-gp-chord="preview" disabled>운지 듣기</button>
      <button type="button" class="ms-primary" data-gp-chord="save">이 박에 적용</button>
      <button type="button" data-gp-chord="remove">이 박에서 지우기</button>
      <p>연주할 음표는 그대로 두고 기호만 바꿉니다.</p>
      <output data-gp-chord="notice" role="status"></output>
    </fieldset>
    <fieldset data-gp-chord="find">
      <legend>다른 모양 찾기</legend>
      <label>근음<select data-gp-chord="root"></select></label>
      <label>종류<select data-gp-chord="quality"></select></label>
      <label>베이스<select data-gp-chord="bass"></select></label>
      <details data-gp-chord="degrees"></details>
      <div class="ms-gp-flags" data-gp-chord="tones" role="group" aria-label="포함할 구성음"></div>
      <div class="ms-gp-chord-checks">
        <label><input type="checkbox" data-gp-chord="open" checked>개방현</label>
        <label><input type="checkbox" data-gp-chord="double" checked>옥타브 중복</label>
      </div>
      <label>마지막 줄부터<select data-gp-chord="choices" aria-label="운지 후보"></select></label>
    </fieldset>
    <fieldset data-gp-chord="diagram">
      <legend>직접 운지</legend>
      <button type="button" data-gp-chord="read">이 박의 음표에서 읽기</button>
      <button type="button" data-gp-chord="empty">이름만 남기기</button>
      <p data-gp-chord="tuning"></p>
      <label>첫 프렛<input type="number" data-gp-chord="first" value="1" min="1" step="1"></label>
      <div class="ms-chord-scroll">
        <div data-gp-chord="board" class="ms-chord-board" role="group" aria-label="코드 운지표"></div>
      </div>
      <output data-gp-chord="analysis" aria-live="polite"></output>
      <button type="button" data-gp-chord="adopt">분석한 이름 쓰기</button>
      <details data-gp-chord="hand">
        <summary>손가락과 바레</summary>
        <p>같은 프렛에서 같은 손가락을 고르면 바레가 됩니다.</p>
        <p>손가락 번호는 GP 파일에 기록합니다. 악보 미리보기에는 번호가 나오지 않습니다.</p>
        <div data-gp-chord="fingers"></div>
        <button type="button" data-gp-chord="suggest">손가락 자동 배치</button>
      </details>
      <div class="ms-gp-chord-checks">
        <label><input type="checkbox" data-gp-chord="showName" checked>이름</label>
        <label><input type="checkbox" data-gp-chord="showDiagram">도표</label>
        <label><input type="checkbox" data-gp-chord="showFingering">손가락 번호</label>
      </div>
    </fieldset>
    <fieldset data-gp-chord="library">
      <legend>이 보표에 저장된 코드</legend>
      <label>도표 목록<select data-gp-chord="saved"></select></label>
      <button type="button" data-gp-chord="link">선택한 도표 연결</button>
    </fieldset>`
  host.append(panel)
  const ui = { panel }
  for (const node of panel.querySelectorAll('[data-gp-chord]')) {
    const key = node.dataset.gpChord
    ui[key] = node
    if (node.matches('button')) node.dataset.gpAction = 'chord-' + key
    if (node.matches('input,select')) node.dataset.gpField = 'chord-' + key
  }
  return ui
}

function setupBass(control, request) {
  const options = new Map()
  for (const [i, n] of request.chord.notes.entries()) {
    const spelling = tonics.includes(n.name) ? n.name : names.find(tone => tone.pc === n.pc).name
    options.set(n.pc, makeOption(n.name + ' · ' + inversion(i), spelling))
  }
  for (const n of names) if (!options.has(n.pc)) options.set(n.pc, makeOption(n.name, n.name))
  control.replaceChildren(...options.values())
  control.value = options.get(request.bass.pc).value
}

function ready(ui) {
  return !!ui.name.value.trim() && (ui.replace.parentElement.hidden || ui.replace.checked)
}

function diagramEditor(ui, instrument, beat, initial) {
  const render = chordBoard(ui.board, toggle)
  const missing = new Set()
  let request, candidates = [], shape = inspectShape([]), fingers = [], manual = false
  const say = text => { ui.notice.textContent = text }
  const run = action => {
    say('')
    try { action() } catch (error) { say(error.message) }
  }
  const strings = () => positionsOf(instrument, shape.notes)
  const setName = symbol => {
    ui.name.value = symbol
    syncName()
  }
  const showDegrees = degreeFields(ui.degrees, name => run(() => {
    setName(name + (ui.bass.selectedIndex > 0 ? '/' + ui.bass.value : ''))
    find()
  }))

  function syncName() {
    missing.clear()
    showChoices([])
    ui.tones.replaceChildren()
    request = null
    const symbol = ui.name.value.trim()
    if (symbol) {
      try { request = chordRequest(symbol) }
      catch (error) { say(error.message + ' 자유 이름도 그대로 저장할 수 있습니다.') }
    }
    ui.root.value = request?.chord.tonic ?? ''
    ui.quality.value = request?.parts.quality ?? ''
    showDegrees(request?.parts)
    ui.bass.disabled = ui.quality.disabled = !request
    if (request) setupBass(ui.bass, request)
    else ui.bass.replaceChildren()
    shape = inspectShape(shape.notes, request)
    draw()
  }

  function showChoices(values) {
    candidates = values
    ui.choices.replaceChildren(makeOption(values.length ? '직접 운지' : '이름으로 찾기', ''))
    for (const [i, option] of values.entries())
      ui.choices.append(makeOption((i + 1) + ' · ' + fretSequence(instrument, option.notes), i))
    ui.choices.disabled = !values.length
  }

  function find() {
    request = chordRequest(ui.name.value.trim(), missing)
    setupBass(ui.bass, request)
    ui.root.value = request.chord.tonic
    ui.quality.value = request.parts.quality
    showDegrees(request.parts)
    ui.bass.disabled = ui.quality.disabled = false
    ui.tones.replaceChildren(...request.chord.notes.map(n => {
      const control = document.createElement('button')
      control.type = 'button'
      control.textContent = n.name
      control.disabled = n.pc === request.bass.pc
      control.setAttribute('aria-pressed', String(!missing.has(n.pc)))
      control.onclick = () => run(() => {
        if (missing.has(n.pc)) missing.delete(n.pc)
        else missing.add(n.pc)
        find()
      })
      return control
    }))
    showChoices(chordShapes(instrument, request, { open: ui.open.checked, double: ui.double.checked }))
    if (!candidates.length) {
      say('맞는 운지가 없습니다. 구성음을 줄이거나 도표에서 직접 고르세요.')
      return
    }
    choose(candidates[0])
    ui.choices.value = '0'
  }

  function choose(value, first = startFret(value), hand) {
    const added = !shape.notes.length && value.notes.length
    shape = value
    ui.choices.value = ''
    ui.first.value = String(first)
    if (added || !shape.notes.length) {
      ui.showName.checked = true
      ui.showDiagram.checked = ui.showFingering.checked = !!shape.notes.length
    }
    manual = !!hand
    fingers = hand ?? suggestedFingers(shape, instrument.tuning.length)
    ui.fingers.replaceChildren()
    for (const { string, fret } of shape.notes) {
      if (!fret) continue
      const label = document.createElement('label'), select = document.createElement('select')
      select.dataset.gpFinger = String(string)
      for (const [finger, name] of fingerNames) select.append(makeOption(name, finger))
      select.value = fingers[string - 1]
      select.onchange = () => run(() => {
        fingers[string - 1] = select.value
        manual = true
        draw()
      })
      label.append(string + '번 줄 · ' + fret + '프렛', select)
      ui.fingers.append(label)
    }
    draw()
  }

  function toggle(note) {
    run(() => {
      const rest = shape.notes.filter(n => n.string !== note.string)
      if (!shape.notes.some(n => n.string === note.string && n.fret === note.fret)) rest.push(note)
      const hand = manual ? fingers.with(note.string - 1, '') : undefined
      const first = ui.first.valueAsNumber
      if (!Number.isInteger(first) || !ui.first.validity.valid) throw new Error('첫 프렛을 확인하세요.')
      if (rest.length) notesFor(instrument, positionsOf(instrument, rest))
      choose(inspectShape(rest, request), first, hand)
    })
  }

  function draw() {
    const { notes, symbol, bass, omitted } = shape
    ui.preview.disabled = !notes.length
    const first = ui.first.valueAsNumber
    let groups = []
    ui.save.disabled = !ready(ui)
    try {
      if (notes.length) {
        groups = fingerGroups(strings(), fingers)
        checkWindow(instrument, shape, first)
        if (!ui.showName.checked && !ui.showDiagram.checked) throw new Error('이름이나 도표를 표시하세요.')
      }
    } catch (error) {
      say(error.message)
      ui.save.disabled = true
    }
    ui.hand.hidden = !shape.groups.length
    ui.showName.disabled = ui.showDiagram.disabled = ui.showFingering.disabled = !notes.length
    ui.empty.disabled = !notes.length
    ui.adopt.hidden = !symbol || symbol === ui.name.value.trim()
    ui.adopt.textContent = symbol ? symbol + ' 이름 쓰기' : ''
    const label = symbol ? symbol + ' · ' + inversion(shape.inversion) : '코드 미정'
    const omit = omitted.length ? ' · ' + omitted.map(t => t.name).join(' ') + ' 생략' : ''
    ui.analysis.textContent = notes.length
      ? label + ' · 베이스 ' + bass.name + omit + ' · ' + notes.toSorted((a, b) => a.pitch - b.pitch).map(n => pitchName(n.pitch)).join(' ')
      : '○는 개방현, ×는 뮤트입니다. 누른 칸을 다시 누르면 지웁니다.'
    if (!ui.first.validity.valid || !Number.isInteger(first)) return
    render({ instrument, first, span: fretRows, sideways: false, labels: 'note', notes, groups,
      tones: request?.tones ?? [], scale: false, root: request?.chord.notes[0].pc })
  }

  ui.root.append(makeOption('선택', ''), ...tonics.map(n => makeOption(n, n)))
  ui.quality.append(...chordSuffixes.map(q => makeOption(q || '장3화음', q)))
  ui.first.max = String(Math.max(1, instrument.frets - instrument.capo))
  ui.tuning.textContent = '카포 ' + instrument.capo + ' · 1번 줄부터 ' +
    instrument.tuning.map(open => pitchName(open + instrument.capo)).join(' ')
  ui.name.oninput = () => run(syncName)
  ui.name.onkeydown = event => {
    if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); run(find) }
  }
  ui.quality.onchange = ui.root.onchange = ui.bass.onchange = event => run(() => {
    const slash = event.target === ui.bass && ui.bass.selectedIndex > 0 ? '/' + ui.bass.value : ''
    const core = event.target === ui.bass ? request.chord.symbol
      : event.target === ui.root && request ? chordBody({ ...request.parts, tonic: ui.root.value })
        : ui.root.value + ui.quality.value
    setName(ui.root.value ? core + slash : '')
    if (request) find()
  })
  ui.search.onclick = ui.open.onchange = ui.double.onchange = () => run(find)
  ui.choices.onchange = () => run(() => {
    const choice = ui.choices.value
    if (choice) choose(candidates[Number(choice)])
    ui.choices.value = choice
  })
  ui.read.onclick = () => run(() => {
    const actual = inspectShape(beatPositions(instrument, beat), request)
    if (actual.symbol) setName(actual.symbol)
    choose(actual)
  })
  ui.adopt.onclick = () => run(() => setName(shape.symbol))
  ui.suggest.onclick = () => run(() => choose(shape, ui.first.valueAsNumber))
  ui.empty.onclick = () => run(() => choose(inspectShape([])))
  ui.replace.onchange = draw
  ui.first.onchange = ui.showName.onchange = ui.showDiagram.onchange = ui.showFingering.onchange = () => run(draw)
  run(() => {
    syncName()
    if (initial) {
      const current = beat.chord
      choose(inspectShape(initial.notes, request), current.firstFret, initial.fingers)
      ui.showName.checked = current.showName
      ui.showDiagram.checked = current.showDiagram
      ui.showFingering.checked = current.showFingering
      draw()
    }
  })
  const visibility = () => ({ showName: ui.showName.checked, showDiagram: ui.showDiagram.checked,
    showFingering: ui.showFingering.checked })
  return {
    pitches: () => shape.notes.map(n => n.pitch),
    value: () => shape.notes.length
      ? { strings: strings(), fingers: [...fingers], firstFret: ui.first.valueAsNumber, ...visibility() } : {},
    read: () => ({
      value: {
        first: ui.first.value, strings: strings(), fingers: shape.notes.length ? [...fingers] : [],
        ...visibility(), open: ui.open.checked, double: ui.double.checked, missing: [...missing].sort((a, b) => a - b),
      },
      manual, hand: ui.hand.open, searched: !!ui.tones.childElementCount, choice: ui.choices.value,
    }),
    load: state => run(() => {
      const { value } = state
      ui.open.checked = value.open
      ui.double.checked = value.double
      syncName()
      if (state.searched && request) {
        for (const pc of value.missing) missing.add(pc)
        find()
      }
      // Search rebuilds the candidate list. Always restore the actual frets
      // and fingers as the user may have adjusted an individual string.
      const notes = value.strings.length ? notesFor(instrument, value.strings) : []
      choose(inspectShape(notes, request), value.first, [...value.fingers])
      manual = !!notes.length && state.manual
      ui.hand.open = state.hand
      ui.choices.value = state.choice
      for (const flag of ['showName', 'showDiagram', 'showFingering']) ui[flag].checked = value[flag]
      draw()
    }),
  }
}

export function chordTools(context) {
  const { host, tree, score, pos, place, apply } = context
  const beat = place.bar.voices[pos.voice]?.beats[pos.beat]
  if (!place.pulse || !beat) {
    const message = document.createElement('p')
    message.textContent = '코드 도표를 붙일 음표나 쉼표를 고르세요.'
    host.append(message)
    diagramDraft(context, 'chord')
    return
  }
  const ui = controls(host)
  ui.name.value = beat.chord?.name ?? ''
  ui.remove.disabled = !beat.chordId
  ui.remove.onclick = () => apply(setChord(pos, null))
  const library = place.staff.chords ?? new Map()
  ui.library.hidden = !library.size
  for (const [id, chord] of library) {
    const frets = chord.strings.toReversed().map(fret => fret < 0 ? '×' : fret).join(' ')
    ui.saved.append(makeOption(chord.name + (frets ? ' · ' + frets : ''), id))
  }
  if (beat.chordId) ui.saved.value = beat.chordId
  ui.saved.onchange = () => { ui.link.disabled = !ui.saved.value || ui.saved.value === beat.chordId }
  ui.saved.onchange()
  ui.link.onclick = () => apply(linkChord(pos, ui.saved.value))

  let instrument, diagram, initial, problem
  try {
    instrument = diagramInstrument(tree, score, pos)
    if (beat.chord?.strings.length) {
      const notes = notesFor(instrument, beat.chord.strings)
      if (!notes.length) throw new Error('기존 도표에는 연주할 줄이 없습니다.')
      initial = { notes, fingers: chordFingers(place, pos, beat) }
    }
  } catch (error) {
    problem = error.message
    ui.replace.parentElement.hidden = !beat.chord?.strings.length
  }
  ui.find.hidden = ui.diagram.hidden = ui.search.hidden = !instrument
  ui.preview.hidden = !instrument || !context.previewVoicing
  if (instrument) {
    diagram = diagramEditor(ui, instrument, beat, initial)
    ui.preview.onclick = () => context.previewVoicing?.(diagram.pitches())
  } else {
    ui.replace.onchange = ui.name.oninput = () => { ui.save.disabled = !ready(ui) }
    ui.name.oninput()
  }
  if (problem) ui.notice.textContent = problem
  const save = diagramDraft(context, 'chord', {
    panel: ui.panel, instrument,
    read() {
      const state = diagram?.read()
      return { ...state, value: { name: ui.name.value, replace: ui.replace.checked, ...state?.value } }
    },
    load(state, moved) {
      ui.name.value = state.value.name
      // Permission to replace an unreadable fingering belongs to this beat.
      ui.replace.checked = !moved && state.value.replace
      if (diagram) diagram.load(state)
      else ui.save.disabled = !ready(ui)
      if (problem) ui.notice.textContent = problem
    },
  })
  ui.save.onclick = () => save(setChord(pos, { name: ui.name.value, ...diagram?.value() }))
}
