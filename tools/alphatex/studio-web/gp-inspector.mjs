import { gpPlace, one, property, textOf } from './gp-tree.mjs'
import { gpifPosition } from '../score-mix.mjs'
import { makeOption } from './gp-option.mjs'
import { notationTools } from './gp-notation-panel.mjs'
import { lyricTools } from './gp-lyrics-panel.mjs'
import { diagramSession } from './gp-diagram-drafts.mjs'
import { chordTools } from './gp-chord-panel.mjs'
import { scaleTools } from './gp-scale-panel.mjs'
import { trackTools } from './gp-track-panel.mjs'
import { transposeTools } from './gp-transpose-panel.mjs'
import { performanceTools } from './gp-performance-panel.mjs'
import { drumMixTools } from './gp-drum-mix.mjs'
import { drumOptions } from './gp-drum-notation.mjs'
import { interpretationTools } from './gp-interpretation-panel.mjs'
import { beatMarks, noteMarks, pitchCurve, readMark, setMark, setPitchCurve } from './gp-marks.mjs'
import { durations, editBeat, editMeasure, freeVoice, rhythmicValue } from './gp-rhythm.mjs'
import { editPitch, noteAt, setHarmonicFret, setTrill, tieForward } from './gp-pitches.mjs'
import { editSimile } from './gp-simile.mjs'
import { measureRepeats } from './musicxml-repeat.mjs'
import { creditValue, feels, jumps, measureFields, pedalAt, setAutomation, setBeatText, setCredits,
  setMeasure, songFields, targets, tempoAt, tempoUnits } from './gp-measures.mjs'

function element(parent, tag, text) {
  const node = document.createElement(tag)
  if (text !== undefined) node.textContent = text
  parent.append(node)
  return node
}
function button(parent, id, title, run) {
  const node = element(parent, 'button', title)
  node.type = 'button'
  node.dataset.gpAction = id
  node.onclick = run
  return node
}
function group(host, label) {
  const area = element(host, 'fieldset')
  element(area, 'legend', label)
  return area
}
function box(parent, key, label, value, options) {
  const row = element(parent, 'label', label)
  const el = element(row, options ? 'select' : 'input')
  el.dataset.gpField = key
  if (options) {
    if (!Object.hasOwn(options, String(value))) el.append(makeOption('기존 값 · ' + value, value))
    for (const [value, name] of Object.entries(options)) el.append(makeOption(name, value))
  }
  else if (typeof value === 'number') el.type = 'number'
  else if (typeof value === 'boolean') el.type = 'checkbox'
  if (typeof value === 'boolean') el.checked = value
  else el.value = String(value)
  return el
}
const number = el => el.value === '' ? NaN : Number(el.value)
const withNone = options => ({ '': '없음', ...options })

function marks(area, items, place, pos, apply) {
  const flags = element(area, 'div')
  flags.className = 'ms-gp-flags'
  for (const item of items) {
    const current = readMark(place, item)
    if (item.options) {
      const control = box(area, item.key, item.label, current, withNone(item.options))
      control.onchange = () => apply(setMark(pos, item.key, control.value))
    } else {
      const bit = button(flags, item.key, item.label, () => apply(setMark(pos, item.key, !current)))
      bit.setAttribute('aria-pressed', String(current))
    }
  }
}

function curveForm(host, place, pos, apply, arm) {
  const id = arm ? 'arm' : 'bend'
  const value = pitchCurve(place, arm)
  const area = group(host, (arm ? '트레몰로 암' : '벤드') + ' · 4칸 = 온음')
  const inputs = Object.entries({ start: ['시작', 0], peak: ['중간', arm ? -4 : 4], end: ['끝', arm ? 0 : 4],
    from: ['중간 시작 %', 50], to: ['중간 끝 %', 75] }).map(([key, [label, initial]]) =>
    [key, box(area, id + '-' + key, label, value ? value[key] : initial)])
  button(area, id, '곡선 적용', () => apply(setPitchCurve(pos, arm,
    Object.fromEntries(inputs.map(([key, input]) => [key, number(input)])))))
  button(area, id + '-clear', '해제', () => apply(setPitchCurve(pos, arm, null))).disabled = !value
}

