import { takeNames } from './bar-takes.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'

// The versions of the bars that are compared. They stay in sight in both editors,
// whatever is picked there.
export function takeButtons(host, { choose, select, end, focus }) {
  host.innerHTML = `<button type="button" data-t="bars" title="비교하는 마디 고르기"></button>
    <div class="ms-joined" role="group" aria-label="바꿔 들을 것">${takeNames.map(name =>
      `<button type="button" data-take="${name}" aria-keyshortcuts="${name}">${name}</button>`).join('')}</div>
    <button type="button" data-t="end" title="지금 들리는 것을 곡에 남기고 나머지는 버립니다">비교 끝내기</button>`
  const el = Object.fromEntries([...host.querySelectorAll('[data-t]')].map(node => [node.dataset.t, node]))
  const buttons = [...host.querySelectorAll('[data-take]')]
  el.bars.onclick = event => {
    select()
    if (event.detail) focus()
  }
  el.end.onclick = end
  for (const button of buttons) button.onclick = event => {
    choose(button.dataset.take)
    if (event.detail) focus()
  }
  return function draw(takes, bars, busy) {
    updateControl(host, { hidden: !takes })
    if (!takes) return
    writeLabel(el.bars, bars + '마디 비교')
    for (const button of [el.bars, el.end]) updateControl(button, { disabled: busy })
    for (const button of buttons) {
      const { take } = button.dataset, there = takes.has(take)
      updateControl(button, { disabled: busy, pressed: takes.active() === take })
      button.classList.toggle('is-empty', !there)
      const title = there ? take + ' 듣기 (' + take + ')' : '지금 모습을 ' + take + '에 복사해서 고치기 (' + take + ')'
      if (button.title !== title) button.title = title
    }
  }
}
