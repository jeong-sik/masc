import { defaultDrumMix, drumStrips, neutralDrum } from '../score-drum-mix.mjs'
import { drumSetting } from '../score-expression.mjs'
import { noteAt } from './gp-pitches.mjs'
import { drumNames } from './piano-roll.mjs'

const drafts = new WeakMap(), kits = new WeakMap()
const sameRow = (a, b) => a.volume === b.volume && a.pan === b.pan && a.mute === b.mute && a.solo === b.solo
const changed = row => !sameRow(row, neutralDrum)
const sameMix = (a, b) => a.mono === b.mono && a.rows.length === b.rows.length &&
  a.rows.every(row => b.rows.some(other => row.key === other.key && sameRow(row, other)))

// Rebase only controls the musician moved. An undo can restore a different
// volume on the same drum while a pending pan edit still belongs to it.
function draftMix(saved, draft) {
  if (!draft || sameMix(saved, draft.base)) return draft?.value ?? saved
  const { base, value } = draft
  const byKey = mix => new Map(mix.rows.map(row => [row.key, row]))
  const before = byKey(base), after = byKey(value), current = byKey(saved)
  for (const key of new Set([...before.keys(), ...after.keys()])) {
    const prior = before.get(key) ?? neutralDrum, next = after.get(key) ?? neutralDrum
    const row = { key, ...neutralDrum, ...current.get(key) }
    for (const field of Object.keys(neutralDrum))
      if (prior[field] !== next[field]) row[field] = next[field]
    if (changed(row)) current.set(key, row)
    else current.delete(key)
  }
  return { mono: value.mono === base.mono ? saved.mono : value.mono, rows: [...current.values()] }
}

export function pendingDrumMix(host, tree) {
  const parts = drafts.get(host)
  return !!parts && tree.order.some(id => parts.has(tree.parts.get(id)))
}

// For a built-in articulation outside the track's table, only alphaTab
// knows the mapping. A single note can also emit multiple keys on a turn.
// A full generate() here would overwrite the score's manual beat timers.
function outputKeys(engine, note) {
  if (!engine) throw new Error('드럼 소리를 구분하려면 악보 엔진을 불러오세요.')
  const { MidiFile, MidiFileGenerator, AlphaSynthMidiFileHandler, NoteOnEvent } = engine.midi
  const file = new MidiFile()
  const handler = new AlphaSynthMidiFileHandler(file)
  new MidiFileGenerator(note.beat.voice.bar.staff.track.score, new engine.Settings(), handler).generateSingleNote(note)
  return file.events.filter(event => event instanceof NoteOnEvent).map(event => event.noteKey)
}

function kitFor(track, engine) {
  if (kits.has(track)) return kits.get(track)
  const mapped = new Map(), keys = new Set()
  function output(note) {
    if (!note?.isPercussion) return []
    const index = note.percussionArticulation
    const key = track.percussionArticulations[index]?.outputMidiNumber
    if (!note.ornament && Number.isInteger(key) && key >= 0 && key <= 127) return [key]
    const id = index + '/' + note.ornament
    if (mapped.has(id)) return mapped.get(id)
    const hits = outputKeys(engine, note)
    if (hits.length) mapped.set(id, hits)
    return hits
  }
  for (const staff of track.staves) for (const bar of staff.bars) for (const voice of bar.voices) {
    for (const beat of voice.beats) for (const note of beat.notes) for (const key of output(note)) keys.add(key)
  }
  const kit = { keys, output }
  kits.set(track, kit)
  return kit
}

function writeMix(track, id, value) {
  return (tree, score) => {
    if (score.tracks[track.index] !== track || tree.order[track.index] !== id)
      throw new Error('트랙이 바뀌었습니다. 드럼 믹스를 다시 여세요.')
    if (value.mono || value.rows.length) tree.drumMix.set(id, value)
    else tree.drumMix.delete(id)
    return next => {
      if (!sameMix(value, next.tree.drumMix.get(id) ?? defaultDrumMix))
        throw new Error('다시 연 사본에서 드럼 믹스가 달라 변경을 취소했습니다.')
    }
  }
}

function add(parent, tag, text) {
  const node = parent.ownerDocument.createElement(tag)
  if (text !== undefined) node.textContent = text
  parent.append(node)
  return node
}

function button(parent, id, text, action) {
  const node = add(parent, 'button', text)
  node.type = action ? 'button' : 'submit'
  node.dataset.gpAction = id
  if (action) node.onclick = action
  return node
}

function instrument(form, key, label, update) {
  const area = add(form, 'fieldset')
  area.dataset.gpDrumKey = String(key)
  add(area, 'legend', label)
  function number(field, name, min, max) {
    const node = add(add(area, 'label', name), 'input')
    node.dataset.gpField = 'drum' + field + '-' + key
    node.type = 'number'
    node.setAttribute('aria-label', label + ' · ' + name)
    node.required = true
    node.min = String(min)
    node.max = String(max)
    return node
  }
  const volume = number('Volume', '음량 0~127%', 0, 127)
  const pan = number('Pan', '좌우 −64~63', -64, 63)
  const flags = add(area, 'div')
  flags.className = 'ms-gp-flags'
  const pressed = node => node.getAttribute('aria-pressed') === 'true'
  function toggle(field, title) {
    const node = button(flags, 'drum' + field + '-' + key, title, () => {
      node.setAttribute('aria-pressed', String(!pressed(node)))
      update()
    })
    node.setAttribute('aria-label', label + ' · ' + title)
    return node
  }
  const mute = toggle('Mute', '음소거'), solo = toggle('Solo', '독주')
  button(flags, 'drumReset-' + key, '기본값', () => { load(neutralDrum); update() })
  function load(row) {
    volume.value = String(row.volume)
    pan.value = String(row.pan)
    mute.setAttribute('aria-pressed', String(row.mute))
    solo.setAttribute('aria-pressed', String(row.solo))
  }
  function read() {
    for (const input of [volume, pan]) input.setAttribute('aria-invalid', String(!input.validity.valid))
    return { key, volume: volume.valueAsNumber, pan: pan.valueAsNumber, mute: pressed(mute), solo: pressed(solo) }
  }
  return { key, load, read }
}

