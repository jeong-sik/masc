import { copyWritten, deleteWritten, moveWritten, pasteWritten } from './gp-range.mjs'
import { fillWritten, writtenCapacity } from './gp-capacity.mjs'
import { maxCopies, pasteParts } from './gp-paste-options.mjs'
import { writeLabel } from './studio-labels.mjs'

export function selectedBars({ bar, anchor = bar }) {
  return { first: Math.min(bar, anchor), last: Math.max(bar, anchor) }
}

// A printed bar may occur several times. Take the first passage that gets
// from A through B without straying outside the selected written measures.
export function playedSelection({ first, last }, bars) {
  let start
  for (const row of bars) {
    if (row.index < first || row.index > last) start = undefined
    else if (start === undefined && row.index === first) start = row.tick
    if (start !== undefined && row.index === last) return { startTick: start, endTick: row.end }
  }
  throw new Error('선택한 마디를 차례로 연주할 수 없습니다. 도돌이표와 반복 괄호를 확인하세요.')
}

const labels = {
  under: '남음', full: '맞음', over: '초과', invalid: '확인 필요', free: '자유 박자',
  pickup: '못갖춘마디', simile: '앞 마디 반복',
}
export function beatCount(node, score, pos) {
  const info = writtenCapacity(score, pos)
  if (node.dataset.meter !== info.status) node.dataset.meter = info.status
  writeLabel(node, info.usedText + ' / ' + info.capacityText + '박 · ' + labels[info.status])
  const title = '4분음표를 한 박으로 셉니다. ' + (info.reason || '성부의 박자와 구간 편집')
  if (node.title !== title) node.title = title
}

const rows = (first, length) => ({ unit: 'bars', anchor: first, bar: first + length - 1, beat: 0, note: 0 })

