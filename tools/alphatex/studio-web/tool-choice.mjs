// The buttons around the score that somebody has chosen to see. At first those are out that
// most edits need. What the others do can be done with a key, by dragging or in another
// place as well, or is needed only now and then.
const out = (id, name, at) => ({ id, name, at, isOut: true })
const away = (id, name, at) => ({ id, name, at, isOut: false })
const groups = [
  ['듣기와 연습', [
    out('repeat', '선택 반복', '[data-tool=loop]'),
    away('loop', '구간 반복 (박 단위)', '[data-el=loopMenu]'),
    away('speed', '빠르기', '[data-el=speedLabel]'),
    away('metronome', '메트로놈', '[data-el=metronome]'),
    away('count-in', '한 마디 세기', '[data-el=countIn]'),
    away('practice', '속도 연습', '[data-el=practice]'),
    away('scales', '스케일 연습', '[data-el=scales]'),
    away('backing', '반주', '[data-el=backing]'),
  ]],
  ['트랙과 악보', [
    out('instrument', '악기', '[data-el=program]'),
    away('level', '볼륨', '[data-el=levelLabel]'),
    away('pan', '좌우', '[data-el=panLabel]'),
    away('track', '트랙 설정', '[data-tool=settings]'),
    out('notation', '악보 형식', '[data-el=profile]'),
    away('zoom', '악보 확대', '[data-el=paperZoom]'),
    away('print', '인쇄 · 내보내기', '[data-el=printHost]'),
    out('gp', 'GP 기보 편집', '[data-el=gpEditor]'),
  ]],
  ['고르기와 옮기기', [
    out('clipboard', '복사 · 잘라내기 · 붙여넣기', '[data-el=clipboard]'),
    away('every-track', '모든 트랙 복사', '[data-el=copyTracks]'),
    away('delete', '음 지우기', '[data-el=delete]'),
    away('pick', '구간 음표 선택', '[data-tool=pick]'),
    away('clear', '선택 해제', '[data-tool=clear]'),
    away('properties', '음표 속성', '[data-tool=properties]'),
    away('transform', '음표 변환', '[data-tool=transform]'),
    away('help', '입력 방법 ?', '[data-tool=help]'),
  ]],
  ['고른 음', [
    out('length', '짧게 · 길게 · 점', '[data-edit=shorter],[data-edit=longer],[data-edit=dot]'),
    out('tie', '다음 박까지 잇기', '[data-edit=hold]'),
    away('joins', '슬라이드 · 해머온', '[data-edit=slide],[data-edit=hammer]'),
    away('rest', '쉼표', '[data-edit=rest]'),
    away('semitone', '반음 ↓ · 반음 ↑', '[data-edit=down],[data-edit=up]'),
    away('again', '음 복제', '[data-edit=repeat]'),
  ]],
  ['박', [
    away('beat-again', '되풀이', '[data-edit=again]'),
    away('beat-in', '박 끼우기', '[data-edit=room]'),
    away('beat-out', '박 빼기', '[data-edit=close]'),
  ]],
  ['고른 마디', [
    away('before', '＋ 앞에', '[data-edit=before]'),
    out('after', '＋ 뒤에', '[data-edit=after]'),
    away('duplicate', '마디 복제', '[data-tool=duplicate]'),
    out('remove', '마디 삭제', '[data-edit=remove]'),
    out('compare', 'A/B 비교', '[data-edit=compare]'),
    out('meter', '박자', '[data-edit=meterMenu]'),
    out('sign', '조표', '[data-edit=signMenu]'),
    out('key', '조 옮기기', '[data-edit=keyMenu]'),
    out('vary', 'Keeper 변주', '[data-edit=varyMenu]'),
  ]],
]
const tools = groups.flatMap(([, tools]) => tools)
// Where the row for a picked bar has room for the first buttons, it has room for one of these.
const besideBars = ['delete', 'every-track', 'before', 'duplicate']
const everyTool = Object.fromEntries(tools.map(({ id }) => [id, true]))