export function drumMixTools({ host, tree, score, pos, apply, engine }) {
  const track = score.tracks[pos.track]
  if (!track.staves.some(staff => staff.isPercussion)) {
    add(host, 'p', '드럼 트랙을 선택하세요. 트랙 탭에서 드럼을 추가할 수 있습니다.')
    return
  }
  const id = tree.order[pos.track], part = tree.parts.get(id)
  const stored = tree.drumMix.get(id) ?? defaultDrumMix
  const saved = { mono: stored.mono, rows: stored.rows.filter(changed) }
  const parts = drafts.get(host) ?? new WeakMap()
  drafts.set(host, parts)
  const previous = parts.get(part)
  const initial = draftMix(saved, previous)
  const rebased = previous && !sameMix(previous.base, saved)
  let kit, selected
  try {
    kit = kitFor(track, engine)
    selected = kit.output(noteAt(score, pos))
  } catch (error) {
    add(host, 'p', error.message).setAttribute('role', 'alert')
    return
  }
  // Include edited keys even when their last note was removed. In particular
  // a solo on such a key must still be visible and reversible.
  const keys = new Set([...kit.keys, ...saved.rows.map(row => row.key), ...initial.rows.map(row => row.key)])
  if (!keys.size && !saved.mono && !initial.mono) {
    add(host, 'p', '음표 탭에서 드럼을 입력하면 악기별 믹스를 바꿀 수 있습니다.')
    return
  }
  const form = add(host, 'form'), master = add(form, 'fieldset')
  form.noValidate = true
  add(master, 'legend', track.name + ' · 드럼 믹스')
  const mono = add(add(master, 'label', '모노로 듣기'), 'input')
  mono.type = 'checkbox'
  mono.dataset.gpField = 'drumMono'
  add(master, 'small', '음량 100%와 좌우 0은 트랙 설정을 따릅니다. 모노를 끄면 저장한 좌우 값으로 돌아갑니다.')
  add(master, 'small', '재생과 MIDI에 모두 적용합니다. 독주 중에도 음소거한 악기는 들리지 않습니다.')
  button(master, 'drumMix', '믹스 적용').className = 'ms-primary'
  button(master, 'drumReset', '모두 기본값', () => load(defaultDrumMix))
  const revert = button(master, 'drumRevert', '변경 취소', () => load(saved))
  const status = add(master, 'small')
  status.setAttribute('role', 'status')

  const strips = [...keys].sort((a, b) => a - b).map(key => {
    const nativeName = track.percussionArticulations.find(a => a.outputMidiNumber === key)?.elementType
    const name = drumNames.get(key) ?? (nativeName || '타악기')
    const focus = selected.includes(key) ? ' · 선택한 음' : ''
    const suffix = kit.keys.has(key) ? focus : ' · 악보에 없음'
    return instrument(form, key, name + ' · MIDI ' + key + suffix, update)
  })
  if (strips.length > 1) button(form, 'drumMixEnd', '믹스 적용').className = 'ms-primary'
  function load(value) {
    mono.checked = value.mono
    for (const strip of strips) strip.load(value.rows.find(row => row.key === strip.key) ?? neutralDrum)
    update()
  }
  function update() {
    if (!host.contains(form)) return
    const rows = strips.map(strip => strip.read()).filter(changed)
    const next = { mono: mono.checked, rows }
    if (sameMix(next, saved)) parts.delete(part)
    else parts.set(part, { base: saved, value: next })
    revert.disabled = !parts.has(part)
    status.classList.remove('is-error')
    const strip = drumStrips(rows)
    const silent = kit.keys.size && ![...kit.keys].some(key => strip(key)?.volume > 0)
    const message = !parts.has(part) ? '' : !rebased
      ? '믹스 적용을 눌러 변경 사항을 저장하세요.'
      : '믹스가 바뀌어 초안에서 조절한 항목만 가져왔습니다. 적용할 값을 확인하세요.'
    status.textContent = (silent ? '모든 드럼이 꺼져 있습니다. 독주와 음소거, 음량을 확인하세요. ' : '') + message
  }

  form.oninput = form.onchange = update
  form.onsubmit = event => {
    event.preventDefault()
    if (!host.contains(form)) return
    update()
    if (!parts.has(part)) return
    let next
    try { next = drumSetting(parts.get(part).value) }
    catch (error) {
      status.classList.add('is-error')
      status.textContent = error.message
      form.querySelector('[aria-invalid=true]')?.focus()
      return
    }
    if (apply(writeMix(track, id, next)) !== false) parts.delete(part)
  }
  load(initial)
}
