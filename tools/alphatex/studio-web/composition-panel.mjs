import { notesFor } from './note-index.mjs'
import { makeOption } from './gp-option.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'
import { avoidTones, checkedHarmony, composition, drumChannel, fretsOf, hearingAt, scaleNames, styles, tonics } from './harmony.mjs'
import { scaleFinder, selectScale } from './scale-finder-panel.mjs'
import { pitchName } from './piano-roll.mjs'
import { comparisonPanel } from './song-comparison.mjs'
import { ideaChoices, scaleChoices } from './composition-choices.mjs'
import { questionFor, topics } from './composition-conversation.mjs'
import { chordText, passagePanel, scaleText, tensionText } from './passage-panel.mjs'

const kindLabel = { chord: '코드톤', scale: '음계음', tension: '어보이드 후보', other: '다른 음' }

const selectionName = state => state.selectionLabel ?? passage(state.range)
const mayWrite = (state, ahead) => state.writable && !(ahead ? state.repeatedNext : state.repeatedHere)
const repeatNotice = '앞 마디 반복 기호입니다. 원래 마디의 음표를 수정하세요.'

function passage({ firstBar, lastBar }) {
  return (firstBar === lastBar ? firstBar : firstBar + '–' + lastBar) + '마디'
}

function caption(text) {
  const node = document.createElement('span')
  node.textContent = String(text)
  return node
}

function neck(board, play) {
  let shape, cells, focused
  function build(instrument) {
    const { tuning, frets, capo, chromatic } = instrument
    const last = frets - capo
    board.setAttribute('aria-label', chromatic ? '반음계 건반' : '기타 지판')
    board.classList.toggle('ms-chromatic', !!chromatic)
    board.style.setProperty('--ms-fret-count', last + 1)
    const labels = [caption(chromatic ? 'MIDI' : '줄')]
    for (let fret = 0; fret <= last; fret++) {
      const label = caption(chromatic ? tuning[0] + fret : fret)
      label.className = 'ms-fret-number'
      if (!chromatic && fret && [0, 3, 5, 7, 9].includes((fret + capo) % 12)) label.classList.add('ms-fret-marker')
      labels.push(label)
    }
    for (const [index, pitch] of tuning.entries()) {
      const label = caption(chromatic ? '음이름' : (index + 1) + ' · ' + pitchName(pitch + capo))
      label.className = 'ms-string-label'
      label.style.gridRow = index + 2
      labels.push(label)
    }
    const rows = []
    focused = undefined
    cells = fretsOf(instrument).map(({ pitch, string, fret }) => {
      const button = document.createElement('button')
      button.type = 'button'
      Object.assign(button.dataset, { pitch, string, fret })
      Object.assign(button.style, { gridRow: string + 1, gridColumn: fret + 2 })
      if (chromatic) button.dataset.black = String([1, 3, 6, 8, 10].includes(pitch % 12))
      button.onclick = () => play(pitch, chromatic ? undefined : string)
      button.tabIndex = focused ? -1 : 0
      focused ??= button
      button.onfocus = () => {
        focused.tabIndex = -1
        focused = button
        focused.tabIndex = 0
      }
      const row = rows[string] ??= []
      row[fret] = button
      button.onkeydown = event => {
        const move = { ArrowUp: [-1, 0], ArrowDown: [1, 0], ArrowLeft: [0, -1], ArrowRight: [0, 1] }[event.key]
        if (!move) return
        event.preventDefault()
        rows[string + move[0]]?.[fret + move[1]]?.focus()
      }
      const dot = caption('')
      button.append(dot)
      const location = chromatic ? 'MIDI ' + pitch : string + '번 줄 ' + fret + '프렛'
      return { pitch, string, button, dot, location: location + ' ' + pitchName(pitch), marked: false }
    })
    board.replaceChildren(...labels, ...cells.map(cell => cell.button))
  }
  return (instrument, harmony, picked, suggested) => {
    const key = JSON.stringify([instrument.tuning, instrument.capo, instrument.frets, instrument.chromatic])
    if (key !== shape) {
      build(instrument)
      shape = key
    }
    // A tone's spelling and function repeat at the octave. Selection
    // still follows the exact pitch and, for a suggestion, the string.
    const tones = []
    for (const cell of cells) {
      const { pitch, string, button, dot, location, tone: previous } = cell
      const tone = tones[pitch % 12] ??= hearingAt(harmony, pitch)
      if (!previous || previous.kind !== tone.kind || previous.name !== tone.name || previous.resolves !== tone.resolves) {
        cell.tone = tone
        button.title = location + ' · ' + tone.name + ' · ' + kindLabel[tone.kind] + (tone.resolves ? ' → ' + tone.resolves : '')
        button.setAttribute('aria-label', button.title)
        if (previous?.kind !== tone.kind) button.dataset.tone = tone.kind
        writeLabel(dot, instrument.chromatic ? pitchName(pitch) : tone.name)
      }
      const marked = suggested ? suggested.get(pitch) === string : picked.has(pitch)
      if (cell.marked !== marked) {
        cell.marked = marked
        button.classList.toggle('ms-picked-pitch', marked)
      }
    }
    if (instrument.chromatic) {
      const target = [...picked][0] ?? 60
      const first = cells.find(cell => cell.pitch >= target) ?? cells.at(-1)
      if (first && first.button !== focused && !board.contains(document.activeElement)) {
        focused.tabIndex = -1
        focused = first.button
        focused.tabIndex = 0
        const view = board.parentElement
        view.scrollLeft = Math.max(0, focused.offsetLeft - view.clientWidth / 2)
      }
    }
  }
}

