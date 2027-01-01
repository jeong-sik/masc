// What a right click offers. Every entry presses a button that the Studio has anyway, so
// it does what that button does and only when the button can, also while it is put away.
export const onMac = /Mac/.test(navigator.platform)
const command = onMac ? '⌘' : 'Ctrl+', shift = onMac ? '⇧' : 'Shift+'
// A Mac has no Insert key. Control and + insert a beat there, as in Guitar Pro.
export const insertKey = onMac ? '⌃+' : 'Insert'
// What a Mac keyboard calls delete is Backspace everywhere else. Together with fn it is Delete.
export const takeKey = shift + (onMac ? '⌦' : 'Delete'), takeBeforeKey = shift + (onMac ? '⌫' : 'Backspace')
export const isInsertKey = event => event.key === 'Insert' ? !(event.ctrlKey || event.metaKey || event.altKey || event.shiftKey)
  : onMac && event.ctrlKey && !event.metaKey && !event.altKey && (event.key === '+' || event.key === '=')
// The menu keeps this far from the edge of the Studio and of the window.
const besideEdge = 8

// On a Mac, a click with Control held is a right click. It comes as a press of the first button.
export const isMenuPress = event => onMac && event.button === 0 && event.ctrlKey
// The key for a menu asks about what is picked. A pointer asks about what is under it.
export const isMenuKey = event => event.button === 0 && !event.ctrlKey && event.pointerType !== 'touch'

// `score` marks a key that only the staff and the TAB hear.
const entry = (name, at, key = '', more) => ({ name, at, key, ...more })
const clipboard = [
  entry('복사', '[data-el=copyNotes]', command + 'C'),
  entry('잘라내기', '[data-el=cutNotes]', command + 'X'),
  entry('붙여넣기', '[data-el=pasteNotes]', command + 'V'),
  entry('복사한 곳과 오가기', '[data-edit=jumpCopy]', 'J'),
]
const notes = [
  clipboard,
  [
    entry('길게', '[data-edit=longer]', '-', { score: true }),
    entry('짧게', '[data-edit=shorter]', '+', { score: true }),
    entry('점', '[data-edit=dot]', '.', { score: true }),
    entry('다음 박까지 잇기', '[data-edit=hold]', 'L'),
    entry('슬라이드', '[data-edit=slide]', 'S', { score: true }),
    entry('해머온 · 풀오프', '[data-edit=hammer]', 'H', { score: true }),
    entry('쉼표로 바꾸기', '[data-edit=rest]', 'R'),
  ],
  [
    entry('반음 올리기', '[data-edit=up]', '↑'),
    entry('반음 내리기', '[data-edit=down]', '↓'),
  ],
  [
    entry('바로 뒤에 한 번 더', '[data-edit=again]', 'C', { score: true }),
    entry('앞에 빈 박 끼우기', '[data-edit=room]', insertKey, { score: true }),
    // With a note picked both keys take its beat.
    entry('박 빼고 뒤를 당기기', '[data-edit=close]', onMac ? takeBeforeKey : takeKey, { score: true }),
  ],
  [
    entry('음표 속성…', '[data-tool=properties]', 'I'),
    entry('이 마디 고르기', '[data-edit=toBars]', 'M', { score: true }),
    entry('Keeper에게 묻기…', '[data-edit=ask]', 'K'),
    entry('지우기', '[data-el=delete]', 'Delete'),
  ],
]
const bars = [
  [...clipboard, entry('사이에 붙여넣기', '[data-edit=pasteBetween]')],
  [
    entry('앞에 빈 마디', '[data-edit=before]'),
    entry('뒤에 빈 마디', '[data-edit=after]'),
    entry('바로 뒤에 한 번 더', '[data-tool=duplicate]', command + 'D'),
    entry('마디 삭제', '[data-edit=remove]'),
  ],
  [
    entry('박자…', '[data-edit=meterMenu]'),
    entry('조표…', '[data-edit=signMenu]'),
    entry('조 옮기기…', '[data-edit=keyMenu]'),
  ],
  [
    entry('반복해서 듣기', '[data-tool=loop]', shift + 'L'),
    entry('A/B 비교', '[data-edit=compare]'),
    entry('Keeper에게 묻기…', '[data-edit=ask]', 'K'),
    entry('Keeper 변주…', '[data-edit=varyMenu]'),
    entry('Keeper에게 편곡 요청…', '[data-el=arrangePanel]', '', { unless: '[data-edit=varyMenu]', run: 'arrange' }),
    entry('이 마디의 음 고르기', '[data-tool=pick]'),
    entry('편집용 MIDI 사본 만들기', '[data-tool=convert]'),
  ],
]
const entries = {
  notes,
  bars,
  // A place for a note, in a bar.
  place: [[
    entry('여기에 음 넣기', '[data-el=insert]', 'Enter'),
    entry('앞의 음을 여기에 한 번 더', '[data-edit=again]', 'C', { score: true }),
    entry('빈 박 끼우기', '[data-edit=room]', insertKey, { score: true }),
    entry('박 빼고 뒤를 당기기', '[data-edit=close]', takeKey, { score: true }),
  ], ...bars],
  track: [
    [entry('음소거', '[data-mix=mute]'), entry('솔로', '[data-mix=solo]')],
    [entry('트랙 설정…', '[data-tool=settings]'), entry('트랙 복제', '[data-tool=clone]')],
    [entry('트랙 삭제', '[data-tool=drop]')],
  ],
}