function effects({ host, place, pos, apply }) {
  if (place.head) {
    const properties = group(host, '선택한 음')
    marks(properties, noteMarks, place, pos, apply)
    if (property(place.head, 'HarmonicType')) {
      const fret = box(properties, 'harmonicFret', '하모닉스 위치', Number(textOf(property(place.head, 'HarmonicFret'), 'HFret')))
      fret.step = 'any'
      button(properties, 'setHarmonicFret', '위치 적용', () => apply(setHarmonicFret(pos, number(fret))))
    }
    const trill = box(properties, 'trill', '트릴 MIDI 음높이', textOf(place.head, 'Trill'))
    trill.type = 'number'
    button(properties, 'setTrill', '트릴 적용', () => apply(setTrill(pos, trill.value ? number(trill) : null)))
    if (property(place.head, 'String')) curveForm(host, place, pos, apply, false)
  } else element(host, 'p', '음표를 넣으면 주법을 고를 수 있습니다.')
  if (place.pulse) {
    marks(group(host, '박 전체'), beatMarks, place, pos, apply)
    curveForm(host, place, pos, apply, true)
  }
}

function pitchTools({ host, place, score, pos, apply, stringCursor }) {
  if (!place.pulse) return
  const { staff } = place, note = noteAt(score, pos)
  const area = group(host, '음표와 화음')
  let read
  if (staff.isPercussion) {
    const voices = staff.track.percussionArticulations
    if (!voices.length) {
      element(area, 'p', '이 드럼의 악기 목록이 비어 있습니다.')
      return
    }
    const key = box(area, 'drum', '타악기', note?.percussionArticulation ?? 0, drumOptions(place.part, staff.track))
    read = () => ({ articulation: number(key), drumTrack: staff.track })
  } else if (staff.isStringed) {
    const string = box(area, 'string', '줄', note ? staff.tuning.length + 1 - note.string : stringCursor ?? 1,
      Object.fromEntries(staff.tuning.map((_, i) => [i + 1, (i + 1) + '번 줄'])))
    const fret = box(area, 'fret', '프렛', note?.fret ?? 0)
    fret.min = '0'
    read = () => ({ string: number(string), fret: number(fret) })
  } else {
    const midi = box(area, 'midi', 'MIDI 음높이', note?.realValue ?? 60)
    read = () => ({ midi: number(midi) })
  }
  if (note) {
    button(area, 'move', '선택 음 수정', () => apply(editPitch(pos, 'move', read())))
    button(area, 'tie', note.isTieOrigin ? '붙임줄 해제' : '다음 음과 잇기', () => apply(tieForward(pos)))
    button(area, 'deleteNote', '음표 삭제', () => apply(editPitch(pos, 'remove')))
  }
  button(area, 'addNote', note ? '화음에 추가' : '음표 입력',
    () => apply(editPitch(pos, 'add', read()), { note: place.notes.length }))
}
function rhythmTools(args) {
  const { host, place, pos, apply } = args
  pitchTools(args)
  const area = group(host, '박과 성부')
  const now = rhythmicValue(place.rhythm)
  const duration = box(area, 'duration', '음가', now.duration, durations)
  const dots = box(area, 'dots', '점', now.dots, { 0: '없음', 1: '점', 2: '겹점', 3: '세 점' })
  const numerator = box(area, 'num', '잇단음표 수', now.numerator)
  const denominator = box(area, 'den', '기준 개수', now.denominator)
  const read = () => ({ duration: duration.value, dots: number(dots), numerator: number(numerator), denominator: number(denominator) })
  if (place.pulse) {
    button(area, 'rhythm', '음가 적용', () => apply(editBeat(pos, 'rhythm', read())))
    button(area, 'rest', '쉼표로', () => apply(editBeat(pos, 'rest')))
    button(area, 'copyBeat', '박 복제', () => apply(editBeat(pos, 'duplicate'), { beat: pos.beat + 1 }))
    button(area, 'deleteBeat', '박 삭제', () => apply(editBeat(pos, 'remove')))
  }
  button(area, 'addBeat', '다음에 쉼표 넣기', () =>
    apply(editBeat(pos, 'insert', read()), { beat: place.pulse ? pos.beat + 1 : 0, note: 0 }))
  button(area, 'addVoice', '성부 추가', () =>
    apply(editBeat(pos, 'voice', read()), { voice: freeVoice(place, pos), beat: 0, note: 0 })).disabled = place.voices.length >= 4
  button(area, 'dropVoice', '성부 삭제', () =>
    apply(editBeat(pos, 'dropVoice'), { voice: place.voices.find(slot => slot !== pos.voice), beat: 0, note: 0 }))
    .disabled = !place.line || place.voices.length < 2
}