// `kept` reads and writes what was chosen, by the id of the button.
export function toolChoice(menu, root, kept) {
  menu.innerHTML = `<summary aria-keyshortcuts="Alt+F10" title="악보 둘레에 보일 버튼 고르기 · Alt+F10">버튼 꺼내기</summary><div tabindex="-1">
    <p>고른 버튼만 악보 둘레에 보입니다. 넣어 둔 것도 단축키는 듣습니다.</p>
    <div class="ms-shelf">${groups.map(([title, tools]) => `<fieldset><legend>${title}</legend>${tools.map(({ id, name }) =>
      `<label><input type="checkbox" value="${id}">${name}</label>`).join('')}</fieldset>`).join('')}</div>
    <div class="ms-group"><button type="button" data-shelf="every">모두 꺼내기</button><button type="button" data-shelf="first">기본만 두기</button></div></div>`
  const boxes = new Map([...menu.querySelectorAll('input')].map(box => [box.value, box]))
  let chosen = kept?.read() ?? {}
  function draw() {
    for (const { id, at, isOut } of tools) {
      const shown = chosen[id] ?? isOut
      boxes.get(id).checked = shown
      for (const el of root.querySelectorAll(at)) el.classList.toggle('is-away', !shown)
    }
    const crowd = besideBars.filter(id => boxes.get(id).checked)
    root.querySelector('.ms-edit-row').classList.toggle('is-crowded', crowd.length > 1)
  }
  function choose(next) {
    chosen = next
    kept?.write(next)
    draw()
  }
  menu.querySelector('.ms-shelf').onchange = ({ target }) => choose({ ...chosen, [target.value]: target.checked })
  menu.querySelector('[data-shelf=every]').onclick = () => choose(everyTool)
  menu.querySelector('[data-shelf=first]').onclick = () => choose({})
  const trigger = menu.querySelector('summary')
  // A touch followed by a shortcut need not set :focus-visible. Also,
  // focus alone can leave half the button beyond the end of a short row.
  function focusByKey() {
    // This summary is always available. Its keyboard ring need not change
    // which put-away buttons (or their parents) are displayed.
    trigger.setAttribute('data-key-focus', '')
    trigger.focus({ preventScroll: true })
    if (document.activeElement !== trigger) trigger.removeAttribute('data-key-focus')
    else trigger.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }
  trigger.addEventListener('blur', () => trigger.removeAttribute('data-key-focus'))
  // In WebKit a mouse close can leave backward Tab on the summary.
  // Put focus there before the panel disappears. Click still toggles it.
  trigger.addEventListener('mousedown', event => {
    if (event.defaultPrevented || event.button !== 0 || event.ctrlKey) return
    trigger.removeAttribute('data-key-focus')
    if (!menu.open) return
    event.preventDefault()
    trigger.focus({ preventScroll: true })
  })
  menu.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || !menu.open) return
    event.preventDefault()
    menu.open = false
    focusByKey()
  })
  draw()

  // Every track adds Tab stops between the editor and the transport.
  // Only a visit from the editor gets a return trip. An open menu uses
  // the first Escape itself, and regular Tab navigation stays native.
  const transport = menu.closest('.ms-transport')
  const pane = menu.closest('[data-el=document]')
  let returnTo
  root.addEventListener('pointerdown', event => {
    if (!menu.contains(event.target)) menu.open = false
    if (!transport.contains(event.target)) returnTo = undefined
  })
  transport.addEventListener('focusout', event => {
    if (event.relatedTarget && !transport.contains(event.relatedTarget)) returnTo = undefined
  })
  transport.addEventListener('keydown', event => {
    if (!returnTo || event.defaultPrevented || event.isComposing || event.repeat ||
        event.key !== 'Escape' || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey ||
        !event.target.matches('button, summary, input[type=range]') || event.target.closest('.ms-popover[open]')) return
    const { editor, top, left } = returnTo
    returnTo = undefined
    // A switch to the original score can hide the editor during a visit.
    // Consume this Escape even then so it cannot also clear the selection.
    event.preventDefault()
    if (!root.contains(editor) || editor.closest('[hidden], [inert]')) return
    editor.focus({ preventScroll: true })
    pane.scrollTop = top
    transport.scrollLeft = left
  })
  return editor => {
    // The transport scrolls sideways on a phone. Focusing its last button
    // can also scroll the editor out of the document below it.
    const top = pane.scrollTop, left = transport.scrollLeft
    focusByKey()
    if (document.activeElement === trigger) returnTo = { editor, top, left }
  }
}
