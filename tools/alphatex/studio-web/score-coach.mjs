import { noteTarget, projectKeepers } from './score-chat.mjs'

// A conversation belongs to one saved passage and one invited Keeper.
// Changing passage detaches the listener. Returning can reconnect the same
// operation, even if the first response disappeared before its acceptance.
export function sectionConversation({ arrangements, access, revision, active }, changed) {
  const threads = new Map()
  let selected, key, rows = [], listening
  function disconnect() {
    if (!listening) return
    const { controller, row } = listening
    listening = null
    controller.abort()
    row.state = 'interrupted'
    row.message = '답변 수신을 멈췄습니다. Keeper는 계속 답할 수 있습니다.'
  }
  function select(target, keeper) {
    const nextKey = target && keeper ? JSON.stringify([target, keeper]) : null
    if (key === nextKey) return
    disconnect()
    if (target?.project_id !== selected?.target.project_id || target?.revision !== selected?.target.revision) threads.clear()
    key = nextKey
    selected = key && { target, keeper }
    rows = threads.get(key) ?? []
  }
  async function send(text, parent) {
    if (!selected || listening || !active()) return
    let row
    if (text === undefined) {
      row = rows.at(-1)
      if (row?.state !== 'interrupted') return
    } else {
      if (!text.trim()) return
      if (parent && (parent.state !== 'answered' || !rows.includes(parent))) return
      const previous = parent && { question: parent.request.text, answer: parent.reply }
      row = { request: { ...selected, requestId: 'music-question-' + crypto.randomUUID(), text: text.trim(),
        ...(previous && { previous }) } }
      rows.push(row)
      threads.set(key, rows)
    }
    const controller = new AbortController()
    listening = { controller, row }
    const current = () => active() && listening?.controller === controller
    row.state = 'checking'
    changed()
    try {
      const answer = await arrangements.question(row.request, {
        access, revision, signal: controller.signal,
        onAccepted() {
          if (!current()) return
          row.state = 'waiting'
          changed()
        },
      })
      if (!current()) return
      row.state = 'answered'
      row.reply = answer
    } catch (error) {
      if (!current()) return
      row.state = error.settled ? 'failed' : 'interrupted'
      row.message = error.message
    } finally {
      if (current()) {
        listening = null
        changed()
      }
    }
  }
  return { select, send, disconnect, rows: () => rows, listening: () => !!listening }
}

const prompts = [
  ['다음 음', '지금 프레이즈에서 다음 마디로 이어질 음을 고르고, 어떤 느낌으로 연결되는지 설명해 줘.'],
  ['긴장과 해결', '길게 끌면 부딪힐 음과 그 이유를 짚어 줘. 그 음을 살릴 해결 방법도 있을까?'],
  ['다른 장르', '이 구간에 어울리는 장르와 의외의 장르를 하나씩 골라 리듬과 악기 배치를 비교해 줘.'],
  ['뜻밖의 전개', '이 모티프의 특징 하나는 남기고, 다음 섹션을 낯설게 여는 방법을 제안해 줘.'],
  ['같이 쓰기', '한 번에 한 가지씩 내게 물어보며 이 구간을 함께 다듬어 줘. 먼저 듣고 싶은 느낌부터 물어봐 줘.'],
]

