import { defaultNoteSound, noteSound, noteSoundLimits } from '../score-expression.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'
import { beatSpan, isBeatRange, passageName } from './gp-beat-selection.mjs'
import { diagramSession } from './gp-diagram-drafts.mjs'
import { makeOption } from './gp-option.mjs'
import { performanceSelection } from './gp-performance-edit.mjs'
import { selectedBars } from './gp-selection.mjs'

const windows = new WeakMap()

export function pendingPerformance(host, tree) {
  const session = windows.get(host)
  return !!session?.drafts.size && tree.order.some(id => session.owner.parts.has(tree.parts.get(id)))
}

function sessionFor({ host, tree, archiveId, diagramSession: current }) {
  const owner = current ?? diagramSession(host, tree, archiveId)
  let session = windows.get(host)
  if (session?.owner !== owner) {
    session = { owner, drafts: new Map() }
    windows.set(host, session)
  }
  return session
}

function ranges(pos) {
  const { voice, bar, beat, note, anchor = bar } = pos
  const point = (voice + 1) + '성부 ' + (bar + 1) + '마디 ' + (beat + 1) + '번째 박'
  const choices = {
    note: { label: '선택한 음', target: point + (note < 0 ? '' : ' ' + (note + 1) + '번째 음'), path: [voice, bar, beat, note] },
    chord: { label: '이 박의 모든 음', target: point + ' 전체', path: [voice, bar, beat] },
  }
  if (isBeatRange(pos)) {
    const { start, end } = beatSpan(pos)
    choices.beats = { label: '선택한 박', target: (voice + 1) + '성부 ' + passageName(pos),
      path: [voice, start.bar, start.beat, end.bar, end.beat] }
  }
  const { first, last } = selectedBars(pos)
  choices.bars = { label: '마디 전체', target: passageName({ anchor, bar }) + ' · 모든 성부', path: [first, last] }
  return choices
}

// Keep only changed fields. A revision or selection change can put different
// notes under the same cursor, so moving a draft there is an explicit action.
function draftControls(host, session, revision, reload) {
  const { drafts } = session
  const area = document.createElement('fieldset')
  area.innerHTML = `<legend>적용 전 발음</legend>
    <label>초안<select data-gp-field="performanceDraft"></select></label>
    <button type="button" data-gp-action="restorePerformanceDraft">현재 선택으로 옮기기</button>
    <button type="button" data-gp-action="discardPerformanceDraft">초안 버리기</button>
    <small>바꾼 항목만 옮깁니다. 발음을 적용해야 사본에 저장됩니다.</small>`
  host.append(area)
  const list = area.querySelector('select')
  const [restore, discard] = area.querySelectorAll('button')
  let key, writable
  const active = () => host.contains(area) && windows.get(host) === session
  function explain() {
    const item = drafts.get(list.value)
    restore.disabled = !item || !writable || drafts.has(key)
    list.title = list.selectedOptions[0]?.textContent ?? ''
  }
  list.onchange = explain
  restore.onclick = () => {
    if (!active() || restore.disabled) return
    const item = drafts.get(list.value)
    drafts.delete(list.value)
    reload(item.patch)
  }
  discard.onclick = () => {
    if (!active()) return
    drafts.delete(list.value)
    if (list.value === key) reload()
    else refresh(key, writable)
  }
  function refresh(id, enabled) {
    key = id
    writable = enabled
    const previous = list.value
    list.replaceChildren()
    for (const [id, item] of drafts) {
      const label = id === key ? '현재 선택' : item.location
      const version = item.revision === revision ? '' : ' · 이전 편집 ' + item.revision
      list.append(makeOption(label + version, id))
    }
    area.hidden = !drafts.size
    if (drafts.has(key)) list.value = key
    else if (drafts.has(previous)) list.value = previous
    explain()
  }
  return refresh
}

