import { designHandles } from './gp-design-handles.mjs'
import { planSystems, readSystems } from './gp-design-systems.mjs'
import { planWidths, readWidths } from './gp-design-widths.mjs'

function readLayout(snapshot, part) {
  const { tree, score } = snapshot
  try {
    const systems = readSystems(tree, score, part)
    return { ...systems, weights: readWidths(tree, score, part) }
  } catch (error) {
    return { error }
  }
}

function atSystem(counts, bar) {
  let first = 0
  for (const [index, count] of counts.entries()) {
    const last = first + count - 1
    if (last >= bar) return { index, first, last }
    first = last + 1
  }
  throw new Error('현재 마디가 속한 단을 찾을 수 없습니다.')
}

function requestedCounts(text) {
  const entries = text.trim().split(/\s+/u)
  if (!entries.every(s => /^[0-9]+$/u.test(s)))
    throw new Error('각 단에 놓을 마디 수를 공백으로 구분하세요.')
  return entries.map(Number)
}

function controls(host, target, bar) {
  const { error, part, score } = target
  const where = part === null ? '총보' : (part + 1) + ' · ' + score.tracks[part].name
  const title = name => host.querySelector('[data-design="' + name + '"]')
  host.innerHTML = '<legend data-design="target"></legend>'
  title('target').textContent = where + ' 조판'
  if (error) {
    const message = host.ownerDocument.createElement('p')
    message.className = 'is-error'
    message.textContent = error.message
    host.append(message)
    return
  }
  const { weights, size, counts, systems, widths } = target
  const { index, first, last } = atSystem(counts, bar)
  host.insertAdjacentHTML('beforeend', '<p data-design="here"></p>' +
    '<button data-view="designMore">다음 단에서 한 마디 가져오기</button>' +
    '<button data-view="designLess">마지막 마디 내리기</button>' +
    '<button data-view="designBreak">이 마디 뒤에서 나누기</button>' +
    '<button data-view="designJoin">다음 단과 합치기</button>' +
    '<label>마디 폭 비율<input data-view="designWeight" type="number" step="any"></label>' +
    '<button data-view="designSet">폭 적용</button>' +
    '<button data-view="designReset">이 마디 폭 초기화</button>' +
    '<button data-view="designRow">이 단 폭 초기화</button>' +
    '<small>마디 사이의 손잡이를 끌거나 방향키로 옮깁니다. 숫자는 음표를 놓을 공간의 비율입니다.</small>' +
    '<label>기본 마디 수<input data-view="designSize" type="number" min="1" step="1"></label>' +
    '<button data-view="designDefault">모든 단을 기본값으로 배치</button>' +
    '<label>단별 마디 수<input data-view="designCounts" type="text"></label>' +
    '<button data-view="designLayout">단별 배치 적용</button>' +
    '<small>마디 수를 공백으로 구분하세요. 합계는 전곡의 마디 수와 같아야 합니다.</small>')
  const ui = key => host.querySelector('[data-view="design' + key + '"]')
  title('here').textContent = (index + 1) + '단 · ' + (first + 1) + '–' + (last + 1) + '마디 중 ' +
    (bar + 1) + '마디 · 전체 ' + weights.length + '마디'
  ui('Weight').value = String(weights[bar])
  ui('Size').value = String(size)
  ui('Counts').value = counts.join(' ')
  ui('More').disabled = ui('Join').disabled = index === counts.length - 1
  ui('Less').disabled = first === last
  ui('Break').disabled = bar === last
  for (const action of ['More', 'Less', 'Break', 'Join'])
    ui(action).onclick = () => systems(() => ({ kind: action.toLowerCase(), bar }))
  ui('Set').onclick = () => widths([{ bar, weight: ui('Weight').valueAsNumber }])
  ui('Reset').onclick = () => widths([{ bar, weight: null }])
  ui('Row').onclick = () => widths(Array.from({ length: last - first + 1 }, (_, i) => ({ bar: first + i, weight: null })))
  ui('Default').onclick = () => systems(() => ({ kind: 'default', size: ui('Size').valueAsNumber }))
  ui('Layout').onclick = () => systems(() => ({ kind: 'layout', counts: requestedCounts(ui('Counts').value) }))
}

export function scoreDesign({ current, commit, apply, fail }) {
  let layout
  function target(tracks) {
    const { tree, score } = current()
    const part = tracks.length === 1 ? tracks[0] : null
    if (layout?.score === score && layout.part === part) return layout
    // The selection moves much more often than the GPIF document changes.
    // A screen filter or zoom keeps the same written measure addresses.
    function save(prepare) {
      try {
        if (!commit()) return
        if (current().score !== score || layout !== revision)
          throw new Error('악보나 표시할 트랙이 바뀌었습니다. 조판할 위치를 다시 선택하세요.')
        apply(prepare().change)
      } catch (error) { fail(error) }
    }
    const revision = {
      ...readLayout({ tree, score }, part), score, part,
      systems: read => save(() => planSystems(tree, score, part, read())),
      widths: entries => save(() => planWidths(tree, score, part, entries)),
    }
    layout = revision
    return revision
  }
  return {
    stop() { layout = undefined },
    panel(host, tracks, bar) { controls(host, target(tracks), bar) },
    overlay(tracks) {
      const { weights, widths, error } = target(tracks)
      if (!error) return (host, bars, beats) => designHandles(host, bars, beats, weights, widths)
    },
  }
}