function previousBars(host, bar, score, pos, apply, model) {
  const area = group(host, '앞 마디 반복 · 이 보표')
  const hint = element(area, 'p')
  hint.dataset.gpSimile = 'info'
  const write = action => () => apply(editSimile(pos, action, model), { beat: 0, note: 0 })
  if (!bar.simileMark) {
    hint.textContent = '빈 마디나 온마디 쉼표에 넣습니다. 두 마디는 여기와 다음 마디에 함께 넣습니다.'
    button(area, 'simileSingle', '앞 한 마디 반복', write('single')).disabled = !bar.index
    button(area, 'simileDouble', '앞 두 마디 반복', write('double')).disabled =
      bar.index < 2 || bar.index + 1 >= bar.staff.bars.length
    return
  }
  try {
    const links = measureRepeats(score, model)
    const link = links.get(bar)
    const first = bar.index - Number(!link.start)
    const original = bar.staff.bars.slice(first, first + link.size)
      .map(target => links.get(target).source.index + 1)
    hint.textContent = original.join('·') + '마디를 연주합니다. ' +
      (link.size === 2 ? '두 칸을 함께 바꿉니다. ' : '') +
      '펼치면 음표가 생깁니다. 기호만 해제하면 아래에 남아 있던 내용을 씁니다.'
    button(area, 'simileExpand', '음표로 펼치기', write('expand'))
    button(area, 'simileClear', '기호만 해제', write('clear'))
  } catch (error) {
    hint.textContent = error.message
    hint.classList.add('is-error')
  }
}

function measureTools({ host, place, pos, apply, engine, score }) {
  const current = measureFields(place)
  function form(title, id, fields) {
    const area = group(host, title)
    const inputs = fields.map(([key, label, options]) => [key, box(area, key, label, current[key], options)])
    button(area, id, '적용', () => {
      const changed = {}
      for (const [key, input] of inputs) {
        const value = typeof current[key] === 'boolean' ? input.checked :
          typeof current[key] === 'number' ? number(input) : input.value
        if (value !== current[key]) changed[key] = value
      }
      if (Object.keys(changed).length) apply(setMeasure(pos, changed))
    })
  }
  if (engine) previousBars(host, place.bar, score, pos, apply, engine.model)
  form('반복과 이동', 'repeat', [['start','도돌이표 시작'],['times','끝 · 총 횟수 (0은 해제)'],
    ['endings','몇 번째에 연주 (1, 3)'],['target','표지',withNone(targets)],['jump','이동',withNone(jumps)]])
  form('조표와 박자', 'meter', [['key','조표 (♭ −7 ~ ♯ 7)'],['minor','단조'],
    ['clef','음자리표',{ G2: '높은음', F4: '낮은음', C3: '알토', C4: '테너', Neutral: '타악기' }],
    ['numerator','박 수'], ['denominator','기준 음가'], ['free','자유 박자'],
    ['feel','리듬',withNone(feels)], ['double','겹세로줄']])
  form('구간', 'section', [['label','구간 기호'], ['section','이름']])
  const edit = group(host, '모든 트랙')
  for (const [action, name] of [['insert','다음에 빈 마디'],['duplicate','마디 복제'],['remove','마디 삭제']])
    button(edit, action + 'Bar', name, () =>
      apply(editMeasure(pos.bar, action), { bar: action === 'remove' ? pos.bar : pos.bar + 1, beat: 0, note: 0 }))
}

