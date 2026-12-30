import { updateControl, writeLabel } from './studio-labels.mjs'

// The musician reviews the saved request and the Keeper's take in the same editor.
export function arrangementPanel(panel, port, studio) {
  panel.innerHTML = `<summary>Keeper에게 구간 편곡 요청</summary><div class="ms-proposal-body">
    <form><label data-k="sourceRow" hidden>원본<select data-k="source"></select></label>
      <label data-k="barsRow" hidden>마디<input data-k="fromBar" type="number" min="1" step="1" inputmode="numeric">–<input data-k="toBar" type="number" min="1" step="1" inputmode="numeric"></label>
      <label>선택 구간<output data-k="range"></output></label>
      <label>Keeper<input name="keeper" required autocomplete="off" placeholder="music-sensei"></label>
      <label class="ms-phrase-prompt">편곡 요청<textarea name="instruction" rows="2" required placeholder="마지막 박에 셋잇단을 넣은 베이스를 만들어 줘"></textarea></label>
      <button class="ms-primary" type="submit">요청 보내기</button></form>
    <p data-k="hint"></p>
    <div class="ms-proposal-list"><label>이 곡의 요청<select data-k="history"></select></label>
      <button type="button" data-k="more" hidden>이전 요청 더 보기</button>
      <button type="button" data-k="refresh">새로고침</button></div>
    <div data-k="review" hidden><p data-k="detail"></p>
      <div class="ms-proposal-actions">
        <button type="button" data-k="notify">Keeper에게 다시 전달</button>
        <button type="button" data-k="original">원곡 구간 듣기</button><button type="button" data-k="take">제안 포함 듣기</button>
        <button type="button" data-k="swap">바꿔서 듣기</button>
        <button type="button" data-k="stop">듣기 정지</button><button type="button" data-k="put" class="ms-primary">이 마디에 바꿔 넣기</button>
        <button type="button" data-k="apply">새 파트로 추가</button>
        <button type="button" data-k="discard">요청 버리기</button></div></div>
    <p role="status" data-k="status"></p></div>`
  const el = Object.fromEntries([...panel.querySelectorAll('[data-k]')].map(node => [node.dataset.k, node]))
  const form = panel.querySelector('form')
  const submit = form.querySelector('button')
  const keeper = form.elements.namedItem('keeper'), instruction = form.elements.namedItem('instruction')
  const states = { requested: '응답 대기', proposed: '제안 도착', applying: '적용 확인 중', applied: '적용됨', discarded: '버림' }
  let song, part, selection, dirty, editorBusy, working = false
  // A Cubase song's audio tracks, any of which can be the source instead of
  // the selected MIDI part.
  let audio = [], audioFor = null, audioRead = 0, readingAudio = false
  let record = null, next = null, retryRequest, timer, session = 0, reading
  let listening = null, playbackVersion = 0, deliveryState
  // A request from the score that waits for the panel to open.
  let asked = null
  const options = new Map()
  const ids = row => ({ project_id: row.project_id, request_id: row.request_id })
  const unsent = () => new Error('편곡 요청 창이 닫혀 보내지 않았습니다. 다시 맡기세요.')
  function status(text) { el.status.textContent = text }
  function current(epoch) { return studio.active() && epoch === session && panel.open }
  function stopRead() {
    clearTimeout(timer)
    reading?.abort()
    reading = undefined
  }
  function clear() {
    ++session
    stopRead()
    record = null
    deliveryState = undefined
    working = false
    options.clear()
    el.history.replaceChildren()
    next = null
    status('')
    studio.stopAudition()
  }
  const audioSource = () => el.source.value === '' ? null : audio.find(t => String(t.index) === el.source.value) ?? null
  const sourceReady = () => el.source.value === '' || !readingAudio && !!audioSource()
  function resetSources() {
    audio = []
    el.source.replaceChildren(new Option('선택한 MIDI 트랙', ''))
    el.sourceRow.hidden = true
  }
  const sourceName = row => row.track_index === undefined
    ? [...song.tracks, ...song.parts].find(t => t.id === row.part_id)?.name
    : '오디오 · ' + (audio.find(t => t.index === row.track_index)?.name ?? '오디오 ' + (row.track_index + 1))
  // Each read of the list replaces the one before; a later read wins. The
  // chosen audio track stays chosen while the song still has it.
  async function loadAudio(target) {
    const read = ++audioRead
    if (target?.kind !== 'cubase' || !studio.audioTracks) {
      readingAudio = false
      return
    }
    readingAudio = true
    let tracks = []
    try { tracks = await studio.audioTracks(target) } catch (error) { if (read === audioRead) status(error.message) }
    if (read !== audioRead) return
    readingAudio = false
    // The musician can change the source, including from a score answer,
    // while this revision's list is still in flight.
    const chosen = el.source.value
    audio = tracks
    el.source.replaceChildren(new Option('선택한 MIDI 트랙', ''), ...tracks.map(t => new Option('오디오 · ' + t.name, String(t.index))))
    if (chosen && !tracks.some(t => String(t.index) === chosen)) {
      const missing = new Option('원본을 다시 선택하세요', 'missing')
      missing.disabled = true
      el.source.append(missing)
      el.source.value = missing.value
    } else el.source.value = chosen
    el.sourceRow.hidden = !tracks.length && !chosen
    controls()
  }
  // An audio source takes its bars by number: a song may have no MIDI track
  // to select them on.
  const barsRange = () => studio.barsRange?.(Number(el.fromBar.value), Number(el.toBar.value)) ?? null
  el.source.onchange = () => {
    if (audioSource() && selection) { el.fromBar.value = String(selection.firstBar); el.toBar.value = String(selection.lastBar) }
    if (audioSource() && !el.fromBar.value) el.fromBar.value = el.toBar.value = '1'
    controls()
  }
  el.fromBar.oninput = el.toBar.oninput = () => controls()
  function controls() {
    const ready = !!song && !dirty && !editorBusy && !working
    const compatible = ready && record?.expected_revision === song.revision
    writeLabel(el.hint, dirty ? '현재 편집을 먼저 저장하세요.' : '이 곡에 권한을 받은 Keeper에게 보냅니다.')
    const source = audioSource()
    updateControl(el.barsRow, { hidden: !source })
    const range = source ? barsRange() : selection, from = el.source.value === '' ? part : source
    writeLabel(el.range, from && range
      ? (source ? '오디오 · ' : '') + from.name + ' · ' + range.firstBar + '–' + range.lastBar + '마디'
      : '트랙에서 편곡할 마디를 선택하세요.')
    updateControl(submit, { disabled: !(ready && sourceReady() && from && range) })
    updateControl(el.refresh, { disabled: working })
    updateControl(el.more, { hidden: next === null, disabled: working })
    updateControl(el.history, { disabled: working })
    updateControl(el.review, { hidden: !record })
    if (!record) return
    const rangeText = studio.rangeLabel(record)
    const detail = [states[record.state], record.keeper, sourceName(record), rangeText, record.instruction, record.new_part?.name]
    const waiting = record.state === 'requested'
    const proposed = record.state === 'proposed'
    const checking = record.state === 'applying'
    const delivery = waiting && deliveryState?.id === record.request_id ? deliveryState.state : undefined
    if (delivery === 'ended') detail.push('Keeper 작업이 제안 없이 끝났습니다. 새 편곡 요청을 보내세요.')
    if (delivery === 'undelivered') detail.push('Keeper 접수 기록이 없습니다. 다시 전달하세요.')
    if (proposed && !dirty && record.expected_revision !== song.revision)
      detail.push('제안 이후 곡이 바뀌었습니다. 최신 구간으로 다시 요청하세요.')
    writeLabel(el.detail, detail.filter(Boolean).join(' · '))
    updateControl(el.notify, { hidden: !waiting || delivery === 'ended', disabled: !compatible })
    updateControl(el.original, { hidden: !proposed, disabled: !compatible, pressed: listening === 'original' })
    // Bars that are to be replaced are heard that way, not twice at once.
    updateControl(el.take, { hidden: !proposed || !!record.replace, disabled: !compatible, pressed: listening === 'take' })
    const replaces = proposed && !!studio.canReplace?.(record)
    updateControl(el.swap, { hidden: !replaces, disabled: !compatible, pressed: listening === 'swap' })
    updateControl(el.put, { hidden: !replaces, disabled: !compatible })
    updateControl(el.stop, { hidden: !proposed, disabled: listening === null })
    updateControl(el.apply, {
      // Other drums would sound on the channel of the drums that stay.
      hidden: proposed && !!record.replace && !!record.new_part?.percussion ||
        !proposed && !checking && !(record.state === 'applied' && song.revision === record.expected_revision),
      disabled: !ready || (proposed && !compatible),
    })
    writeLabel(el.apply, checking || record.state === 'applied' ? '적용 결과 확인' : '새 파트로 추가')
    updateControl(el.discard, { hidden: !waiting && !proposed, disabled: working })
  }
  function menu(row) {
    let option = options.get(row.request_id)
    if (!option) {
      option = document.createElement('option')
      option.value = row.request_id
      options.set(row.request_id, option)
      el.history.append(option)
    }
    option.textContent = row.keeper + ' · ' + states[row.state] + ' · ' + row.instruction
  }
  function show(row) {
    if (listening && (!row || row.request_id !== record?.request_id || row.project_id !== record?.project_id ||
        row.expected_revision !== song?.revision || row.state !== 'proposed')) studio.stopAudition()
    record = row
    if (row) {
      menu(row)
      el.history.value = row.request_id
    }
    controls()
  }
  // Only watch the selected outstanding request while its panel is on screen.
  function watch() {
    clearTimeout(timer)
    const settled = deliveryState?.id === record?.request_id && ['ended', 'undelivered'].includes(deliveryState?.state)
    if (!settled && record?.state === 'requested' && panel.open && !working && !document.hidden)
      timer = setTimeout(() => void load(false, true), 3000)
  }
  async function load(append = false, detailOnly = false) {
    if (!panel.open || !song || working) return
    stopRead()
    const read = new AbortController()
    reading = read
    const project_id = song.id, epoch = session
    const live = () => current(epoch) && !read.signal.aborted
    let detailRead = false
    try {
      let request_id = el.history.value
      const selectedOption = options.get(request_id)
      if (!detailOnly) {
        const page = await port.action('list_arrangements', { project_id, offset: append ? next : 0 }, read.signal)
        if (!live()) return
        if (!append) {
          options.clear()
          el.history.replaceChildren()
        }
        page.items.forEach(menu)
        next = page.next_offset
        if (selectedOption && !options.has(request_id)) {
          // A fresh first page may omit the selected request from a later page.
          options.set(request_id, selectedOption)
          el.history.append(selectedOption)
        }
        if (!request_id) request_id = el.history.options[0]?.value
        if (request_id) el.history.value = request_id
      }
      if (request_id) {
        const row = await port.action('get_arrangement', { project_id, request_id }, read.signal)
        if (!live()) return
        show(row)
        detailRead = true
        if (row.state === 'requested' && port.delivery) {
          const state = await port.delivery(row, read.signal)
          if (!live()) return
          if (state === 'ended') {
            // Keeper completion races the earlier read of its durable proposal.
            const latest = await port.action('get_arrangement', { project_id, request_id }, read.signal)
            if (!live()) return
            show(latest)
            if (retryRequest?.id === request_id) retryRequest = null
          }
          deliveryState = { id: request_id, state }
          controls()
        }
      } else show(null)
      watch()
    } catch (error) {
      if (live()) {
        if (!detailRead) show(null)
        status(error.message)
      }
    }
  }
  async function work(fn) {
    if (working || !song || !panel.open) return
    stopRead()
    working = true
    const epoch = session
    const live = () => current(epoch)
    controls()
    status('')
    try {
      await fn(live)
    } catch (error) {
      if (live()) status(error.message)
    } finally {
      if (live()) { working = false; controls(); watch() }
    }
  }
  form.onsubmit = e => {
    e.preventDefault()
    const from = audioSource(), range = from ? barsRange() : selection
    if (!sourceReady() || !range || !(from || part) || dirty || editorBusy || !keeper.value.trim() || !instruction.value.trim()) return
    const input = { project_id: song.id, expected_revision: song.revision, ...(from ? { track_index: from.index } : { part_id: part.id }),
      start_tick: range.startTick, end_tick: range.endTick, keeper: keeper.value.trim(), instruction: instruction.value.trim() }
    send(input)
  }
  // `kept` hears that the request is there, before the Keeper has heard of it, or why it is not.
  function send(input, kept = { resolve() {}, reject() {} }) {
    if (working) return kept.reject(new Error('앞의 요청을 보내는 중입니다. 잠시 뒤에 다시 맡기세요.'))
    const signature = JSON.stringify(input)
    if (retryRequest?.signature !== signature) retryRequest = { signature, id: crypto.randomUUID() }
    const request_id = retryRequest.id
    void work(async live => {
      let row
      try { row = await port.action('request_arrangement', { ...input, request_id }) } catch (error) {
        kept.reject(error)
        throw error
      }
      kept.resolve()
      if (live()) show(row)
      // Creation can settle while the musician goes back to the score.
      // A confirmed request still owns its idempotent Keeper delivery.
      if (row.state === 'requested') await port.notify(row)
      if (!live()) return
      retryRequest = null
      if (instruction.value.trim() === input.instruction && keeper.value.trim() === input.keeper) instruction.value = ''
      status(row.state === 'requested' ? 'Keeper에게 전달했습니다.' : states[row.state])
    })
  }
  el.notify.onclick = () => {
    const row = record
    void work(async live => {
      await port.notify(row)
      if (live()) {
        deliveryState = undefined
        status('Keeper에게 전달했습니다.')
      }
    })
  }
  el.history.onchange = () => { show(null); void load(false, true) }
  el.refresh.onclick = () => void load()
  el.more.onclick = () => void load(true)
  for (const key of ['original', 'take', 'swap']) {
    el[key].onclick = () => {
      const row = record, epoch = session
      status('')
      const playback = studio.audition(row, key)
      const version = ++playbackVersion
      const selected = () => version === playbackVersion && current(epoch) && record?.request_id === row.request_id
      listening = key
      controls()
      void playback.then(playing => {
        if (playing && selected()) { listening = key; controls() }
      }).catch(e => { if (selected()) { listening = null; controls(); status(e.message) } })
    }
  }
  el.stop.onclick = studio.stopAudition
  el.discard.onclick = () => {
    const row = record
    void work(async live => {
      studio.stopAudition()
      const discarded = await port.action('discard_arrangement', ids(row))
      if (live()) { show(discarded); status('요청을 버렸습니다.') }
    })
  }
  // An edit like any other: it can be undone, and the song changes when it is saved.
  el.put.onclick = () => {
    try {
      studio.stopAudition()
      const versions = studio.replace(record)
      status('고른 마디에 바꿔 넣었습니다. ' + (versions
        ? versions.before + '는 바꾸기 전, ' + versions.after + '는 바꾼 뒤입니다. 두 단추로 바꿔 들으세요.' : '되돌리려면 실행 취소를 누르세요.'))
    } catch (error) { status(error.message) }
  }
  el.apply.onclick = () => {
    const row = record
    void work(async live => {
      const applied = await studio.apply(row)
      if (live()) { show(applied); status('저장된 곡에 적용했습니다.') }
    })
  }
  panel.ontoggle = () => {
    const waiting = asked
    asked = null
    clear()
    if (!panel.open) return waiting?.kept.reject(unsent())
    controls()
    const epoch = session
    // The earlier requests come first, so that the list ends up with all of them.
    void load().then(() => {
      if (!waiting) return
      if (current(epoch)) send(waiting.input, waiting.kept)
      else waiting.kept.reject(unsent())
    })
  }
  function visible() {
    if (!document.hidden && panel.open) void load(false, !!record)
    else clearTimeout(timer)
  }
  document.addEventListener('visibilitychange', visible)
  return {
    update(nextSong, nextPart, nextRange, unsaved, busy) {
      const switched = nextSong?.id !== song?.id || nextSong?.kind !== song?.kind
      const changed = switched || nextSong?.revision !== audioFor
      if (switched) {
        clear()
        resetSources()
        el.fromBar.value = el.toBar.value = ''
        retryRequest = null
        panel.open = false
        instruction.value = keeper.value = ''
      }
      song = nextSong
      if (changed) { audioFor = nextSong?.revision; void loadAudio(nextSong) }
      part = nextPart
      selection = nextRange
      dirty = unsaved
      editorBusy = busy
      if (listening && (dirty || record?.expected_revision !== song?.revision)) studio.stopAudition()
      updateControl(panel, { hidden: !nextSong })
      controls()
    },
    listening(mode) {
      ++playbackVersion
      if (listening === mode) return
      listening = mode
      controls()
    },
    open(suggestion, invited) {
      if (suggestion && !working) {
        if (instruction.value.trim() && !window.confirm('작성 중인 편곡 요청을 이 답변으로 바꿀까요?')) return
        el.source.value = ''
        keeper.value = invited
        instruction.value = suggestion
        controls()
      }
      panel.open = true
      instruction.focus()
    },
    // Asks a Keeper for other notes in the bars that are selected, and shows how it goes.
    // It settles when the request is kept, or when it is known that it is not.
    async ask({ keeper: name, instruction: text }) {
      if (working) throw new Error('앞의 요청을 보내는 중입니다. 잠시 뒤에 다시 맡기세요.')
      if (!song || !part || !selection || dirty || editorBusy) throw new Error('곡을 저장하고 마디를 고른 뒤에 맡기세요.')
      const input = { project_id: song.id, expected_revision: song.revision, part_id: part.id, replace: true,
        start_tick: selection.startTick, end_tick: selection.endTick, keeper: name, instruction: text }
      await new Promise((resolve, reject) => {
        const kept = { resolve, reject }
        if (panel.open) return send(input, kept)
        asked = { input, kept }
        panel.open = true
      })
    },
    close() { ++audioRead; clear(); document.removeEventListener('visibilitychange', visible) },
  }
}
