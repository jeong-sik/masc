import { makeOption } from './gp-option.mjs'

// The inspector is rebuilt on every selection, including failed writes.
// Keep only form values in this window. Never retain GP documents, SVGs or
// editor callbacks in a draft. A GP row id alone can be shared or recycled.
const windows = new WeakMap()

export function pendingDiagrams(host, tree) {
  const session = windows.get(host)
  return !!session?.items.size && tree.order.some(id => session.parts.has(tree.parts.get(id)))
}

// Register parts on the other inspector tabs too. A musician may replace
// the last original track from the track panel before reopening a diagram.
export function diagramSession(host, tree, archiveId = tree.parts) {
  let session = windows.get(host)
  if (!session || session.owner !== archiveId) {
    session = { owner: archiveId, items: new Map(), parts: new WeakSet() }
    windows.set(host, session)
  }
  for (const part of tree.parts.values()) session.parts.add(part)
  return session
}

function toolbar(kind) {
  const area = document.createElement('fieldset')
  area.dataset.diagramDrafts = kind
  area.innerHTML = '<legend></legend><label>초안<select data-gp-field="diagramDraft"></select></label>' +
    '<button type="button" data-gp-action="restoreDiagramDraft">현재 박으로 옮기기</button>' +
    '<button type="button" data-gp-action="discardDiagramDraft">초안 버리기</button><small role="status"></small>'
  area.querySelector('legend').textContent = kind === 'chord' ? '적용 전 코드' : '적용 전 음계도'
  const [restore, discard] = area.querySelectorAll('button')
  return { area, restore, discard, list: area.querySelector('select'), hint: area.querySelector('small') }
}

export function diagramDraft(context, kind, editor) {
  const { host, tree, archiveId, revision, score, pos, apply } = context
  const session = context.diagramSession ?? diagramSession(host, tree, archiveId)
  const { items } = session
  // An archive revision identifies an immutable arrangement, even after
  // undo. A note cursor or range anchor can move within the same target.
  const { track, staff, voice, bar, beat } = pos
  const key = [kind, revision, track, staff, voice, bar, beat].join('/')
  const location = [track + 1 + ' · ' + score.tracks[track].name, staff + 1 + '보표',
    voice + 1 + '성부', bar + 1 + '마디', beat + 1 + '번째 박'].join(' · ')
  const setup = JSON.stringify(editor?.instrument ?? null)
  const initial = editor?.read()
  const pristine = JSON.stringify(initial?.value)
  const { area, restore, discard, list, hint } = toolbar(kind)
  const compatible = item => !!editor && setup === item.setup
  const active = () => host.contains(area) && session === windows.get(host)
  const current = items.get(key)
  if (current && compatible(current)) editor.load(current.state, false)

  function explain() {
    const picked = items.get(list.value)
    if (!picked) return
    list.title = list.selectedOptions[0].textContent
    restore.disabled = items.has(key) || !compatible(picked)
    if (key === list.value) hint.textContent = '현재 박의 초안입니다. 적용하기 전까지는 악보에 저장되지 않습니다.'
    else if (!editor) hint.textContent = '도표를 놓을 수 있는 박을 고르세요.'
    else if (!compatible(picked)) hint.textContent = '조율과 카포, 프렛 수가 같은 보표를 고르세요.'
    else if (items.has(key)) hint.textContent = '현재 박의 초안을 먼저 적용하거나 버리세요.'
    else hint.textContent = '옮긴 뒤 이 박에 적용해야 악보에 저장됩니다.'
  }

  function show() {
    const selection = list.value
    list.replaceChildren()
    for (const [id, item] of items) {
      if (item.kind !== kind) continue
      const label = id === key ? '현재 박' : item.location
      const prior = item.revision === revision ? '' : item.revision ? ' · 이전 편집 ' + item.revision : ' · 처음 연 악보'
      list.append(makeOption(label + prior + ' · ' + (item.state.value.name || '이름 없음'), id))
    }
    area.hidden = !list.options.length
    if (items.has(key)) list.value = key
    else if (items.has(selection)) list.value = selection
    explain()
  }

  let committed = false
  function remember() {
    if (committed || !active() || !host.contains(editor.panel)) return
    const state = editor.read()
    if (JSON.stringify(state.value) === pristine) {
      if (items.delete(key)) show()
      return
    }
    const prior = items.get(key)
    items.set(key, { kind, location, revision, state, setup })
    if (!prior || prior.state.value.name !== state.value.name) show()
  }

  list.onchange = explain
  restore.onclick = () => {
    const selected = list.value, item = items.get(selected)
    if (!active() || !item || items.has(key) || !compatible(item)) return
    editor.load(item.state, true)
    items.delete(selected)
    remember()
    show()
  }
  discard.onclick = () => {
    if (!active()) return
    if (editor && list.value === key) editor.load(initial, false)
    items.delete(list.value)
    show()
  }
  show()
  // Don't move a control under the pointer when the first edit is made.
  if (area.hidden) host.append(area)
  else host.prepend(area)
  if (!editor) return
  for (const type of ['input', 'change', 'click']) editor.panel.addEventListener(type, remember)
  editor.panel.addEventListener('keydown', event => {
    if (['Enter', 'Backspace', 'Delete'].includes(event.key)) remember()
  })
  return change => {
    if (committed || !active()) return
    remember()
    return apply(change, {}, () => {
      committed = true
      items.delete(key)
    })
  }
}
