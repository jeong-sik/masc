import { box, button, element, group, number, withNone } from './gp-inspector-fields.mjs'
import { beatMarks, noteMarks, pitchCurve, readMark, setMark, setPitchCurve } from './gp-marks.mjs'
import { setHarmonicFret, setTrill } from './gp-pitches.mjs'
import { makeOption } from './gp-option.mjs'
import { property, textOf } from './gp-tree.mjs'

// A rest, a note and an empty voice expose different actions. When the
// controls fit, keep their focus and scroll position and change their target.
const panels = new WeakMap()
function shape(place) {
  return {
    note: !!place.head, beat: !!place.pulse,
    harmonic: !!property(place.head, 'HarmonicType'), string: !!property(place.head, 'String'),
  }
}
export function updateEffects(host, place, pos, apply) {
  const panel = panels.get(host.firstElementChild)
  if (!panel) return false
  const next = shape(place)
  if (Object.keys(next).some(key => next[key] !== panel.layout[key])) return false
  panel.show(place, pos, apply)
  return true
}

function value(input, next) {
  const text = String(next)
  if (input.value !== text) input.value = text
}

function marks(area, items, send, updates) {
  const flags = element(area, 'div')
  flags.className = 'ms-gp-flags'
  for (const item of items) {
    if (item.options) {
      const options = withNone(item.options)
      const field = box(area, item.key, item.label, '', options)
      field.onchange = () => send(pos => setMark(pos, item.key, field.value))
      // An unfamiliar GP value belongs to that one note. Do not leave it
      // as a choice for the next one or silently select the first entry.
      let extra
      updates.push(place => {
        const current = readMark(place, item)
        if (extra && extra.value !== current) {
          extra.remove()
          extra = undefined
        }
        if (!extra && !Object.hasOwn(options, current)) {
          extra = makeOption('기존 값 · ' + current, current)
          field.prepend(extra)
        }
        value(field, current)
      })
    } else {
      let pressed
      const bit = button(flags, item.key, item.label, () => send(pos => setMark(pos, item.key, !pressed)))
      updates.push(place => {
        const next = readMark(place, item)
        if (pressed !== next) bit.setAttribute('aria-pressed', String(next))
        pressed = next
      })
    }
  }
}

function curveForm(host, arm, send, updates) {
  const id = arm ? 'arm' : 'bend'
  const area = group(host, (arm ? '트레몰로 암' : '벤드') + ' · 4칸 = 온음')
  const inputs = Object.entries({ start: ['시작', 0], peak: ['중간', arm ? -4 : 4], end: ['끝', arm ? 0 : 4],
    from: ['중간 시작 %', 50], to: ['중간 끝 %', 75] }).map(([key, [label, initial]]) =>
    [key, box(area, id + '-' + key, label, initial), initial])
  button(area, id, '곡선 적용', () => send(pos => setPitchCurve(pos, arm,
    Object.fromEntries(inputs.map(([key, input]) => [key, number(input)])))))
  const clear = button(area, id + '-clear', '해제', () => send(pos => setPitchCurve(pos, arm, null)))
  updates.push(place => {
    const curve = pitchCurve(place, arm)
    for (const [key, input, initial] of inputs) value(input, curve ? curve[key] : initial)
    if (clear.disabled !== !curve) clear.disabled = !curve
  })
}

export function effects({ host, place, pos, apply }) {
  const layout = shape(place)
  const content = host.ownerDocument.createDocumentFragment()
  const updates = []
  let target, write
  function send(change) {
    if (host.firstElementChild === first && !host.hidden) write(change(target))
  }
  function show(here, next, submit) {
    target = next
    write = submit
    for (const update of updates) update(here)
  }
  if (layout.note) {
    const properties = group(content, '선택한 음')
    marks(properties, noteMarks, send, updates)
    if (layout.harmonic) {
      const fret = box(properties, 'harmonicFret', '하모닉스 위치', 0)
      fret.step = 'any'
      button(properties, 'setHarmonicFret', '위치 적용', () => send(pos => setHarmonicFret(pos, number(fret))))
      updates.push(here => value(fret, Number(textOf(property(here.head, 'HarmonicFret'), 'HFret'))))
    }
    const trill = box(properties, 'trill', '트릴 MIDI 음높이', '')
    trill.type = 'number'
    button(properties, 'setTrill', '트릴 적용', () => send(pos => setTrill(pos, trill.value ? number(trill) : null)))
    updates.push(here => value(trill, textOf(here.head, 'Trill')))
    if (layout.string) curveForm(content, false, send, updates)
  } else element(content, 'p', '음표를 넣으면 주법을 고를 수 있습니다.')
  if (layout.beat) {
    marks(group(content, '박 전체'), beatMarks, send, updates)
    curveForm(content, true, send, updates)
  }
  const first = content.firstElementChild
  show(place, pos, apply)
  panels.set(first, { layout, show })
  host.append(content)
}
