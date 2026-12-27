import { defaultInterpretation, interpretation, interpretationLimits } from '../score-interpretation.mjs'
import { makeOption } from './gp-option.mjs'

const examples = {
  pick: { name: '피크', value: { ...defaultInterpretation, accent: 3, palm: 75 } },
  fingers: { name: '손가락', value: { ...defaultInterpretation, accent: 1, ring: true } },
  strum: { name: '스트럼', value: { ...defaultInterpretation, accent: 2, brush: 72 } },
}

const fields = Object.keys(defaultInterpretation)
const same = (a, b) => fields.every(key => a[key] === b?.[key])
const drafts = new WeakMap()

export function pendingInterpretation(host, tree) {
  const parts = drafts.get(host)
  return !!parts && tree.order.some(id => {
    const draft = parts.get(tree.parts.get(id))
    const saved = tree.interpretation.get(id) ?? defaultInterpretation
    return draft && Object.keys(draft.patch).some(key => draft.patch[key] !== saved[key])
  })
}

function writeStyle(track, id, value) {
  return (tree, score) => {
    if (score.tracks[track.index] !== track || tree.order[track.index] !== id)
      throw new Error('트랙이 바뀌었습니다. 연주할 트랙을 다시 선택하세요.')
    if (same(value, defaultInterpretation)) tree.interpretation.delete(id)
    else tree.interpretation.set(id, value)
    const expected = new Map(tree.interpretation)
    return next => {
      const actual = next.tree.interpretation
      if (expected.size !== actual.size || Array.from(expected).some(([key, row]) => !same(row, actual.get(key))))
        throw new Error('다시 연 사본에서 트랙 연주 설정이 달라져 편집을 취소했습니다.')
    }
  }
}

export function interpretationTools({ host, tree, score, pos, apply }) {
  const track = score.tracks[pos.track]
  if (track.staves.some(staff => staff.isPercussion)) return
  const id = tree.order[pos.track], part = tree.parts.get(id)
  const saved = tree.interpretation.get(id) ?? defaultInterpretation
  const parts = drafts.get(host) ?? new WeakMap()
  drafts.set(host, parts)

  const area = document.createElement('fieldset')
  area.innerHTML = `<legend></legend>
    <label>연주 예시<select data-gp-field="interpretationPreset"><option value="" disabled>직접 조절</option></select></label>
    <label>강박 강조 (dB)<input type="number" step="1" required data-gp-field="interpretationAccent"></label>
    <label>팜 뮤트 길이 (%)<input type="number" step="1" required data-gp-field="interpretationPalm"></label>
    <label>화음 긁기 (틱)<input type="number" step="1" required data-gp-field="interpretationBrush"></label>
    <small>팜 뮤트로 짧아진 길이가 100%입니다. 긁기는 첫 음과 마지막 음의 시간차입니다. 0이면 동시에, 양수는 낮은 음부터, 음수는 높은 음부터 연주합니다.</small>
    <label>자동 울림<input type="checkbox" data-gp-field="interpretationRing"></label>
    <label>울림을 끊는 기준<select data-gp-field="interpretationMode">
      <option value="string">줄</option><option value="key">음높이</option></select></label>
    <small>같은 줄이나 음높이의 다음 음, 이 성부의 쉼표, 곡 끝에서 울림이 멎습니다. 개별 발음과 주법이 우선합니다.</small>
    <button type="button" class="ms-primary" data-gp-action="applyInterpretation">트랙에 적용</button>
    <button type="button" data-gp-action="resetInterpretation">트랙 연주 초기화</button>
    <button type="button" data-gp-action="discardInterpretation">입력 취소</button>
    <small role="status"></small>`
  const legend = area.querySelector('legend')
  legend.textContent = '트랙 연주 · ' + (pos.track + 1) + ' ' + track.name
  legend.style.overflowWrap = 'anywhere'
  host.append(area)
  const field = key => area.querySelector('[data-gp-field="interpretation' + key + '"]')
  const preset = field('Preset'), ring = field('Ring'), mode = field('Mode')
  const numbers = { accent: field('Accent'), palm: field('Palm'), brush: field('Brush') }
  const [save, reset, discard] = area.querySelectorAll('button')
  const status = area.querySelector('[role=status]')
  if (!track.staves.some(staff => staff.isStringed)) {
    mode.options[0].textContent = '자동 · 음높이'
    mode.disabled = true
  }
  for (const [key, { name, value }] of Object.entries(examples)) {
    const summary = [name, '+' + value.accent + ' dB', value.palm + '%', value.brush + '틱', value.ring ? '울림 켬' : '울림 끔']
    preset.append(makeOption(summary.join(' · '), key))
  }

  function load(value) {
    for (const [key, input] of Object.entries(numbers)) input.value = String(value[key])
    ring.checked = value.ring
    mode.value = value.mode
    update()
  }

  function update() {
    if (!host.contains(area)) return
    const value = { mode: mode.value, ring: ring.checked }
    for (const [key, input] of Object.entries(numbers)) {
      input.setAttribute('aria-invalid', String(!input.validity.valid))
      value[key] = input.valueAsNumber
    }
    preset.value = Object.keys(examples).find(key => same(value, examples[key].value)) ?? ''
    // A track keeps its identity on reorder. After undo, overlay only the
    // edited fields on its restored settings so a stale form cannot replace them.
    const base = parts.get(part)?.base ?? saved
    const patch = Object.fromEntries(fields.filter(key => value[key] !== saved[key] && !Number.isNaN(value[key]))
      .map(key => [key, value[key]]))
    if (Object.keys(patch).length) parts.set(part, { base, patch })
    else parts.delete(part)
    discard.disabled = same(value, saved)
    reset.disabled = discard.disabled && !tree.interpretation.has(id)
    save.disabled = true
    try {
      const next = interpretation(value)
      save.disabled = discard.disabled
      status.className = ''
      status.textContent = save.disabled ? '' : same(base, saved) ? '트랙에 적용하기 전까지 연주는 바뀌지 않습니다.'
        : '트랙 설정이 바뀌어 입력한 항목만 복원했습니다. 적용할 값을 확인하세요.'
      return next
    } catch (error) {
      status.className = 'is-error'
      status.textContent = error.message
    }
  }

  function write(clear) {
    if (!host.contains(area)) return
    const next = update()
    if (clear ? reset.disabled : save.disabled) return
    if (clear && !tree.interpretation.has(id)) return load(saved)
    apply(writeStyle(track, id, clear ? defaultInterpretation : next), {}, () => parts.delete(part))
  }

  for (const [key, input] of Object.entries(numbers)) {
    const [min, max] = interpretationLimits[key]
    input.min = String(min)
    input.max = String(max)
    input.title = min + ' ~ ' + max
    input.oninput = input.onchange = update
    input.onkeydown = event => {
      if (event.key !== 'Enter' || event.repeat || event.isComposing) return
      event.preventDefault()
      write(false)
    }
  }
  preset.onchange = () => {
    if (Object.hasOwn(examples, preset.value)) load(examples[preset.value].value)
    else update()
  }
  ring.onchange = mode.onchange = update
  save.onclick = () => write(false)
  reset.onclick = () => write(true)
  discard.onclick = () => load(saved)
  load({ ...saved, ...parts.get(part)?.patch })
}
