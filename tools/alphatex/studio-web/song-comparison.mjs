import { makeOption } from './gp-option.mjs'
import { writeLabel } from './studio-labels.mjs'
import { compareReferences } from './song-comparison-matches.mjs'

export { comparePassage } from './song-comparison-matches.mjs'

const ratio = (same, total) => Math.round(100 * same / total) + '% (' + same + '/' + total + ')'

function description(result) {
  if (result.kind === 'failure') return result.message
  if (result.kind === 'short-selection') return '선택한 트랙에서 시작 시각이 다른 음을 둘 이상 골라 주세요.'
  if (result.kind === 'short-reference') return '비교할 곡에 ' + result.count + '번 이상 음을 내는 선율 트랙이 없어요.'
  const { bars, track, firstTick, lastTick, hits, count, transposition } = result
  const passage = bars ? bars.firstBar + '–' + bars.lastBar + '마디' : firstTick + '–' + lastTick + ' tick'
  const shift = transposition ? ' · ' + (transposition > 0 ? '+' : '') + transposition + '반음' : ''
  return track + ' ' + passage + ' · 합계 ' + ratio(hits.total, 3 * count - 2) +
    ' · 음정 ' + ratio(hits.intervals, count - 1) + shift +
    ' · 리듬 ' + ratio(hits.gaps + hits.lengths, count * 2 - 1) +
    ' · 시작 간격 ' + hits.gaps + '/' + (count - 1) + ' · 길이 ' + hits.lengths + '/' + count
}

function catalog(projects, current) {
  const other = projects.filter(p => p.id !== current && p.kind !== 'audio')
  const titles = new Map(), choices = new Map()
  for (const { title } of other) titles.set(title, (titles.get(title) ?? 0) + 1)
  for (const [index, { id, title, kind }] of other.entries()) {
    if (!id || choices.has(id)) throw new Error('곡 식별자를 구분할 수 없습니다. 보관함을 다시 확인하세요.')
    // Show a distinct prefix even when a phone clips the ID after a long title.
    const label = titles.get(title) > 1 ? (index + 1) + '. ' + title + ' · ' + kind + ' · ' + id
      : title + ' · ' + kind
    choices.set(id, { id, label, kind })
  }
  return choices
}

function buttonFor(action, choice, text) {
  const button = document.createElement('button')
  button.type = 'button'
  button.dataset.compare = action
  button.dataset.project = choice.id
  button.textContent = text
  return button
}