export function writtenTools({ archive, position, select, report, fail, apply, refresh, openPanel }) {
  let block
  function command(name, before, options = { times: 1, exclude: [] }) {
    const pos = position()
    const { first, last } = selectedBars(pos)
    const length = last - first + 1
    const destination = before ?? last + 1
    const count = archive.current.score.masterBars.length
    try {
      switch (name) {
        case 'copyBars':
          block = copyWritten(archive.current, first, last)
          refresh()
          report((first + 1) + '–' + (last + 1) + '마디를 모든 트랙에서 복사했습니다.')
          break
        case 'cutBars': {
          const copy = copyWritten(archive.current, first, last, { cut: true })
          if (apply(deleteWritten(first, last), rows(Math.min(first, count - length - 1), 1))) {
            block = copy
            refresh()
            report(length + '개 마디를 잘라냈습니다.')
          }
          break
        }
        case 'pasteBars':
          if (!block) throw new Error('같은 악보에서 먼저 마디를 복사하세요.')
          apply(pasteWritten(block, destination, options), rows(destination, block.length * options.times))
          break
        case 'moveBars':
          apply(moveWritten(first, last, destination), rows(destination > last ? destination - length : destination, length))
          break
        case 'doubleBars':
          apply(pasteWritten(copyWritten(archive.current, first, last), last + 1), rows(last + 1, length))
          break
        case 'dropBars':
          apply(deleteWritten(first, last), rows(Math.min(first, count - length - 1), 1))
          break
        case 'fillBars':
          apply(fillWritten(pos, first, last))
          break
        default: throw new Error('마디 작업을 선택하세요.')
      }
    } catch (error) { fail(error) }
  }

  function draw(host) {
    const { score } = archive.current, pos = position()
    const { first, last } = selectedBars(pos), count = score.masterBars.length
    const scroll = host.scrollTop
    host.innerHTML = `
      <fieldset>
        <legend>마디 선택</legend>
        <label>처음<input data-gp-field="fromBar" type="number" min="1"></label>
        <label>끝<input data-gp-field="toBar" type="number" min="1"></label>
        <button data-gp-action="chooseBars">구간 선택</button>
        <button data-gp-action="onlyBar">현재 마디만</button>
        <button data-gp-action="allBars">곡 전체</button>
        <p>악보에서 드래그하거나 Shift를 누르고 끝 마디를 고르세요.</p>
      </fieldset>
      <fieldset>
        <legend>모든 트랙 · <span data-selection="span"></span></legend>
        <button data-gp-action="copyBars">복사</button>
        <button data-gp-action="cutBars">잘라내기</button>
        <button data-gp-action="doubleBars">바로 뒤에 복제</button>
        <button data-gp-action="dropBars">삭제</button>
        <button data-gp-action="transposeBars">이조</button>
        <label>삽입할 위치<input data-gp-field="beforeBar" type="number" min="1"></label>
        <p data-selection="hint"></p>
        <details data-selection="paste">
          <summary>붙여넣을 내용과 횟수</summary>
          <label>횟수<input data-gp-field="copies" type="number" min="1" max="${maxCopies}" value="1"></label>
          ${Object.entries(pasteParts).map(([key, label]) =>
            '<label>' + label + '<input type="checkbox" checked data-include="' + key + '"></label>').join('')}
        </details>
        <button data-gp-action="pasteBars">붙여넣기</button>
        <button data-gp-action="moveBars">선택 구간 이동</button>
      </fieldset>
      <fieldset>
        <legend data-selection="voice"></legend>
        <p>4분음표를 한 박으로 셉니다. 마디 번호를 누르면 해당 마디로 갑니다.</p>
        <button data-gp-action="fillBars">이 성부의 빈 박을 쉼표로 채우기</button>
        <div data-selection="meters"></div>
      </fieldset>`
    const node = key => host.querySelector('[data-selection=' + key + ']')
    const field = key => host.querySelector('[data-gp-field=' + key + ']')
    const action = key => host.querySelector('[data-gp-action=' + key + ']')
    const from = field('fromBar'), to = field('toBar'), before = field('beforeBar')
    from.max = to.max = String(count)
    from.value = String(first + 1)
    to.value = String(last + 1)
    before.value = String(last + 2)
    before.max = String(count + 1)
    node('span').textContent = (first + 1) + '–' + (last + 1) + '마디'
    node('hint').textContent = '입력한 번호 앞에 넣습니다. ' + (count + 1) + '은 곡 끝입니다.'
    node('voice').textContent = (pos.track + 1) + '번 트랙 · 보표 ' + (pos.staff + 1) + ' · 성부 ' + (pos.voice + 1)
    action('chooseBars').onclick = () => {
      const a = from.valueAsNumber, b = to.valueAsNumber
      if (!Number.isInteger(a) || !Number.isInteger(b) || a < 1 || b < a || b > count) {
        fail(new Error('1부터 ' + count + ' 사이에서 처음과 끝 마디를 차례로 입력하세요.'))
        return
      }
      select(rows(a - 1, b - a + 1))
    }
    action('onlyBar').onclick = () => select({ bar: pos.bar, unit: 'bars' })
    action('allBars').onclick = () => select(rows(0, count))
    action('transposeBars').onclick = () => openPanel('transpose')
    for (const name of ['copyBars', 'cutBars', 'moveBars', 'dropBars', 'doubleBars', 'fillBars'])
      action(name).onclick = () => command(name, before.valueAsNumber - 1)
    action('pasteBars').onclick = () => command('pasteBars', before.valueAsNumber - 1, {
      times: field('copies').valueAsNumber,
      exclude: [...host.querySelectorAll('[data-include]:not(:checked)')].map(input => input.dataset.include),
    })
    action('dropBars').disabled = action('cutBars').disabled = action('moveBars').disabled = last - first + 1 === count
    action('pasteBars').disabled = !block
    if (block) action('pasteBars').textContent = block.length + '마디 붙여넣기'
    const meters = node('meters')
    let changes = false, blocked = false
    for (let bar = first; bar <= last; bar++) {
      const info = writtenCapacity(score, { ...pos, bar })
      const row = document.createElement('button')
      row.type = 'button'
      row.dataset.meter = info.status
      row.setAttribute('aria-current', String(pos.bar === bar))
      row.textContent = (bar + 1) + '마디 · ' + info.usedText + ' / ' + info.capacityText + '박 · ' +
        (info.reason || (info.fillable ? info.remainingText + '박 남음' : labels[info.status]))
      row.onclick = () => select({ bar, anchor: bar, beat: 0, note: 0 })
      meters.append(row)
      if (info.fillable) changes = true
      else if (['over', 'invalid', 'under'].includes(info.status)) blocked = true
    }
    action('fillBars').disabled = !changes || blocked
    host.scrollTop = scroll
  }
  function showPaste(host) {
    host.querySelector('[data-selection=paste]').open = true
    host.querySelector('[data-gp-field=copies]').focus()
  }
  return { command, draw, showPaste, hasCopy: () => !!block }
}