export function scoreCoach(host, bridge) {
  host.innerHTML = `<summary>Keeper에게 묻기 <span data-coach="scope"></span></summary>
    <div class="ms-coach-body">
      <div class="ms-coach-tools">
        <label>초대한 Keeper <select data-coach="keeper"></select></label>
        <button type="button" data-coach="refresh">명단 새로고침</button>
        <span>악보 읽기만 요청합니다. 초대할 때 준 편집 권한은 그대로입니다.</span>
      </div>
      <ol aria-label="이 구간의 대화" data-coach="log" aria-live="polite"></ol>
      <div class="ms-coach-tools" data-coach="prompts"></div>
      <div data-coach="quote" hidden>
        <div class="ms-coach-tools">함께 보낼 문답<button type="button" data-coach="detach">인용 취소</button></div>
        <blockquote data-coach="excerpt"></blockquote>
      </div>
      <form>
        <textarea data-coach="input" rows="2" aria-label="선택 구간에 관해 질문하기" required
          placeholder="여기서 후렴으로 넘어갈 때, 어느 음을 길게 잡으면 좋을까?"></textarea>
        <button type="submit" data-coach="send" class="ms-primary" title="Ctrl 또는 ⌘ + Enter">질문 보내기</button>
      </form>
      <div class="ms-coach-tools"><span data-coach="status" role="status"></span>
        <button type="button" data-coach="stop" hidden>수신 중지</button>
        <button type="button" data-coach="retry" hidden>같은 질문 다시 연결</button>
      </div>
    </div>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-coach]')].map(el => [el.dataset.coach, el]))
  const form = host.querySelector('form')
  const available = !!(bridge.access?.list && bridge.arrangements?.question && bridge.revision)
  const conversation = sectionConversation(bridge, draw)
  const drafts = new Map()
  let target, project, dirty, busy, read, rosterError, parent, destroyed = false
  const enabled = () => !!(available && target && ui.keeper.value && !dirty && !busy && !read &&
    !conversation.listening() && !destroyed && bridge.active())

  function hint(last) {
    if (!available) return '이 작업실에는 Keeper 연결이 없습니다.'
    if (!target) return '악보에서 질문할 마디를 선택하세요.'
    if (dirty) return '선택 구간을 저장한 뒤 질문을 보낼 수 있습니다.'
    if (read) return '초대한 Keeper를 확인하고 있습니다.'
    if (rosterError) return rosterError
    if (!ui.keeper.options.length) return '‘Keeper와 작업’에서 이 곡에 초대한 뒤 명단을 새로고침하세요.'
    if (!ui.keeper.value) return '질문을 받을 Keeper를 선택하세요.'
    if (last?.state === 'checking') return '권한과 저장본을 확인하고 있습니다.'
    if (last?.state === 'waiting') return '질문이 접수됐습니다. 답변을 기다립니다.'
    return ''
  }

  function controls() {
    const last = conversation.rows().at(-1)
    ui.keeper.disabled = !!read || !ui.keeper.options.length
    ui.refresh.disabled = !available || !!read || conversation.listening()
    ui.send.disabled = !enabled() || !ui.input.value.trim()
    ui.retry.hidden = last?.state !== 'interrupted'
    ui.retry.disabled = !enabled()
    ui.stop.hidden = !conversation.listening()
    ui.status.textContent = hint(last)
    ui.status.parentElement.hidden = !ui.status.textContent && ui.stop.hidden && ui.retry.hidden
  }

  function cite(row) {
    parent = row
    ui.quote.hidden = !row
    ui.excerpt.textContent = row ? [row.request.text, row.reply].join('\n') : ''
    ui.excerpt.scrollTop = 0
  }

  function draw() {
    if (parent && !conversation.rows().includes(parent)) cite()
    ui.log.replaceChildren(...conversation.rows().map(row => {
      const item = document.createElement('li'), question = document.createElement('p')
      question.textContent = row.request.text
      item.append(question)
      if (row.state === 'answered') {
        const answer = document.createElement('p')
        answer.textContent = row.reply
        item.append(answer)
        if (bridge.arrange) {
          const arrange = document.createElement('button')
          arrange.type = 'button'
          arrange.textContent = '이 답으로 편곡 요청 작성'
          arrange.disabled = !enabled()
          arrange.onclick = () => {
            if (enabled()) bridge.arrange(row.reply, row.request.keeper)
          }
          item.append(arrange)
        }
        const more = document.createElement('button')
        more.type = 'button'
        more.dataset.follow = row.request.requestId
        more.textContent = '이 답에 이어 묻기'
        more.disabled = !enabled()
        more.onclick = () => {
          if (!enabled() || !conversation.rows().includes(row)) return
          cite(row)
          ui.input.focus()
        }
        item.append(more)
      } else if (row.state === 'failed' || row.state === 'interrupted') {
        const error = document.createElement('span')
        error.textContent = row.message
        item.append(error)
      }
      return item
    }))
    ui.log.scrollTop = ui.log.scrollHeight
    controls()
  }

  function choose() {
    conversation.select(target, ui.keeper.value)
    draw()
  }

  async function refresh() {
    if (!available || !project || destroyed || conversation.listening()) return
    read?.abort()
    const controller = new AbortController()
    read = controller
    const keeper = ui.keeper.value
    rosterError = ''
    controls()
    const live = () => !destroyed && bridge.active() && read === controller
    try {
      const names = await projectKeepers(bridge.access, project, controller.signal)
      if (!live()) return
      ui.keeper.replaceChildren(...Array.from(names, name => new Option(name, name)))
      if (keeper && names.has(keeper)) ui.keeper.value = keeper
      else if (names.size && (keeper || names.size > 1)) {
        ui.keeper.prepend(new Option('선택하세요', ''))
        ui.keeper.value = ''
      }
    } catch (error) {
      if (!live()) return
      rosterError = error.message
      ui.keeper.replaceChildren()
    } finally {
      if (live()) { read = null; choose() }
    }
  }

  function ask(text) {
    if (destroyed || host.hidden) return
    host.open = true
    ui.input.value = text
    ui.input.focus()
    controls()
  }

  for (const [label, text] of prompts) {
    const button = document.createElement('button')
    button.type = 'button'
    button.textContent = label
    button.onclick = () => ask(text)
    ui.prompts.append(button)
  }
  form.onsubmit = event => {
    event.preventDefault()
    if (!enabled() || !ui.input.value.trim()) return
    const text = ui.input.value, quoted = parent
    ui.input.value = ''
    cite()
    void conversation.send(text, quoted)
  }
  ui.detach.onclick = () => { cite(); ui.input.focus() }
  ui.input.oninput = () => controls()
  ui.input.onkeydown = event => {
    if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !event.isComposing) {
      event.preventDefault()
      if (!ui.send.disabled) form.requestSubmit()
    }
  }
  ui.retry.onclick = () => { if (enabled()) void conversation.send() }
  ui.stop.onclick = () => { conversation.disconnect(); draw() }
  ui.keeper.onchange = choose
  ui.refresh.onclick = () => void refresh()
  host.ontoggle = () => { if (host.open) void refresh() }

  return {
    update({ song, track, range, dirty: edited, busy: working }) {
      const next = noteTarget(song, track, range)
      const switched = project !== song?.id
      const moved = switched || next?.part_id !== target?.part_id ||
        next?.start_tick !== target?.start_tick || next?.end_tick !== target?.end_tick
      const newVersion = switched || next?.revision !== target?.revision
      const changed = moved || newVersion || dirty !== edited || busy !== working
      host.hidden = !song || !track
      if (newVersion) drafts.clear()
      if (moved) {
        if (!newVersion && target && ui.input.value) drafts.set(JSON.stringify(target), ui.input.value)
        const key = JSON.stringify(next)
        ui.input.value = drafts.get(key) ?? ''
        drafts.delete(key)
      }
      if (switched) {
        read?.abort()
        read = null
        ui.keeper.replaceChildren()
        rosterError = ''
        host.open = false
      }
      project = song?.id
      target = next
      dirty = edited
      busy = working
      if (dirty) conversation.disconnect()
      const label = target ? track.name + ' · ' + (range.firstBar === range.lastBar ? range.firstBar
        : range.firstBar + '–' + range.lastBar) + '마디' : ''
      if (ui.scope.textContent !== label) ui.scope.textContent = label
      if (changed) choose()
    },
    ask,
    destroy() {
      destroyed = true
      read?.abort()
      conversation.disconnect()
      host.ontoggle = null
    },
  }
}
