import { adjustableDegrees, chordBody } from './chord-formula.mjs'
import { chordNamed } from './harmony.mjs'

// A change affects the construction, never the checkbox that omits a
// string from a voicing. Derive all controls from the accepted name.
export function degreeFields(host, apply) {
  const doc = host.ownerDocument
  const summary = doc.createElement('summary')
  const controls = doc.createElement('div')
  controls.className = 'ms-chord-degrees'
  host.append(summary, controls)
  let parts

  function propose(degree, value) {
    const alterations = new Map(parts.alterations)
    if (value === 'base') alterations.delete(degree)
    else alterations.set(degree, value)
    return chordBody({ ...parts, alterations })
  }

  const selects = adjustableDegrees.map(degree => {
    const label = doc.createElement('label')
    const select = doc.createElement('select')
    select.dataset.chordDegree = String(degree)
    for (const [value, title] of [['base', '기본'], ['b', '♭'], ['', '♮'], ['#', '♯']]) {
      const option = doc.createElement('option')
      option.value = value
      option.textContent = title
      select.append(option)
    }
    select.onchange = () => {
      if (!parts) return
      const name = propose(degree, select.value)
      if (!chordNamed(name)) return show(parts)
      apply(name)
    }
    label.append(degree + '도', select)
    controls.append(label)
    return { select, degree }
  })

  function show(value) {
    parts = value
    summary.textContent = parts?.alterations.size ? '구성음 조절 · ' + chordBody(parts) : '구성음 조절'
    for (const { select, degree } of selects) {
      select.disabled = !parts
      select.value = parts?.alterations.get(degree) ?? 'base'
      if (!parts) continue
      for (const option of select.options)
        option.disabled = !chordNamed(propose(degree, option.value))
    }
  }
  return show
}
