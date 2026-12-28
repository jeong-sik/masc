import { tunings } from '../studio-sheet.mjs'
import { pitchOf, stringName } from './ascii-tab-values.mjs'
import { integer } from './gp-tree.mjs'
import { planTuning } from './gp-transpose.mjs'
import { maxStrings, minStrings, sameTuning, tuningLabel } from './gp-transpose-instrument.mjs'
import { actions, add, button, field, number, section } from './gp-transpose-fields.mjs'

const presets = Object.entries(tunings)
const counts = Array.from({ length: maxStrings - minStrings + 1 }, (_, i) => {
  const count = i + minStrings
  return [count, count + '줄']
})
const name = midi => stringName(midi, true)
const windows = new WeakMap()
const same = (a, b) => a.capo === b.capo && a.frets === b.frets && a.label === b.label && sameTuning(a.tuning, b.tuning)

export function pendingTuning(host, tree) {
  const parts = windows.get(host)
  return !!parts && tree.order.some(id => parts.get(tree.parts.get(id))?.size)
}

function readString(input, index) {
  const value = input.value.trim()
  if (/^\d+$/u.test(value)) return integer(Number(value), 0, 127, (index + 1) + '번 줄 MIDI 음높이')
  const pitch = pitchOf(value).midi
  if (pitch === null) throw new Error((index + 1) + '번 줄에 옥타브를 포함해 E4처럼 입력하세요.')
  return pitch
}

export function tuningPanel({ host, tree, score, pos, apply, instrument, previewString, pending }) {
  const parts = windows.get(host) ?? new WeakMap()
  windows.set(host, parts)
  const key = tree.parts.get(tree.order[pos.track])
  const drafts = parts.get(key) ?? new Map()
  parts.set(key, drafts)
  const saved = { ...instrument, label: tuningLabel(tree, score, pos) }
  let prior = drafts.get(pos.staff)
  const tuning = section(host, '조율과 카포 · 이 보표의 모든 마디')
  const preset = field(tuning, 'tuningPreset', '조율', [['', '직접 입력'], ...presets.map(([id]) => [id, id])])
  const label = field(tuning, 'tuningLabel', '조율 이름')
  label.placeholder = '선택 사항'
  const count = field(tuning, 'stringCount', '줄 수', counts)
  if (!counts.some(([n]) => n === saved.tuning.length)) {
    const source = add(count, 'option', saved.tuning.length + '줄 · 원본')
    source.value = saved.tuning.length
    source.disabled = true
  }
  add(tuning, 'small', '1번 줄부터 카포를 뺀 개방현을 입력하세요. 예시 E4, Bb3, 64')
  const rows = add(tuning, 'div')
  rows.className = 'ms-gp-tuning'
  const strings = Array.from({ length: Math.max(maxStrings, saved.tuning.length) }, (_, index) => {
    const row = add(rows, 'div')
    const input = field(row, 'tuning-' + (index + 1), (index + 1) + '번 줄')
    input.spellcheck = false
    input.required = true
    const listen = button(row, 'hearString-' + (index + 1), '듣기', () => previewString(openPitch(input, index)))
    listen.hidden = !previewString
    return { row, input, listen }
  })
  const frets = number(tuning, 'fretCount', '마지막 프렛', saved.frets, 1, 127)
  const capo = number(tuning, 'capo', '카포 프렛', saved.capo, 0, saved.frets)
  const setup = add(tuning, 'small')
  setup.setAttribute('role', 'status')
  const keep = field(tuning, 'keep', '바꿀 때', [['pitch', '실음 유지 · 운지 변경'], ['frets', '운지 유지 · 실음 변경']])
  const selected = () => strings.slice(0, Number(count.value))
  const read = () => ({ tuning: selected().map(({ input }, i) => readString(input, i)), capo: capo.valueAsNumber,
    frets: frets.valueAsNumber, keep: keep.value, label: label.value })
  const retune = actions(tuning, 'retune', '조율 적용', () => planTuning(tree, score, pos, read()),
    change => apply(change, {}, () => drafts.delete(pos.staff)))

  function openPitch(input, index) {
    const last = integer(frets.valueAsNumber, 1, 127, '마지막 프렛')
    const start = integer(capo.valueAsNumber, 0, last, '카포')
    return integer(readString(input, index) + start, 0, 127, '개방현')
  }
  function refresh() {
    retune.clear()
    let changed = true
    const last = frets.valueAsNumber
    capo.max = Number.isInteger(last) ? String(last) : ''
    for (const [index, { row, input, listen }] of strings.entries()) {
      row.hidden = input.disabled = index >= Number(count.value)
      listen.disabled = true
      if (row.hidden) continue
      try {
        const pitch = openPitch(input, index)
        listen.disabled = !previewString
        listen.setAttribute('aria-label', (index + 1) + '번 줄 ' + name(pitch) + ' 듣기')
      } catch (error) { listen.setAttribute('aria-label', error.message) }
    }
    const conflict = prior && !same(prior.base, saved)
    setup.classList.remove('is-error')
    try {
      if (conflict) throw new Error('편집 중 악기의 조율이 바뀌었습니다. 입력을 되돌린 뒤 다시 확인하세요.')
      const values = read()
      integer(values.frets, 1, 127, '마지막 프렛')
      integer(values.capo, 0, last, '카포')
      const open = values.tuning.map(n => name(integer(n + values.capo, 0, 127, '카포를 댄 개방현')))
      preset.value = presets.find(([, pitches]) => sameTuning(pitches, values.tuning))?.[0] ?? ''
      changed = !same(saved, values)
      setup.textContent = open.join(' · ') + ' / 카포 기준 0~' + (last - values.capo) + '프렛'
    } catch (error) {
      setup.classList.add('is-error')
      setup.textContent = error.message
      preset.value = ''
    }
    if (changed) drafts.set(pos.staff, { base: prior?.base ?? saved, count: count.value, capo: capo.value,
      frets: frets.value, label: label.value, keep: keep.value, strings: strings.map(({ input }) => input.value) })
    else drafts.delete(pos.staff)
    retune.block(!!conflict || !changed)
    pending(changed)
  }
  function restore(draft) {
    count.value = draft?.count ?? String(saved.tuning.length)
    const inputs = draft?.strings ?? saved.tuning.map(name)
    for (const [index, row] of strings.entries()) row.input.value = inputs[index] ?? ''
    frets.value = draft?.frets ?? String(saved.frets)
    capo.value = draft?.capo ?? String(saved.capo)
    label.value = draft?.label ?? saved.label
    keep.value = draft?.keep ?? 'pitch'
    refresh()
  }
  button(tuning, 'resetTuning', '입력 되돌리기', () => { prior = undefined; restore() })
  preset.onchange = () => {
    if (!preset.value) return strings[0].input.focus()
    const pitches = tunings[preset.value]
    count.value = String(pitches.length)
    for (const [i, note] of pitches.entries()) strings[i].input.value = name(note)
    refresh()
  }
  for (const input of [...strings.map(s => s.input), count, label, frets, capo, keep])
    input.oninput = input.onchange = refresh
  restore(prior)
}