export function performanceTools(context) {
  const { host, score, pos, apply, revision } = context
  const session = sessionFor(context)
  const area = document.createElement('fieldset')
  area.innerHTML = `<legend>음표 발음</legend>
    <label>적용 범위<select data-gp-field="performanceScope"></select></label>
    <small data-selection></small>
    <label>길이 (%)<input type="number" step="1" data-gp-field="performanceDuration"></label>
    <label>시작 (틱)<input type="number" step="1" data-gp-field="performanceOffset"></label>
    <label>세기 (dB)<input type="number" step="1" data-gp-field="performanceDb"></label>
    <small>4분음표는 ` + ticksPerQuarter + `틱입니다. 음수는 시작을 앞당기고 양수는 늦춥니다. 곡 시작보다 앞설 수 없습니다.</small>
    <button type="button" class="ms-primary" data-gp-action="applyPerformance">발음 적용</button>
    <button type="button" data-gp-action="resetPerformance">발음 초기화</button>
    <small role="status"></small>
    <small>기보와 박자를 유지합니다. 발음은 GP 사본에 Studio 전용 설정으로 저장됩니다.</small>`
  host.append(area)
  const scope = area.querySelector('select'), summary = area.querySelector('[data-selection]')
  const status = area.querySelector('[role=status]')
  const [save, reset] = area.querySelectorAll('button')
  const inputs = { duration: area.querySelector('[data-gp-field=performanceDuration]'),
    offset: area.querySelector('[data-gp-field=performanceOffset]'), db: area.querySelector('[data-gp-field=performanceDb]') }
  const choices = ranges(pos)
  for (const [id, { label }] of Object.entries(choices)) scope.append(makeOption(label, id))
  const { track, staff, voice, bar, beat, note, anchor = bar, anchorBeat } = pos
  const cursor = [track, staff, voice, bar, beat, note, anchor, anchorBeat].join('/')
  const previous = session.current
  scope.value = previous?.cursor === cursor && (previous.revision === revision || previous.written)
    ? previous.scope : isBeatRange(pos) ? 'beats' : bar !== anchor ? 'bars' : 'note'
  const showDrafts = draftControls(host, session, revision, load)
  const active = () => host.contains(area) && windows.get(host) === session
  let key, selection, location

  function load(patch) {
    if (!active()) return
    session.current = { cursor, scope: scope.value, revision }
    try {
      selection = performanceSelection(context, scope.value)
    } catch (error) {
      selection = null
      summary.textContent = error.message
      status.textContent = ''
      save.disabled = reset.disabled = true
      for (const input of Object.values(inputs)) input.disabled = true
      showDrafts(null, false)
      return
    }
    const { target, path } = choices[scope.value]
    key = [revision, track, staff, scope.value, ...path].join('/')
    location = (track + 1) + ' · ' + score.tracks[track].name + ' · 보표 ' + (staff + 1) + ' · ' + target
    const { count, common, modified, skipped } = selection
    const omitted = Array.from(skipped, ([label, n]) => label + ' ' + n + '개')
    summary.textContent = target + ' · 대상 ' + count + '개 · 설정된 음 ' + modified + '개' +
      (omitted.length ? ' · 제외 ' + omitted.join(', ') : '')
    const initial = patch ?? session.drafts.get(key)?.patch ?? {}
    for (const [name, input] of Object.entries(inputs)) {
      input.disabled = !count
      input.required = Object.hasOwn(common, name)
      input.placeholder = count && !input.required ? '각 음 유지' : ''
      input.value = String(initial[name] ?? common[name] ?? '')
    }
    update()
  }

  function update() {
    if (!selection || !active()) return
    save.disabled = true
    status.className = ''
    if (!selection.count) {
      reset.disabled = true
      status.textContent = '발음을 따로 바꿀 수 있는 음이 없습니다. 다른 음이나 구간을 고르세요.'
      showDrafts(key, false)
      return
    }
    const patch = {}
    for (const [name, input] of Object.entries(inputs)) {
      input.setAttribute('aria-invalid', String(!input.validity.valid))
      if (input.value && input.valueAsNumber !== selection.common[name]) patch[name] = input.valueAsNumber
    }
    const changed = Object.keys(patch).length > 0
    if (changed) session.drafts.set(key, { location, revision, patch })
    else session.drafts.delete(key)
    showDrafts(key, true)
    const invalid = Object.values(inputs).some(input => !input.validity.valid)
    reset.disabled = !selection.modified && !changed && !invalid
    try {
      noteSound({ ...defaultNoteSound, ...patch })
      if (invalid) throw new Error('숫자를 확인하세요.')
      save.disabled = !changed
      status.textContent = changed ? '바꾼 항목만 적용합니다.' : ''
      return patch
    } catch (error) {
      status.className = 'is-error'
      status.textContent = error.message
    }
  }

  function write(clear) {
    if (!active() || !selection) return
    const patch = update()
    if (clear ? reset.disabled : save.disabled) return
    if (clear && !selection.modified) {
      session.drafts.delete(key)
      load()
      return
    }
    const change = selection.change(clear ? defaultNoteSound : patch)
    apply(change, {}, () => {
      session.current.written = true
      session.drafts.delete(key)
    })
  }
  scope.onchange = () => load()
  for (const [name, input] of Object.entries(inputs)) {
    const [min, max] = noteSoundLimits[name]
    input.min = String(min)
    input.max = String(max)
    input.title = min + ' ~ ' + max
    input.oninput = input.onchange = update
    input.onkeydown = event => {
      if (event.key !== 'Enter' || event.isComposing || event.repeat) return
      event.preventDefault()
      write(false)
    }
  }
  save.onclick = () => write(false)
  reset.onclick = () => write(true)
  load()
}
