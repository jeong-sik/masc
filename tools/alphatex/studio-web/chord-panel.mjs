import { notesFor } from './note-index.mjs'
import { sameScoreValue } from '../studio-sheet.mjs'
import { chordSuffixes, fretsOf, readChord, readChordDefinition, scaleNames, scaleOf, tonics } from './harmony.mjs'
import { degreeFields } from './chord-degree-fields.mjs'
import { chordBody } from './chord-formula.mjs'
import { pitchName } from './piano-roll.mjs'
import { chordRequest, chordShapes, fretSequence, inspectShape } from './chord-shapes.mjs'
import { chordBoard } from './chord-board.mjs'
import { selectScale } from './scale-finder-panel.mjs'

function option(value, text = value) {
  const node = document.createElement('option')
  node.value = value
  node.textContent = text
  return node
}

const names = tonics.map(name => readChord(name).notes[0])
const inversionLabel = index => index < 0 ? '별도 베이스' : index ? index + '전위' : '기본형'

function shapeText(shape) {
  if (!shape.notes.length) return '프렛을 골라 운지를 만드세요.'
  const { symbol, bass, inversion, notes, omitted } = shape
  const omit = omitted.length ? ' (' + omitted.map(n => n.name).join(', ') + ' 생략)' : ''
  const chord = symbol ? symbol + omit + ' · ' + inversionLabel(inversion) : '코드 미정'
  return chord + ' · 베이스 ' + bass.name + ' · ' +
    notes.toSorted((a, b) => a.pitch - b.pitch).map(n => pitchName(n.pitch)).join(' ')
}

