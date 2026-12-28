import { tunings } from '../studio-sheet.mjs'
import { makeOption } from './gp-option.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'

const pitches = ['C', 'D♭', 'D', 'E♭', 'E', 'F', 'F♯', 'G', 'A♭', 'A', 'B♭', 'B']
const octaves = [2, 3, 4, 5, 6]
const middle = 4
const steps = pitches.length
const first = (octaves[0] - middle) * steps
const end = (octaves.at(-1) + 1 - middle) * steps
const offered = value => Number.isInteger(value) && value >= first && value < end

// A single display offset can only compensate a uniform change on
// every string. The standard guitar and bass sound an octave below the page.
const references = new Map([
  ['Guitar', -steps], ['7현 기타', -steps], ['8현 기타', -steps],
  ['Bass', -steps], ['5현 베이스', -steps], ['Ukulele', 0],
])

function referenceFor({ tree, score, pos, place }) {
  const { staff } = place
  if (!staff.isStringed || staff.track.staves.length !== 1) return
  const { tuning, capo } = writtenInstrument(tree, score, pos)
  const matches = []
  for (const [name, base] of references) {
    const standard = tunings[name]
    if (tuning.length !== standard.length) continue
    const delta = tuning[0] - standard[0]
    if (!tuning.every((pitch, i) => pitch - standard[i] === delta)) continue
    const value = base + delta + capo - staff.transpositionPitch
    if (offered(value)) matches.push({ name, value })
  }
  if (matches.length === 1) return matches[0]
}

export function pitchControls(area, context) {
  const { staff } = context.place
  const current = staff.displayTranspositionPitch
  if (staff.track.staves.some(s => s.isPercussion)) return () => undefined
  const group = document.createElement('fieldset')
  group.innerHTML = `
    <legend>이조 악기 · 표시 기준</legend>
    <label>C4를 적을 때 실음<select data-gp-field="trackPitch"></select></label>
    <label>실음 옥타브<select data-gp-field="trackOctave"></select></label>
    <output aria-live="polite"></output>
    <small>오선보와 조표만 바꿉니다. 프렛과 재생 음은 그대로입니다.</small>`
  area.append(group)
  const [pitch, octave] = group.querySelectorAll('select')
  const result = group.querySelector('output')
  if (!offered(current) || !staff.track.staves.every(s => s.displayTranspositionPitch === current)) {
    group.disabled = true
    for (const row of group.querySelectorAll('label,small')) row.hidden = true
    result.textContent = '보표마다 기보 기준이 다르거나 실음이 C2~B6 범위를 벗어납니다.'
    return () => undefined
  }
  pitch.append(...pitches.map((name, i) => makeOption(name, i)))
  octave.append(...octaves.map(n => makeOption(n, n)))
  const read = () => (Number(octave.value) - middle) * steps + Number(pitch.value)
  function explain() {
    const value = read()
    result.textContent = '기보 C4 → 실음 ' + pitches[pitch.value] + octave.value +
      (value === 0 ? ' · 실음과 같음' : ' · ' + (value > 0 ? '+' : '') + value + '반음')
  }
  function select(value) {
    const shift = Math.floor(value / steps)
    octave.value = String(middle + shift)
    pitch.value = String(value - shift * steps)
    explain()
  }
  pitch.onchange = octave.onchange = explain
  select(current)
  try {
    const reference = referenceFor(context)
    if (reference) {
      const button = document.createElement('button')
      button.type = 'button'
      button.dataset.gpAction = 'trackTuningPitch'
      button.textContent = reference.name + ' 기준 조율과 카포 반영'
      button.onclick = () => {
        select(reference.value)
        pitch.dispatchEvent(new Event('change', { bubbles: true }))
      }
      group.append(button)
    }
  } catch (error) {
    const message = document.createElement('small')
    message.textContent = error.message
    group.append(message)
  }
  return () => read() === current ? undefined : read()
}