export function compositionPanel(host, actions) {
  const panel = document.createElement('details')
  panel.className = 'ms-composition'
  panel.hidden = true
  panel.innerHTML = `<summary>지판 · 스케일 · 작곡 <span data-compose="scope"></span></summary>
    <section class="ms-harmony">
      <form>
        <strong data-compose="passage"></strong>
        <label>구간 이름<input data-compose="label" placeholder="예시 후렴" autocomplete="off"></label>
        <label>으뜸음<select required data-compose="tonic"></select></label>
        <label>음계<select required data-compose="scale"></select></label>
        <select data-compose="candidates" aria-label="구간의 음을 모두 포함하는 음계 후보" hidden></select>
        <label>코드<input data-compose="chord" placeholder="자동 · 예시 G7" spellcheck="false" autocomplete="off"></label>
        <button type="submit" class="ms-primary" data-compose="apply">구간에 지정</button>
        <button type="button" data-compose="reset">지정 해제</button>
        <span role="status" data-compose="notice"></span>
      </form>
      <details class="ms-scale-finder" data-compose="find"></details>
      <details data-compose="measures"></details>
      <div class="ms-composition-grid">
        <section class="ms-neck">
          <header>
            <strong data-compose="detected"></strong>
            <span data-compose="scaleNotes"></span>
            <div class="ms-group">
              <button type="button" data-compose="ahead" aria-pressed="false">다음 마디 지판</button>
              <button type="button" data-compose="audition" aria-pressed="true">미리 듣기</button>
              <button type="button" data-compose="write" aria-pressed="false">지판으로 입력</button>
            </div>
          </header>
          <div class="ms-neck-scroll">
            <div class="ms-fretboard" role="group" aria-label="기타 지판"></div>
          </div>
          <footer>
            <span data-compose="capo"></span>
            <span class="ms-key-chord">● 코드톤</span><span>○ 음계음</span>
            <span class="ms-key-tension">◇ 어보이드 후보</span><span data-compose="mark"></span>
            <span data-compose="caution"></span>
            <span data-compose="source" hidden></span>
          </footer>
        </section>
        <section class="ms-next-bar">
          <header><strong data-compose="next"></strong><label>느낌<select data-compose="genre"></select></label></header>
          <label><input type="checkbox" data-compose="leadIn">앞 마디부터 이어 듣기</label>
          <p data-compose="nextHarmony"></p><p data-compose="nextCaution"></p>
          <div data-compose="ideas"></div>
          <p data-compose="evidence"></p>
          <p data-compose="direction"></p>
          <div data-compose="styles" role="group" aria-label="다른 느낌으로 들어 보기"></div>
        </section>
      </div>
      <section class="ms-phrase-question">
        <label>이번 구간에서<select data-compose="topic"></select></label>
        <p data-compose="advice" role="status"></p>
        <details>
          <summary>질문 초안</summary>
          <p data-compose="draft"></p>
          <button type="button" data-compose="ask">Keeper 질문창에 담기</button>
        </details>
      </section>
      <section class="ms-comparison" data-compose="compare"></section>
    </section>`
  host.append(panel)
  const ui = Object.fromEntries([...panel.querySelectorAll('[data-compose]')].map(node => [node.dataset.compose, node]))
  const form = panel.querySelector('form')
  let state, analysis, formKey, pending, writing = false, ahead = false, evidence = null
  const closeMeasures = passagePanel(ui.measures, {
    read() {
      if (!state || state.busy || state.playing) throw new Error('작업이나 재생을 마치고 마디를 비교하세요.')
      return state
    },
    select(measure) {
      if (!state || state.busy || state.playing) return false
      const { startTick, endTick } = state.editRange
      if (pending && (startTick !== measure.startTick || endTick !== measure.endTick) &&
          !window.confirm('아직 지정하지 않은 구간 설정을 버리고 이동할까요?')) return false
      ahead = false
      setWriting(false)
      finder.clear()
      actions.selectMeasure(measure)
      return true
    },
  })
  const compare = comparisonPanel(ui.compare, actions, result => {
    if (result === evidence) return
    evidence = result
    paint()
  })
  const options = items => items.map(value => makeOption(value, value))
  ui.tonic.append(makeOption('선택', ''), ...options(tonics))
  ui.scale.append(makeOption('선택', ''), ...options(scaleNames))
  ui.genre.append(...Array.from(styles, ([value, { name }]) => makeOption(name, value)))
  ui.topic.append(...Array.from(topics, ([value, { label }]) => makeOption(label, value)))
  ui.ask.hidden = !actions.ask
  const finder = scaleFinder(ui.find, {
    audition: actions.listenScale, stop: actions.stopSample, change: draw, preview: drawBoard,
    stage(scale) {
      stage(scale)
      draw()
      ui.apply.focus()
    },
  })

  function setWriting(enabled) {
    writing = enabled
    updateControl(ui.audition, { pressed: !writing })
    updateControl(ui.write, { pressed: writing })
  }
  ui.audition.onclick = () => setWriting(false)
  ui.write.onclick = () => setWriting(true)
  ui.ahead.onclick = () => {
    ahead = !ahead
    setWriting(false)
    draw()
  }

  function play(pitch, tick, insert, string) {
    if (!state || state.busy || state.track.channel === drumChannel) return
    if (!insert) actions.preview({ pitch, tick })
    else if (!ui.find.open && mayWrite(state, tick === analysis.destination))
      actions.insert({ pitch, tick, ...(string ? { string } : {}) })
  }
  const drawNeck = neck(panel.querySelector('.ms-fretboard'), (pitch, string) => {
    if (!state) return
    const at = state.playing ? state.tick : analysis.at
    play(pitch, ahead ? analysis.destination : at, writing, string)
  })

  const updateChoices = ideaChoices(ui, {
    describe: kindLabel, play, transition: note => actions.transition(note),
    changeStyle(id) { ui.genre.value = id; draw(); ui.genre.focus() },
  })
  const updateCandidates = scaleChoices(ui.candidates)
  function drawIdeas() {
    const { ideas, borrowed, current, next } = analysis
    const { nextBar, busy } = state
    const writable = !ui.find.open && mayWrite(state, true)
    const fretting = state.fretboard.stringed
    writeLabel(ui.next, (nextBar ? nextBar.bar + '마디' : '새 마디') + ' 첫 음')
    writeLabel(ui.nextHarmony, borrowed ? '앞 음계로 제안 · ' + scaleText(current) :
      next ? [scaleText(next), chordText(next)].join(' · ') : '')
    writeLabel(ui.nextCaution, [state.repeatedNext && repeatNotice, next && tensionText(next),
      ...(next?.written?.notices ?? [])].filter(Boolean).join(' · '))
    updateControl(ui.leadIn.parentElement, { hidden: !writable })
    updateControl(ui.leadIn, { disabled: busy })
    updateChoices(analysis, { busy, writable, fretting, evidence })
    const color = ideas.find(idea => idea.kind === 'style')
    writeLabel(ui.evidence, !evidence ? '' : evidence.intervals.length
      ? '비교한 구간 중 모든 음정이 같은 곡에서 ' + pitchName(evidence.lastPitch) + ' 기준의 다음 이동을 비교합니다.'
      : '음정이 모두 같고 다음 음도 있는 구간이 없어 진행을 비교하지 못했습니다.')
    const context = color && current.classes.size ? (color.fresh ? '새 음 ' : '앞에 나온 ') + color.tone.name + ' · ' : ''
    writeLabel(ui.direction, ideas.length ? context + styles.get(ui.genre.value).idea :
      analysis.portProblem ? analysis.portProblem :
      analysis.target?.scale || analysis.target?.chord ? '현재 지판에서 첫 박에 넣을 음을 찾지 못했어요.' :
        '음계를 지정하거나 마디에 음을 더해 보세요.')
  }

  function drawQuestion() {
    const { current, next, borrowed } = analysis
    const basis = current.scaleSource === 'candidate' ? ' (연주한 음을 모두 포함)' : ''
    const here = scaleText(current) + basis + ' · ' + chordText(current)
    const upcoming = borrowed ? '앞 음계를 이어 가면 어떨까요?' :
      next ? '다음 마디는 ' + scaleText(next) + ' · ' + chordText(next) + '입니다.' : ''
    const topic = ui.topic.value
    writeLabel(ui.advice, topics.get(topic).suggest(analysis, state, evidence))
    writeLabel(ui.draft, questionFor(topic, ui.genre.value, selectionName(state), here, upcoming))
  }

  function drawForm() {
    const { selected, scale, mixed, candidates } = analysis.current
    const { song, range, editRange, track, sections, canSetSection, busy } = state
    // The fretboard follows the sounding bar. A partly filled form still
    // belongs to the selected passage and the harmony it started with.
    const original = sections.filter(row => row.startTick < editRange.endTick && editRange.startTick < row.endTick)
    formKey = JSON.stringify([song.id, track.id, editRange.startTick, editRange.endTick, original])
    if (pending !== formKey) {
      pending = undefined
      ui.tonic.value = scale?.tonic ?? ''
      selectScale(ui.scale, scale?.scale ?? '')
      ui.chord.value = selected?.chord ?? ''
      ui.label.value = selected?.label ?? ''
      writeLabel(ui.notice, canSetSection === false ? 'Studio 사본에서 구간을 지정할 수 있어요.'
        : mixed ? '커서 위치의 설정입니다. 지정하면 선택 구간 전체가 바뀝니다.' : '')
    }
    updateCandidates(candidates, !!pending)
    writeLabel(ui.passage, state.selectionLabel ? passage(editRange) + ' 전체에 지정' : passage(pending ? editRange : range))
    const editable = !busy && !ui.find.open && canSetSection !== false
    for (const field of form.elements) {
      const resetBlocked = field === ui.reset && !original.length && !state.mixedSelection
      updateControl(field, { disabled: !editable || resetBlocked })
    }
  }

  function draw() {
    if (!state || !panel.open) return
    const previous = evidence
    compare(state)
    // A changed selection invalidates comparison evidence synchronously.
    if (previous === evidence) paint()
  }

  function paint() {
    if (!state || !panel.open) return
    const { instrument } = state
    writeLabel(ui.ahead, instrument.chromatic ? '다음 마디 건반' : '다음 마디 지판')
    writeLabel(ui.write, instrument.chromatic ? '건반으로 입력' : '지판으로 입력')
    const fingers = state.fretboard.stringed ? state.fretboard.positions() : undefined
    analysis = composition({ ...state, fingers }, ui.genre.value, evidence)
    drawForm()
    drawBoard(finder.update(state, analysis.current.scale))
    drawIdeas()
    drawQuestion()
  }

  // Changing a candidate only changes which tones are lit. The next
  // measure and the question still describe the committed section.
  function drawBoard(preview) {
    const { track, instrument, picked, entry, busy } = state
    const { current, target, borrowed } = analysis
    if (!target || ui.find.open) ahead = false
    const displayed = preview ? { ...current, selected: null, scaleSource: 'candidate',
      scale: preview, tensions: avoidTones(preview, current.chord) } : ahead ? target : current
    const writable = !ui.find.open && mayWrite(state, ahead)
    const from = preview ? '음계 미리보기 · ' : !ahead ? '' : borrowed ? '다음 마디 · 앞 음계로 제안 · ' : '다음 마디 · '
    writeLabel(ui.detected, from + scaleText(displayed) + ' · ' + chordText(displayed))
    writeLabel(ui.scaleNotes, displayed.scale?.notes.map(n => n.name).join(' ') ?? '')
    writeLabel(ui.capo, instrument.capo ? '카포 ' + instrument.capo + ' · 상대 프렛' : '')
    writeLabel(ui.caution, tensionText(displayed))
    const notices = [(ahead ? state.repeatedNext : state.repeatedHere) && repeatNotice,
      ...(displayed.written?.notices ?? [])].filter(Boolean).join(' · ')
    writeLabel(ui.source, notices)
    updateControl(ui.source, { hidden: !notices })
    updateControl(ui.ahead, { disabled: busy || ui.find.open || !target, pressed: ahead })
    updateControl(ui.ask, { disabled: busy || ui.find.open })
    updateControl(ui.audition, { disabled: busy })
    updateControl(ui.write, { disabled: busy || !writable })
    if (!writable) setWriting(false)
    const pitches = ahead ? new Set(analysis.ideas.map(idea => idea.pitch)) :
      new Set(notesFor(track.notes, picked).map(note => note.pitch))
    if (!ahead && !pitches.size && entry?.pitch !== undefined) pitches.add(entry.pitch)
    writeLabel(ui.mark, !pitches.size ? '' : ahead ? '◎ 추천 음높이' : '◎ 선택 음높이')
    const suggested = ahead && state.fretboard.stringed ? new Map(analysis.ideas.map(idea => [idea.pitch, idea.string])) : null
    drawNeck(instrument, displayed, pitches, suggested)
  }

  form.oninput = event => {
    pending = formKey
    if (event.target === ui.tonic || event.target === ui.scale) ui.candidates.value = ''
  }
  function stage(candidate) {
    if (ui.candidates.value && candidate !== analysis.current.candidates[Number(ui.candidates.value)])
      ui.candidates.value = ''
    ui.tonic.value = candidate.tonic
    selectScale(ui.scale, candidate.scale)
    pending = formKey
    ui.notice.textContent = '구간에 지정하면 지판에 반영됩니다.'
  }
  ui.candidates.onchange = () => {
    if (ui.candidates.value) stage(analysis.current.candidates[Number(ui.candidates.value)])
  }
  form.onsubmit = event => {
    event.preventDefault()
    if (!state || ui.apply.disabled) return
    try {
      const label = ui.label.value.trim()
      const fields = checkedHarmony({ tonic: ui.tonic.value, scale: ui.scale.value, chord: ui.chord.value.trim() || null,
        ...(label && { label }) })
      pending = undefined
      ahead = false
      setWriting(false)
      actions.setSection(fields)
    } catch (error) { ui.notice.textContent = error.message }
  }
  ui.reset.onclick = () => {
    pending = undefined
    ahead = false
    setWriting(false)
    actions.setSection(null)
  }
  ui.genre.onchange = draw
  ui.topic.onchange = drawQuestion
  ui.ask.onclick = () => { if (state && !state.busy && actions.ask) actions.ask(ui.draft.textContent) }
  panel.ontoggle = () => {
    if (panel.open) draw()
    else if (state) { closeMeasures(); ahead = false; setWriting(false); finder.clear(); actions.stopSample(); compare(null, state.song.id) }
  }

  function update(next, sourceId = next?.song.id) {
    closeMeasures()
    const previous = state
    state = next?.range && next.track && next.track.channel !== drumChannel ? next : null
    updateControl(panel, { hidden: !state })
    if (!state || !previous || state.song.id !== previous.song.id || state.track.id !== previous.track.id) {
      if (previous) actions.stopSample()
      finder.clear()
      setWriting(false)
      ahead = false
      pending = undefined
      compare(null, sourceId)
    } else if (state.range.startTick !== previous.range.startTick || state.range.endTick !== previous.range.endTick) {
      actions.stopSample()
      if (ahead) { setWriting(false); ahead = false }
    }
    if (!state) return
    writeLabel(ui.scope, selectionName(state))
    draw()
  }
  function position(tick) {
    if (!state?.playing || state.tick === tick) return
    state = { ...state, tick }
    if (!panel.open) return
    const span = analysis?.current.sounding
    if (!span || tick < span.startTick || tick >= span.endTick) draw()
  }
  return { update, position, closeMeasures, expand() { panel.open = true },
    destroy() { state = null; closeMeasures(); finder.clear(); compare(null); panel.remove() } }
}