export function chordPanel(host, { active, preview, insertChord, previewChord, velocity }) {
  host.classList.add('ms-chord-panel')
  host.hidden = true
  host.innerHTML = `<summary>코드 운지표 · 음계 그림</summary>
    <div class="ms-chord-controls">
      <button type="button" data-chord="chord">코드</button>
      <button type="button" data-chord="scale">음계</button>
      <label>으뜸음<select data-chord="root"></select></label>
      <label>종류<select data-chord="quality"></select></label>
      <label>베이스<select data-chord="bass"></select></label>
      <label hidden>음계<select data-chord="family"></select></label>
      <form data-chord="form">
        <input data-chord="symbol" aria-label="코드 기호" spellcheck="false" autocomplete="off" placeholder="Cmaj7/E">
        <button type="submit">찾기</button>
      </form>
      <button type="button" data-chord="read">이 박에서 읽기</button>
    </div>
    <details data-chord="degrees"></details>
    <div class="ms-chord-controls" data-chord="construction">
      <span>구성음</span><div data-chord="tones" role="group" aria-label="화음에 포함할 음"></div>
      <label><input type="checkbox" data-chord="open" checked>개방현 허용</label>
      <label><input type="checkbox" data-chord="double" checked>옥타브 중복</label>
    </div>
    <div class="ms-chord-layout">
      <section>
        <div class="ms-chord-controls">
          <label>첫 프렛<select data-chord="first"></select></label>
          <label>표시할 프렛<select data-chord="span"></select></label>
          <label>표시<select data-chord="labels"><option value="note">음이름</option>
            <option value="finger">손가락</option><option value="fret">프렛</option></select></label>
          <label><input type="checkbox" data-chord="sideways">가로로 보기</label>
          <button type="button" data-chord="empty">비우기</button>
          <button type="button" data-chord="reset">추천 운지</button>
        </div>
        <div class="ms-chord-scroll"><div class="ms-chord-board" data-chord="board" role="group" aria-label="운지표"></div></div>
        <p data-chord="detail"></p>
      </section>
      <section data-chord="options">
        <h4>다른 운지 <span data-chord="count"></span></h4>
        <p>굵은 줄부터 · × 뮤트 · 0 개방현</p>
        <div data-chord="choices"></div>
      </section>
    </div>
    <div class="ms-chord-controls">
      <strong data-chord="analysis"></strong>
      <button type="button" data-chord="adopt" hidden>분석한 코드로 찾기</button>
      <button type="button" data-chord="play">화음 듣기</button>
      <button type="button" data-chord="put" class="ms-primary">커서에 넣기</button>
      <span role="status" data-chord="notice"></span>
    </div>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-chord]')].map(el => [el.dataset.chord, el]))
  ui.root.append(...tonics.map(name => option(name)))
  ui.family.append(...scaleNames.map(name => option(name)))
  ui.quality.append(...chordSuffixes.map(type => option(type, type || '장3화음')))
  ui.span.append(...[4, 5, 7, 12, 24].map(n => option(n)))
  const omitted = new Set()
  const render = chordBoard(ui.board, toggle)
  let state, fretboard, at, attacks, request, shapes, shape, scale, marked
  let showingScale = false, pending = false, target, chordStart, scaleStart
  const instrument = () => fretboard.instrument
  const say = text => { ui.notice.textContent = text }
  const run = action => {
    say('')
    try { action() } catch (error) { say(error.message) }
  }

  let coreName
  const slash = () => ui.bass.selectedIndex > 0 ? '/' + ui.bass.value : ''
  const showDegrees = degreeFields(ui.degrees, name => run(() => {
    configure(name + slash())
    candidates()
  }))

  function configure(symbol) {
    const { parts, core, chord } = readChordDefinition(symbol)
    coreName = core.symbol
    showDegrees(parts)
    ui.root.value = chord.tonic
    ui.quality.value = parts.quality
    const bass = chord.notes[0]
    const choices = new Map()
    for (const [index, tone] of core.notes.entries()) {
      const spelling = tonics.includes(tone.name) ? tone.name : names.find(n => n.pc === tone.pc).name
      choices.set(tone.pc, option(spelling, tone.name + ' · ' + inversionLabel(index)))
    }
    for (const n of names) if (!choices.has(n.pc)) choices.set(n.pc, option(n.name))
    ui.bass.replaceChildren(...choices.values())
    ui.bass.value = choices.get(bass.pc).value
    omitted.clear()
  }
  function candidates() {
    const symbol = coreName + slash()
    ui.symbol.value = symbol
    pending = false
    request = chordRequest(symbol, omitted)
    omitted.delete(request.bass.pc)
    ui.tones.replaceChildren(...request.chord.notes.map(n => {
      const button = document.createElement('button')
      button.type = 'button'
      button.textContent = n.name
      button.disabled = n.pc === request.bass.pc
      button.setAttribute('aria-pressed', String(!omitted.has(n.pc)))
      button.onclick = () => run(() => {
        if (omitted.has(n.pc)) omitted.delete(n.pc)
        else omitted.add(n.pc)
        candidates()
      })
      return button
    }))
    shapes = chordShapes(instrument(), request, { open: ui.open.checked, double: ui.double.checked })
    ui.count.textContent = shapes.length + '개'
    ui.choices.replaceChildren(...shapes.map((choice, i) => {
      const button = document.createElement('button')
      button.type = 'button'
      button.dataset.voicing = i
      button.textContent = fretSequence(instrument(), choice.notes)
      button.onclick = () => run(() => select(choice))
      return button
    }))
    select(shapes[0] ?? inspectShape([], request))
    if (!shapes.length) say('네 프렛 안에 맞는 운지를 못 찾았습니다. 구성음을 줄이거나 프렛을 직접 고르세요.')
  }
  function select(next) {
    shape = next
    ui.first.value = String(shape.low || 1)
    draw()
  }
  function scaleNotes() {
    scale = scaleOf({ tonic: ui.root.value, scale: ui.family.value })
    marked = fretsOf(instrument()).filter(n => scale.notes.some(t => t.pc === n.pitch % 12))
    draw()
  }
  function adopt(played, keepPosition = false) {
    const first = ui.first.value
    const found = inspectShape(played, request)
    if (found.symbol && !found.omitted.length) {
      configure(found.symbol)
      candidates()
    }
    shape = inspectShape(played, request)
    ui.first.value = keepPosition ? first : String(shape.low || 1)
    draw()
  }
  function read() {
    const notes = showingScale ? notesFor(state.track.notes, state.picked) : attacks
    if (!notes.length) return say(showingScale ? '악보에서 음표를 먼저 고르세요.' : '이 위치에서 시작하는 음표가 없습니다.')
    const fingering = fretboard.positions()
    if (!notes.every(n => fingering.has(n.id))) return say('줄을 정할 수 없는 음표가 있습니다. 튜닝을 확인하세요.')
    const played = notes.map(n => ({ pitch: n.pitch, ...fingering.get(n.id) }))
    if (showingScale) {
      marked = [...new Map(played.map(n => [n.string + '/' + n.fret, n])).values()]
      const frets = marked.map(n => n.fret).filter(Boolean)
      ui.first.value = String(frets.length ? Math.min(...frets) : 1)
      draw()
    } else adopt(played)
  }
  function toggle(note) {
    if (!active() || !host.open || !state || state.busy) return
    run(() => {
      if (showingScale) {
        const rest = marked.filter(n => n.string !== note.string || n.fret !== note.fret)
        marked = rest.length < marked.length ? rest : [...rest, note]
      } else {
        const rest = shape.notes.filter(n => n.string !== note.string)
        if (!shape.notes.some(n => n.string === note.string && n.fret === note.fret)) rest.push(note)
        shape = inspectShape(rest, request)
      }
      draw()
      preview({ pitch: note.pitch, tick: at, velocity: velocity() })
    })
  }
  // Only a matching attack on the very same string belongs to both
  // shapes. Keep its length and dynamics, even when the entry step differs.
  function additions() {
    if (!attacks.length) return shape.notes
    const positions = fretboard.positions()
    return shape.notes.filter(({ pitch, string }) =>
      !attacks.some(n => n.duration > 0 && n.pitch === pitch && positions.get(n.id)?.string === string))
  }
  function buttons() {
    const unavailable = showingScale || pending || !shape?.notes.length || shape.duplicate || state.busy
    ui.play.hidden = showingScale || !previewChord
    ui.put.hidden = showingScale
    ui.adopt.hidden = showingScale || !shape?.symbol || shape.omitted.length > 0 || shape.symbol === request.symbol
    ui.play.disabled = unavailable
    const count = showingScale || !shape ? 0 : additions().length
    ui.put.textContent = !attacks.length || !shape?.notes.length ? '커서에 넣기' : count ? count + '음 더하기' : '이미 입력됨'
    ui.put.disabled = unavailable || !count || !state.writable || state.playing ||
      state.view === 'source' || state.song.id.startsWith('native-')
  }
  function draw() {
    const notes = showingScale ? marked : shape.notes
    const tones = showingScale ? scale.notes : request.chord.notes
    const groups = showingScale ? [] : shape.groups
    render({ instrument: instrument(), first: Number(ui.first.value), span: Number(ui.span.value),
      sideways: ui.sideways.checked, labels: ui.labels.value, notes, groups, tones, scale: showingScale, root: tones[0].pc })
    ui.analysis.textContent = showingScale ? scale.notes.map(n => n.name).join(' · ') : shapeText(shape)
    const capo = '카포 ' + instrument().capo + ' · '
    if (showingScale) ui.detail.textContent = capo + marked.length + '개 위치 · 점선은 음계 밖의 음 · 프렛을 눌러 추가하거나 빼세요.'
    else {
      const sequence = fretSequence(instrument(), notes)
      const barre = groups.filter(g => g.strings.length > 1).map(g =>
        g.fret + '프렛 바레 ' + g.strings.at(-1) + '–' + g.strings[0] + '번')
      const detail = shape.duplicate ? '같은 높이의 음이 겹칩니다.' : groups.length > 4 ? '손가락이 다섯 개 이상 필요합니다.' : barre.join(' · ')
      ui.detail.textContent = capo + sequence + (detail ? ' · ' + detail : '')
      for (const button of ui.choices.children) {
        const choice = shapes[Number(button.dataset.voicing)]
        button.setAttribute('aria-pressed', String(sameScoreValue(choice.notes, notes)))
      }
    }
    buttons()
  }
  function mode(show) {
    showingScale = show
    ui.chord.setAttribute('aria-pressed', String(!show))
    ui.scale.setAttribute('aria-pressed', String(show))
    ui.family.parentElement.hidden = !show
    ui.degrees.hidden = show
    ui.quality.parentElement.hidden = ui.bass.parentElement.hidden = ui.form.hidden = show
    ui.options.hidden = ui.construction.hidden = show
    ui.labels.querySelector('[value=finger]').disabled = show
    if (show && ui.labels.value === 'finger') ui.labels.value = 'note'
    ui.read.textContent = show ? '선택한 음에서 읽기' : '이 박에서 읽기'
    ui.reset.textContent = show ? '음계 복원' : '추천 운지'
  }
  function send(play) {
    if (!active() || !host.open || !state || state.busy || showingScale || (play ? ui.play : ui.put).disabled) return
    const level = velocity()
    const notes = (play ? shape.notes : additions()).map(({ string, pitch }) => ({ pitch, string, velocity: level }))
    const order = { notes, duration: state.step, tick: at }
    if (play) previewChord(order)
    else if (insertChord(order) === false) say('재생을 멈추고 입력 위치를 확인하세요.')
    else say('화음을 입력했습니다.')
  }
  ui.play.onclick = () => run(() => send(true))
  ui.put.onclick = () => run(() => send(false))
  ui.symbol.oninput = () => { pending = true; buttons() }
  ui.form.onsubmit = event => {
    event.preventDefault()
    pending = true
    buttons()
    run(() => {
      configure(ui.symbol.value.trim())
      candidates()
    })
  }
  ui.adopt.onclick = () => run(() => adopt(shape.notes, true))
  ui.read.onclick = () => run(read)
  ui.chord.onclick = () => run(() => {
    if (!showingScale) return
    scaleStart = ui.first.value
    mode(false)
    ui.root.value = request.chord.tonic
    ui.first.value = chordStart
    draw()
  })
  function showScale() {
    if (showingScale) return
    chordStart = ui.first.value
    mode(true)
    ui.root.value = scale?.tonic ?? target.section?.tonic ?? ui.root.value
    ui.first.value = scaleStart
    if (scale) draw()
    else scaleNotes()
  }
  ui.scale.onclick = () => run(showScale)
  ui.quality.onchange = ui.root.onchange = event => run(() => {
    if (showingScale) return scaleNotes()
    configure(event.target === ui.root && request ? chordBody({ ...request.parts, tonic: ui.root.value })
      : ui.root.value + ui.quality.value)
    candidates()
  })
  ui.family.onchange = () => run(scaleNotes)
  ui.open.onchange = ui.double.onchange = ui.bass.onchange = () => run(candidates)
  ui.reset.onclick = () => run(showingScale ? scaleNotes : candidates)
  ui.empty.onclick = () => run(() => {
    if (showingScale) marked = []
    else shape = inspectShape([], request)
    draw()
  })
  ui.first.onchange = ui.span.onchange = ui.labels.onchange = ui.sideways.onchange = () => run(draw)

  function refresh() {
    if (!host.open || !state) return
    attacks = state.track.notes.filter(n => n.tick === at)
    const section = state.song.sheet?.sections.find(s => at >= s.startTick && at < s.endTick)
    const { capo, frets } = instrument()
    const key = { song: state.song.id, track: state.track.id, instrument: instrument(), section, cursor: state.inputCursor }
    if (sameScoreValue(key, target)) return buttons()
    const keepScale = showingScale && target
    target = key
    run(() => {
      scale = null
      scaleStart = '1'
      ui.first.replaceChildren(...Array.from({ length: Math.max(1, frets - capo) }, (_, i) => option(i + 1)))
      selectScale(ui.family, section?.scale ?? 'major')
      mode(false)
      configure(section?.chord ?? section?.tonic ?? 'C')
      candidates()
      if (attacks.length) read()
      if (keepScale) showScale()
    })
  }
  host.addEventListener('toggle', () => {
    if (!host.open) target = null
    else refresh()
  })
  return function update(next, board, tick) {
    state = next
    host.hidden = !next
    if (!next) {
      host.open = false
      target = null
      return
    }
    fretboard = board
    at = tick
    refresh()
  }
}