function annotations(options) {
  const { host, tree, place, pos, apply, live } = options
  if (place.pulse) {
    const area = group(host, '박에 적기')
    const text = box(area, 'text', '연주 지시', textOf(place.pulse, 'FreeText'))
    const verse = box(area, 'verse', '가사', 0, { 0: '1절', 1: '2절', 2: '3절', 3: '4절', 4: '5절' })
    const lines = place.bar.voices[pos.voice]?.beats[pos.beat]?.lyrics ?? []
    const lyric = box(area, 'lyric', '음절', lines[0] ?? '')
    verse.onchange = () => { lyric.value = lines[number(verse)] ?? '' }
    button(area, 'annotate', '가사와 지시 적용', () =>
      apply(setBeatText(pos, text.value, lyric.value, number(verse))))
  }
  const timing = group(host, '마디 안의 변화')
  const position = box(timing, 'position', '마디 안 위치 (%)', 0)
  position.min = '0'
  position.max = '99.99'
  position.step = 'any'
  const markerRatio = () => gpifPosition(place.bar.masterBar, number(position) / 100)
  const tempo = tempoAt(tree, pos.bar)
  const bpm = box(timing, 'tempo', 'BPM', tempo.bpm)
  bpm.type = 'number'
  bpm.step = 'any'
  const unit = box(timing, 'unit', '기준 음표', tempo.unit, tempoUnits)
  const linear = box(timing, 'linear', '점차 변경', tempo.linear)
  button(timing, 'tempo', '빠르기 적용', () =>
    live(setAutomation(pos, 'Tempo', markerRatio(), number(bpm), linear.checked, unit.value)))
  button(timing, 'removeTempo', '해당 빠르기 지우기', () => live(setAutomation(pos, 'Tempo', markerRatio(), null)))
  const pedal = box(timing, 'pedal', '서스테인', pedalAt(place, pos.bar), { down: '밟기', up: '떼기', '': '해제' })
  position.onchange = () => {
    const ratio = markerRatio(), current = tempoAt(tree, pos.bar, ratio)
    bpm.value = current.bpm
    if (!Array.from(unit.options).some(item => item.value === current.unit))
      unit.append(makeOption('기존 값 · ' + current.unit, current.unit))
    unit.value = current.unit
    linear.checked = current.linear
    pedal.value = pedalAt(place, pos.bar, ratio)
  }
  button(timing, 'pedal', '페달 적용', () => live(setAutomation(pos, 'SustainPedal', markerRatio(), pedal.value || null)))
  lyricTools(options)
}
function credits({ host, tree, apply }) {
  const area = group(host, '악보 정보')
  const score = one(tree.root, 'Score')
  const inputs = Object.entries(songFields).map(([key, title]) => {
    const value = creditValue(score, key)
    const multiline = key === 'Notices' || key === 'Instructions' || /[\r\n]/.test(value)
    const node = multiline ? element(element(area, 'label', title), 'textarea') : box(area, key, title, value)
    if (multiline) {
      node.dataset.gpField = key
      node.rows = 3
      node.value = value
    }
    return { key, node, initial: node.value }
  })
  button(area, 'credits', '곡 정보 적용', () => {
    const changed = inputs.filter(({ node, initial }) => node.value !== initial)
    if (changed.length) apply(setCredits(Object.fromEntries(changed.map(({ key, node }) => [key, node.value]))))
  })
}

export const inspectorTabs = { effects: '주법', notes: '음표', performance: '발음', drums: '드럼 믹스',
  measures: '마디', notation: '기보', chord: '코드',
  scale: '음계도', text: '가사 · 템포', track: '트랙', transpose: '이조 · 조율', song: '곡' }
export function gpInspector(host, page, { tree, score, archiveId, id: revision }, pos, apply, { engine, zip, stringCursor, live = apply, previewString } = {}) {
  const place = gpPlace(tree, score, pos)
  const render = { effects, notes: rhythmTools, measures: measureTools, text: annotations,
    performance(context) {
      performanceTools(context)
      interpretationTools(context)
    },
    drums: drumMixTools,
    notation: notationTools, chord: chordTools, scale: scaleTools, track: trackTools, transpose: transposeTools, song: credits }
    globalThis.__mscStage?.('place')
  const previous = host.scrollTop
    globalThis.__mscStage?.('scrollRead')
  const focused = host.ownerDocument.activeElement
  const focusKey = host.contains(focused) && (focused.dataset.gpAction ?? focused.dataset.gpField)
  host.replaceChildren()
    globalThis.__mscStage?.('empty')
  render[page]({ host, tree, score, revision, diagramSession: diagramSession(host, tree, archiveId),
    place, pos, apply, live, engine, zip, stringCursor, previewString })
    globalThis.__mscStage?.('effects')
  if (focusKey) host.querySelector('[data-gp-action="' + focusKey + '"], [data-gp-field="' + focusKey + '"]')?.focus({ preventScroll: true })
    globalThis.__mscStage?.('focus')
  host.scrollTop = previous
}
