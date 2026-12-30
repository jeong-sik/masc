import { keyName } from './piano-roll.mjs'

// These are local editor preferences. Documents never carry keyboard actions.
const storageKey = 'masc.music.gp.shortcuts'
const fixedKeys = new Set(['r'])
const letters = Array.from('abcdefghijklmnopqrstuvwxyz').filter(key => !fixedKeys.has(key))
const allowed = new Set(letters.flatMap(key => [key, 'shift+' + key]))
const instrumentKey = 'mod+F6'
// The letters are those of Guitar Pro 8.
const defaults = new Map([['panel.performance', 'shift+f'], ['panel.instrument', instrumentKey],
  ['repeatBeat', 'c'], ['tieBefore', 'l'], ['mark.SlideOut.2', 's'], ['mark.HopoOrigin', 'h'], ['mark.Muted', 'x'],
  ['mark.PalmMuted', 'p'], ['mark.LetRing', 'i'], ['mark.Vibrato.Slight', 'v'], ['mark.AntiAccent', 'o'],
  ['mark.HarmonicType.Natural', 'y']])
function effectiveKeys(bindings) {
  const keys = new Map(bindings)
  for (const [id, key] of defaults)
    if (!keys.has(id) && ![...keys.values()].includes(key)) keys.set(id, key)
  return keys
}
export const shortcutKeys = key => key === instrumentKey ? 'Control+F6 Meta+F6' : key.toUpperCase().replace('SHIFT+', 'Shift+')
export const shortcutLabel = key => key === instrumentKey ? 'Ctrl / ⌘ + F6' : shortcutKeys(key).replace('Shift+', 'Shift + ')
const display = key => key ? shortcutLabel(key) : '지정 안 함'
const clean = text => text.normalize('NFC').toLowerCase().replace(/[\s·_-]+/gu, '')

function readBindings() {
  const raw = window.localStorage.getItem(storageKey)
  if (raw === null) return new Map()
  const settings = JSON.parse(raw)
  if (!Array.isArray(settings)) throw new Error('단축키 목록을 읽을 수 없습니다.')
  const bindings = new Map()
  for (const row of settings) {
    if (!Array.isArray(row) || row.length !== 2 || typeof row[0] !== 'string' || !allowed.has(row[1]) ||
        bindings.has(row[0]) || [...bindings.values()].includes(row[1]))
      throw new Error('저장한 단축키가 겹치거나 지원되지 않습니다.')
    bindings.set(row[0], row[1])
  }
  return bindings
}