// Only the musician's explicit choice opens another project. The idea panel
// gets the aggregate evidence, never a project identifier, title or clip.
export function comparisonPanel(host, actions, onEvidence = () => {}) {
  host.innerHTML = `<button type="button" data-compare="list">다른 곡 고르기</button>
    <select aria-label="비교할 곡" data-compare="reference" hidden></select>
    <button type="button" data-compare="add" hidden>＋ 담기</button>
    <button type="button" data-compare="clear" hidden>모두 빼기</button>
    <button type="button" data-compare="start" hidden>선택 구간과 비교</button>
    <button type="button" data-compare="cancel" hidden>중단</button>
    <ul data-compare="picked" aria-label="비교할 곡 목록" hidden></ul>
    <output data-compare="result" role="status"></output>
    <button type="button" data-compare="here" hidden>A · 현재 구간 듣기</button>
    <button type="button" data-compare="there" hidden>B · 비교 구간 듣기</button>
    <button type="button" data-compare="stop" hidden>듣기 중지</button>
    <details><summary>비교 기준</summary>
      <p>한 곡은 바로 비교할 수 있습니다. 여러 곡은 담은 순서로 비교합니다. 비교를 시작할 때만 곡을 엽니다.</p>
      <p>같이 시작하는 음 중 가장 높은 음을 셉니다. 드럼과 앞에서 이어지는 음은 뺍니다.</p>
      <p>같은 개수의 음을 연달아 대조합니다. 음정의 방향과 거리, 시작 간격, 음 길이가 같은 횟수를 합산합니다. 동점이면 먼저 담은 곡이 앞에 옵니다.</p>
    </details>
    <ol data-compare="matches" aria-label="비교 결과에서 B로 들을 구간 선택" hidden></ol>`
  const fields = Object.fromEntries([...host.querySelectorAll('[data-compare]')].map(el => [el.dataset.compare, el]))
  const { list, reference, add, clear, picked, start, cancel, result, here, there, stop, matches } = fields
  const choices = new Set()
  let state, library = new Map(), request, selected, project, passageKey
  here.onclick = () => { if (selected && !here.disabled) actions.compareHere() }
  there.onclick = () => { if (selected && !there.disabled) actions.compareThere(selected.song, selected.passage) }
  stop.onclick = () => { if (selected) actions.stopSample() }

  function controls() {
    const blocked = !state || state.busy
    const pending = choices.size > 0 && !!reference.value
    list.disabled = blocked || !!request
    reference.hidden = add.hidden = start.hidden = !library.size
    reference.disabled = blocked || request?.loadingList === true
    add.disabled = reference.disabled || !library.has(reference.value) || choices.has(reference.value)
    clear.hidden = picked.hidden = !choices.size
    clear.disabled = blocked
    for (const button of picked.querySelectorAll('button')) button.disabled = blocked
    writeLabel(start, choices.size ? '담은 ' + choices.size + '곡 비교' : '선택 구간과 비교')
    start.disabled = blocked || !!request || pending || !choices.size && !library.has(reference.value)
    cancel.hidden = !request
    here.hidden = there.hidden = stop.hidden = !selected
    here.disabled = there.disabled = !selected || blocked
    for (const button of matches.querySelectorAll('button')) button.disabled = blocked
  }

  function invalidate() {
    request?.controller.abort()
    request = null
    if (selected) actions.stopSample()
    selected = null
    if (matches.firstChild) matches.replaceChildren()
    matches.hidden = true
    if (result.firstChild) result.replaceChildren()
    controls()
    onEvidence(null)
  }

  function drawChoices() {
    for (const item of reference.options) item.disabled = choices.has(item.value)
    picked.replaceChildren(...Array.from(choices, id => {
      const li = document.createElement('li'), choice = library.get(id)
      const remove = buttonFor('remove', choice, choice.label + ' ×')
      remove.setAttribute('aria-label', choice.label + ' 빼기')
      remove.onclick = () => {
        if (remove.disabled || !picked.contains(remove)) return
        choices.delete(id)
        drawChoices()
        reference.focus()
      }
      li.append(remove)
      return li
    }))
    invalidate()
    if (choices.size && reference.value) result.textContent = '선택한 곡을 담거나 선택을 해제하세요.'
  }
  reference.onchange = drawChoices
  add.onclick = () => {
    if (add.disabled) return
    choices.add(reference.value)
    reference.value = ''
    drawChoices()
    reference.focus()
  }
  clear.onclick = () => {
    if (clear.disabled) return
    choices.clear()
    drawChoices()
    reference.focus()
  }
  cancel.onclick = () => {
    if (!request) return
    invalidate()
    result.textContent = '읽기를 중단했습니다.'
    const target = start.hidden || start.disabled ? list : start
    target.focus()
  }

  function showResults(rows) {
    const playable = rows.filter(row => row.passage.kind === 'match')
    function choose(row) {
      if (selected && selected !== row) actions.stopSample()
      selected = row
      for (const button of matches.querySelectorAll('button'))
        button.setAttribute('aria-pressed', String(button.dataset.project === row.choice.id))
      result.textContent = rows.length === 1 ? row.choice.label + ' · ' + description(row.passage)
        : '구간을 찾은 곡 ' + playable.length + '/' + rows.length + ' · B · ' + row.choice.label
    }
    if (rows.length > 1) {
      matches.replaceChildren(...rows.map(row => {
        const { choice, passage } = row
        const item = document.createElement('li'), details = document.createElement('span')
        if (passage.kind === 'match') {
          const button = buttonFor('choose', choice, choice.label)
          button.title = choice.label + ' 구간을 B로 선택'
          button.onclick = () => { if (!button.disabled && matches.contains(button)) choose(row) }
          item.append(button)
        } else {
          const label = document.createElement('strong')
          label.textContent = choice.label
          item.append(label)
          item.classList.add('ms-compare-unavailable')
        }
        details.textContent = description(passage)
        item.append(details)
        return item
      }))
      matches.hidden = false
    }
    if (playable.length) choose(playable[0])
    else result.textContent = rows.length === 1 ? rows[0].choice.label + ' · ' + description(rows[0].passage)
      : '비교할 구간을 찾지 못했습니다. 곡별 결과를 확인하세요.'
  }

  async function read(loadingList, run) {
    invalidate()
    const controller = new AbortController()
    request = { loadingList, controller }
    controls()
    try {
      await run(controller.signal)
    } catch (error) {
      if (!controller.signal.aborted) result.textContent = error.message
    } finally {
      if (request?.controller === controller) { request = null; controls() }
    }
  }

  list.onclick = () => {
    if (list.disabled) return
    const id = state.song.id
    return read(true, async signal => {
      result.textContent = '곡 목록을 읽고 있어요.'
      const { projects } = await actions.list(signal)
      signal.throwIfAborted()
      library = catalog(projects, id)
      choices.clear()
      picked.replaceChildren()
      reference.replaceChildren(makeOption('비교할 곡 선택', ''),
        ...Array.from(library.values(), choice => makeOption(choice.label, choice.id)))
      result.textContent = library.size ? '' : '비교할 다른 곡이 없어요.'
    })
  }
  start.onclick = () => {
    if (start.disabled) return
    const chosen = choices.size ? Array.from(choices, id => library.get(id)) : [library.get(reference.value)]
    return read(false, async signal => {
      const source = actions.comparisonSource ? actions.comparisonSource(state) : state
      const comparison = await compareReferences(source, chosen, {
        open: actions.open, signal,
        progress(index, choice) {
          result.textContent = (index + 1) + '/' + chosen.length + ' · ' + choice.label + ' 비교 중'
        },
      })
      signal.throwIfAborted()
      if (comparison.kind === 'short-selection') result.textContent = description(comparison)
      else {
        showResults(comparison.rows)
        onEvidence(comparison.evidence)
      }
    })
  }
  controls()
  // The list contains only identifiers and display names. Results and
  // playable notes belong to the current passage and are released on hide.
  return (next, sourceId = next?.song.id) => {
    const changedSong = sourceId !== project
    if (!changedSong && !next && !state) return
    const key = next && JSON.stringify([next.song.revision, next.track.id, next.selectionKey,
      next.range.startTick, next.range.endTick])
    const changed = changedSong || !next || next.track !== state?.track || key !== passageKey
    state = next
    project = sourceId
    passageKey = key
    if (changedSong) {
      library.clear()
      choices.clear()
      if (reference.firstChild) reference.replaceChildren()
      if (picked.firstChild) picked.replaceChildren()
    }
    if (changed) invalidate()
    else controls()
  }
}
