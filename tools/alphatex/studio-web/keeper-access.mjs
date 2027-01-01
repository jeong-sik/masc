// The host owns authentication and the private Lane port. This panel owns the
// selection, so a reply for a previously open project cannot populate it.
export function keeperAccessPanel(menu, access, active) {
  menu.innerHTML = `<summary>Keeper와 작업</summary><div>
    <p data-k="scope"></p>
    <form><label>Keeper 이름<input required autocomplete="off" spellcheck="false" placeholder="예: music-sensei"></label>
      <button type="submit" class="ms-primary">권한 주기</button></form>
    <ul aria-label="이 곡에 접근할 수 있는 Keeper"></ul>
    <p data-k="status" role="status"></p>
    <div class="ms-keeper-actions"><button type="button" data-k="more" hidden>더 보기</button>
      <button type="button" data-k="refresh">새로고침</button></div></div>`
  const field = key => menu.querySelector('[data-k="' + key + '"]')
  const summary = menu.querySelector('summary')
  const form = menu.querySelector('form'), input = form.querySelector('input')
  const list = menu.querySelector('ul'), status = field('status')
  const more = field('more'), refresh = field('refresh')
  let project, read, nextOffset = null, loaded = false, busy = false, focusAfterRead = false
  const pending = new Map()
  const current = selection => active() && project === selection && menu.open
  function controls() {
    form.querySelector('button').disabled = !loaded || busy
    input.disabled = !loaded || busy
    more.hidden = nextOffset === null
    for (const b of [more, refresh, ...list.querySelectorAll('button')]) b.disabled = busy || (!loaded && b !== refresh)
  }
  function reset() {
    if (!menu.open) focusAfterRead = false
    read?.abort()
    read = null
    busy = loaded = false
    nextOffset = null
    status.textContent = ''
    list.replaceChildren()
    controls()
  }
  async function load(append = false, receipt = '') {
    const selection = project
    if (!selection || !current(selection)) return
    const offset = append ? nextOffset : 0
    if (offset === null) return
    read?.abort()
    const request = new AbortController()
    read = request
    busy = true
    if (!append) {
      loaded = false
      list.replaceChildren()
      nextOffset = null
    }
    status.textContent = [receipt, '권한 목록을 읽는 중…'].filter(Boolean).join(' ')
    controls()
    try {
      // Closing and reopening the same song can overlap a dispatched change.
      await pending.get(selection.id)
      if (!current(selection) || request.signal.aborted) return
      const page = await access.list(selection.id, offset, request.signal)
      if (!current(selection) || request.signal.aborted) return
      const existing = new Set(Array.from(list.children, row => row.dataset.keeper))
      for (const name of page.items) {
        if (existing.has(name)) continue
        existing.add(name)
        const row = document.createElement('li'), label = document.createElement('span'), revoke = document.createElement('button')
        row.dataset.keeper = label.textContent = name
        revoke.type = 'button'
        revoke.textContent = '회수'
        revoke.setAttribute('aria-label', name + ' 권한 회수')
        revoke.onclick = () => change(selection, name, false)
        row.append(label, revoke)
        list.append(row)
      }
      loaded = true
      nextOffset = page.next_offset
      status.textContent = [receipt, list.childElementCount ? '' : '권한을 받은 Keeper가 없습니다.'].filter(Boolean).join(' ')
    } catch (e) {
      if (current(selection) && !request.signal.aborted) status.textContent = [receipt, e.message].filter(Boolean).join(' ')
    } finally {
      if (read === request) {
        read = null
        busy = false
        controls()
        if (focusAfterRead) {
          focusAfterRead = false
          if (current(selection) && document.activeElement === summary) (loaded ? input : refresh).focus()
        }
      }
    }
  }
  async function change(selection, name, enabled) {
    if (!name || !current(selection) || !loaded || busy) return
    busy = true
    controls()
    status.textContent = '권한을 변경하는 중…'
    const update = access.set(selection.id, name, enabled)
    // A mutation already sent still settles if the operator switches songs.
    const settled = update.catch(() => {})
    pending.set(selection.id, settled)
    try {
      await update
      if (!current(selection)) return
      if (enabled) input.value = ''
      await load(false, enabled ? name + '에게 권한을 줬습니다.' : name + '의 권한을 회수했습니다.')
    } catch (e) {
      if (!current(selection)) return
      loaded = busy = false
      status.textContent = e.message + ' 새로고침해서 현재 권한을 확인하세요.'
      controls()
    } finally {
      if (pending.get(selection.id) === settled) pending.delete(selection.id)
    }
  }
  form.onsubmit = e => { e.preventDefault(); void change(project, input.value.trim(), true) }
  more.onclick = () => load(true)
  refresh.onclick = () => load()
  menu.ontoggle = () => {
    reset()
    if (menu.open) void load()
  }
  // Enter from a passage question. The name field is disabled until the
  // current roster arrives. Leave a musician who moved elsewhere alone.
  function open() {
    if (!project || !active() || menu.hidden) return
    if (menu.open && !busy) return (loaded ? input : refresh).focus()
    focusAfterRead = true
    menu.open = true
    summary.focus()
  }
  function select(song) {
    if (project === song || (song && project?.id === song.id)) return
    project = song
    menu.open = false
    menu.hidden = !song
    input.value = ''
    field('scope').textContent = song?.kind === 'audio'
      ? '이 Keeper가 저장된 WAV의 구간, 게인, 페이드를 편집할 수 있습니다.'
      : '이 Keeper가 저장된 곡의 트랙과 음표를 읽고 MIDI 프레이즈를 추가할 수 있습니다.'
    reset()
  }
  return { select, open: access.set ? open : undefined }
}