function layout(host) {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-gp-command'
  dialog.setAttribute('aria-label', '악보 명령')
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.innerHTML = `
    <header><strong>악보 명령</strong><button data-command="close">닫기</button></header>
    <input type="search" role="combobox" data-command="search" placeholder="명령 검색 · 팜 뮤트, pm, print…"
      aria-label="명령 검색" aria-expanded="true" aria-autocomplete="list" autocomplete="off" spellcheck="false">
    <div role="listbox" aria-label="검색 결과" data-command="matches"></div>
    <footer>
      <label>악보 단축키<select data-command="binding"></select></label>
      <button data-command="reset">모두 초기화</button>
      <output data-command="message" aria-live="polite"></output>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-command]')].map(el => [el.dataset.command, el]))
  ui.matches.id = 'gp-commands-' + crypto.randomUUID()
  ui.search.setAttribute('aria-controls', ui.matches.id)
  for (const key of ['', ...allowed]) {
    const option = document.createElement('option')
    option.value = key
    option.textContent = display(key)
    ui.binding.append(option)
  }
  host.append(dialog)
  return { dialog, ui }
}

export function commandPalette(host, { commands, focus, commit, fail, keysChanged, visibility }) {
  let opened, bindings, issue
  try { bindings = readBindings() }
  catch (error) {
    bindings = new Map()
    issue = '단축키를 읽지 못했습니다. ' + error.message
  }

  let keys = effectiveKeys(bindings)
  function destroy() {
    if (!opened) return
    const { dialog } = opened
    opened = null
    dialog.onclose = null
    dialog.remove()
    visibility?.()
  }

  function run(item) {
    try { item.action() }
    catch (error) { fail(error) }
  }
  function open() {
    if (opened || !commit()) return
    try { show() }
    catch (error) { destroy(); fail(error) }
  }
  function show() {
    const items = commands()
    const { dialog, ui } = layout(host)
    opened = { dialog, ui }
    let found = [], active = -1
    const close = () => { destroy(); focus() }
    const say = text => { ui.message.textContent = text }
    function choose(index) {
      if (active >= 0) ui.matches.children[active]?.setAttribute('aria-selected', 'false')
      active = index
      const row = ui.matches.children[index]
      const current = found[index]
      ui.binding.disabled = !current
      ui.binding.value = current && bindings.get(current.id) || ''
      ui.binding.options[0].textContent = current && defaults.has(current.id) &&
          ![...bindings].some(([id, value]) => id !== current.id && value === defaults.get(current.id))
        ? '기본값 · ' + display(defaults.get(current.id)) : '지정 안 함'
      if (!row) {
        ui.search.removeAttribute('aria-activedescendant')
        say('일치하는 명령이 없습니다.')
        return
      }
      row.setAttribute('aria-selected', 'true')
      ui.search.setAttribute('aria-activedescendant', row.id)
      row.scrollIntoView?.({ block: 'nearest' })
      say(issue || current.reason || '↑↓로 선택하고 Enter로 실행합니다.')
    }
    function activate(index) {
      const item = found[index]
      if (!item) return
      if (item.reason) return say(item.reason)
      close()
      run(item)
    }
    function filter(id) {
      const query = ui.search.value.trim()
      const parts = query === '?' ? [] : query.split(/\s+/u).map(clean)
      found = items.filter(item => {
        const terms = clean(item.label + ' ' + item.keys)
        return parts.every(part => terms.includes(part))
      })
      ui.matches.replaceChildren(...found.map((item, index) => {
        const row = document.createElement('div')
        row.id = ui.matches.id + '-' + index
        row.setAttribute('role', 'option')
        row.setAttribute('aria-disabled', String(!!item.reason))
        row.setAttribute('aria-selected', 'false')
        row.dataset.commandId = item.id
        const label = document.createElement('span')
        label.textContent = item.label
        const hint = document.createElement('small')
        hint.textContent = item.reason || (keys.has(item.id) ? display(keys.get(item.id)) : '')
        row.append(label, hint)
        row.onclick = () => { choose(index); activate(index) }
        return row
      }))
      active = -1
      const target = found.findIndex(item => item.id === id)
      choose(target < 0 ? 0 : target)
    }
    function save(next, message) {
      if (next.size) window.localStorage.setItem(storageKey, JSON.stringify([...next]))
      else window.localStorage.removeItem(storageKey)
      bindings = next
      keys = effectiveKeys(bindings)
      keysChanged?.(keys)
      issue = ''
      filter(found[active]?.id)
      say(message)
    }
    ui.binding.onchange = () => {
      const item = found[active]
      if (!item) return
      const key = ui.binding.value
      const other = [...bindings].find(([id, value]) => value === key && id !== item.id)
      if (other) {
        ui.binding.value = bindings.get(item.id) ?? ''
        return say(display(key) + ' 키는 ' + (items.find(c => c.id === other[0])?.label ?? other[0]) + '에 지정되어 있습니다.')
      }
      const next = new Map(bindings)
      if (key) next.set(item.id, key)
      else next.delete(item.id)
      try { save(next, key ? item.label + ' · ' + display(key) : '직접 지정한 단축키를 지웠습니다.') }
      catch (error) {
        ui.binding.value = bindings.get(item.id) ?? ''
        say('단축키를 저장하지 못했습니다. ' + error.message)
      }
    }
    ui.reset.onclick = () => {
      if (!window.confirm('이 브라우저에서 지정한 악보 단축키를 모두 지울까요?')) return
      try { save(new Map(), '악보 단축키를 초기화했습니다.') }
      catch (error) { say('단축키를 초기화하지 못했습니다. ' + error.message) }
    }
    ui.close.onclick = close
    dialog.oncancel = e => { e.preventDefault(); close() }
    dialog.onclose = close
    dialog.onkeydown = e => {
      e.stopPropagation()
      if (e.target !== ui.search || e.isComposing) return
      if (e.key === 'Enter') {
        e.preventDefault()
        if (!e.repeat) activate(active)
      } else if (found.length && ['ArrowDown', 'ArrowUp'].includes(e.key)) {
        e.preventDefault()
        choose((active + (e.key === 'ArrowDown' ? 1 : -1) + found.length) % found.length)
      }
    }
    ui.search.oninput = () => filter()
    dialog.showModal()
    visibility?.()
    filter()
    ui.search.focus()
  }
  function handle(event) {
    const key = keyName(event)
    if (event.isComposing || event.defaultPrevented || event.altKey) return false
    if (key === '?' || (event.metaKey || event.ctrlKey) && key === 'e') {
      event.preventDefault()
      if (!event.repeat) open()
      return true
    }
    const modified = event.metaKey || event.ctrlKey
    if (modified && (key !== 'F6' || event.shiftKey)) return false
    const chord = modified ? instrumentKey : (event.shiftKey ? 'shift+' : '') + key
    const pair = [...keys].find(([, value]) => value === chord)
    if (!pair) return false
    event.preventDefault()
    if (event.repeat || !commit()) return true
    try {
      const item = commands().find(cmd => cmd.id === pair[0])
      if (!item) fail(new Error('이 악보에서 사용할 수 없는 단축키입니다.'))
      else if (item.reason) fail(new Error(item.reason))
      else run(item)
    } catch (error) { fail(error) }
    return true
  }
  return { open, handle, destroy, get keys() { return keys }, get opened() { return !!opened } }
}