function press(control) {
  if (control.tagName !== 'DETAILS') return control.click()
  control.open = true
  control.querySelector(':scope > div :is(input,select,textarea,button)')?.focus()
}

// `run` has what no button of the Studio does. `run.settle` applies pending input
// when a menu entry is chosen and reports whether that already performed the action.
export function contextMenu(root, run) {
  const menu = document.createElement('div')
  menu.className = 'ms-context-menu'
  menu.setAttribute('role', 'menu')
  menu.setAttribute('aria-label', '여기서 할 수 있는 일')
  menu.tabIndex = -1
  menu.hidden = true
  root.append(menu)
  let from
  const buttons = () => [...menu.querySelectorAll('button:not(:disabled)')]
  function close(back) {
    if (menu.hidden) return
    menu.hidden = true
    menu.replaceChildren()
    if (back) from?.focus({ preventScroll: true })
  }
  function draw(kind, place, hears) {
    const find = at => place?.querySelector(at) ?? root.querySelector(at)
    const isThere = at => { const el = find(at); return !!el && !el.closest('[hidden]') }
    const button = ({ name, at, key, score, run: own }) => {
      const control = find(at), el = document.createElement('button')
      const pressed = control.getAttribute('aria-pressed')
      el.type = 'button'
      el.setAttribute('role', pressed === null ? 'menuitem' : 'menuitemcheckbox')
      if (pressed !== null) el.setAttribute('aria-checked', pressed)
      el.disabled = !!control.disabled
      el.append(name)
      if (key && (!score || hears)) {
        const kbd = document.createElement('kbd')
        kbd.textContent = key
        el.append(kbd)
      }
      el.onclick = () => {
        close(true)
        if (run.settle(control)) return
        // The song can have changed while the menu was open.
        if (own) run[own]()
        else if (isThere(at) && !control.disabled) press(control)
      }
      return el
    }
    const groups = entries[kind].map(group => group.filter(({ at, unless }) => isThere(at) && !(unless && isThere(unless)))).filter(group => group.length)
    menu.replaceChildren(...groups.map(group => {
      const el = document.createElement('div')
      el.setAttribute('role', 'group')
      el.append(...group.map(button))
      return el
    }))
  }
  function put(x, y) {
    menu.style.left = menu.style.top = '0'
    const page = root.getBoundingClientRect(), frame = (menu.offsetParent ?? root).getBoundingClientRect()
    const box = menu.getBoundingClientRect()
    // Where it opens to the left or upwards, its corner still stands at the pointer.
    const at = (point, size, start, end) => Math.max(start, point + size <= end ? point : Math.min(point - size, end - size))
    const right = Math.min(page.right, innerWidth) - besideEdge, bottom = Math.min(page.bottom, innerHeight) - besideEdge
    menu.style.left = at(x, box.width, Math.max(page.left, 0) + besideEdge, right) - frame.left + 'px'
    menu.style.top = at(y, box.height, Math.max(page.top, 0) + besideEdge, bottom) - frame.top + 'px'
  }
  // The focus goes back also when something else is pressed. It then leaves the score as it
  // does without a menu, and what is being typed there goes in.
  const outside = event => { if (!menu.contains(event.target)) close(true) }
  const away = () => close(true)
  menu.addEventListener('focusout', event => {
    if (event.relatedTarget && !menu.contains(event.relatedTarget)) close(false)
  })
  menu.addEventListener('contextmenu', event => event.preventDefault())
  menu.addEventListener('keydown', event => {
    // The score has other uses for these keys.
    event.stopPropagation()
    if (event.key === 'Escape' || event.key === 'Tab') {
      event.preventDefault()
      return close(true)
    }
    const all = buttons(), here = all.indexOf(document.activeElement)
    const next = { ArrowDown: (here + 1) % all.length, ArrowUp: here < 1 ? all.length - 1 : here - 1, Home: 0, End: all.length - 1 }[event.key]
    if (next === undefined) return
    event.preventDefault()
    all[next]?.focus()
  })
  window.addEventListener('pointerdown', outside, true)
  window.addEventListener('wheel', outside, { capture: true, passive: true })
  window.addEventListener('resize', away)
  return {
    // `place` holds the buttons of one row where every row has the same.
    open(event, kind, { place, hears = false } = {}) {
      close(false)
      draw(kind, place, hears)
      if (!menu.childElementCount) return false
      event.preventDefault()
      from = document.activeElement
      menu.hidden = false
      put(event.clientX, event.clientY)
      if (isMenuKey(event)) buttons()[0]?.focus({ preventScroll: true })
      else menu.focus({ preventScroll: true })
      return true
    },
    destroy() {
      window.removeEventListener('pointerdown', outside, true)
      window.removeEventListener('wheel', outside, true)
      window.removeEventListener('resize', away)
      menu.remove()
    },
  }
}
