import { makeOption } from './gp-option.mjs'
import { noteTarget, projectKeepers } from './score-chat.mjs'
import { inComparison, questionDrafts, sectionConversation, takeRecipients } from './score-conversation.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'

const prompts = [
  ['다음 음', '지금 프레이즈에서 다음 마디로 이어질 음을 고르고, 어떤 느낌으로 연결되는지 설명해 줘.'],
  ['기타 운지', '저장된 줄과 프렛을 보고 손을 많이 옮기는 곳과 더 편한 운지를 짚어 줘. 정해진 운지와 제안을 구분해 줘.'],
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
        <button type="button" data-coach="manage" hidden>초대 관리…</button>
        <span>악보 읽기만 요청합니다. 초대할 때 준 편집 권한은 그대로입니다.</span>
        <button type="button" data-coach="back" aria-keyshortcuts="Escape" hidden>편집으로 돌아가기 Esc</button>
      </div>
      <details data-coach="history" hidden>
        <summary data-coach="historyLabel"></summary>
        <ol data-coach="archived" aria-label="이전 저장본의 문답"></ol>
      </details>
      <ol aria-label="이 구간의 대화" data-coach="log" aria-live="polite"></ol>
      <div class="ms-coach-tools" data-coach="prompts"></div>
      <div data-coach="quote" hidden>
        <div class="ms-coach-tools">함께 보낼 문답<button type="button" data-coach="detach">인용 취소</button></div>
        <blockquote data-coach="excerpt"></blockquote>
      </div>
      <form>
        <textarea data-coach="input" rows="2" aria-label="선택 구간에 관해 질문하기" required
          placeholder="여기서 후렴으로 넘어갈 때, 어느 음을 길게 잡으면 좋을까?"></textarea>
        <button type="button" data-coach="save" aria-keyshortcuts="Meta+S Control+S" hidden>곡 저장</button>
        <button type="submit" data-coach="send" class="ms-primary" title="Ctrl 또는 ⌘ + Enter">질문 보내기</button>
      </form>
      <div class="ms-coach-tools"><span data-coach="status" role="status"></span>
        <button type="button" data-coach="stop" hidden>수신 중지</button>
      </div>
    </div>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-coach]')].map(el => [el.dataset.coach, el]))
  const form = host.querySelector('form')
  const available = !!(bridge.access?.list && bridge.arrangements?.question && bridge.revision)
  const conversation = sectionConversation(bridge, draw)
  const draftFor = questionDrafts()
  const returnTo = takeRecipients()
  let takes, take, preferred = '', shownHistory
  let target, project, revision, selectionKey, dirty, busy, read, rosterError, saveError, parent, destroyed = false
  const canOpen = () => !!(available && target && !host.hidden && !destroyed && !busy && bridge.active())
  const enabled = () => !!(canOpen() && ui.keeper.value && !dirty && !read && !conversation.listening())

  function hint(pending) {
    if (!available) return '이 작업실에는 Keeper 연결이 없습니다.'
    if (!target) return '악보에서 질문할 마디를 선택하세요.'
    if (dirty) return saveError || (inComparison(target, takes) ? take + '안만 곡에 저장됩니다. ' : '') +
      '곡을 저장한 뒤 질문을 보낼 수 있습니다. 저장해도 질문은 자동으로 보내지 않습니다.'
    if (read) return '초대한 Keeper를 확인하고 있습니다.'
    if (rosterError) return rosterError
    if (!ui.keeper.options.length) return '‘Keeper와 작업’에서 이 곡에 초대한 뒤 명단을 새로고침하세요.'
    if (!ui.keeper.value) return '질문을 받을 Keeper를 선택하세요.'
    if (pending?.state === 'checking') return '권한과 저장본을 확인하고 있습니다.'
    if (pending?.state === 'waiting') return '질문이 접수됐습니다. 답변을 기다립니다.'
    return ''
  }

  function controls() {
    const pending = conversation.listening()
    updateControl(ui.keeper, { disabled: !!read || !ui.keeper.options.length })
    updateControl(ui.refresh, { disabled: !available || !!read || !!pending })
    updateControl(ui.save, { hidden: !available || !target || !dirty || !bridge.saveScore, disabled: !!busy })
    updateControl(ui.manage, { hidden: !available || !bridge.manageAccess, disabled: !!busy || !!pending })
    updateControl(ui.back, { hidden: !bridge.returnToEditor, disabled: !!busy })
    updateControl(ui.send, { disabled: !enabled() || !ui.input.value.trim() })
    updateControl(ui.stop, { hidden: !pending })
    const message = hint(pending)
    writeLabel(ui.status, message)
    updateControl(ui.status.parentElement, { hidden: !message && !pending })
  }

  function cite(row) {
    parent = row
    ui.quote.hidden = !row
    ui.excerpt.textContent = row ? [row.request.text, row.reply].join('\n') : ''
    // Switching takes also swaps the quoted answer. Setting scrollTop on
    // a closed panel forces layout in the editor's keydown handler.
    if (row && host.open && !host.hidden) ui.excerpt.scrollTop = 0
  }

  function drawHistory(rows) {
    if (rows === shownHistory) return
    shownHistory = rows
    if (!rows.length && ui.history.hidden) return
    ui.history.open = false
    ui.history.hidden = !rows.length
    writeLabel(ui.historyLabel, '이전 저장본의 문답 ' + rows.length + '건 · 읽기 전용')
    ui.archived.replaceChildren(...rows.map(row => {
      const item = document.createElement('li'), question = document.createElement('p'), answer = document.createElement('p')
      item.title = '저장본 ' + row.request.target.revision
      question.textContent = row.request.text
      answer.textContent = row.state === 'answered' ? row.reply : row.state === 'interrupted'
        ? '답변 수신이 끊겼습니다. 이전 저장본의 요청은 다시 연결할 수 없습니다.' : row.message
      item.append(question, answer)
      return item
    }))
  }
  function draw(focus) {
    if (parent && !conversation.rows().includes(parent)) cite()
    drawHistory(conversation.history())
    // Reading scrollHeight after a selection flushes style and layout
    // even when the closed panel has never contained a question.
    if (!conversation.rows().length) {
      if (ui.log.firstChild) ui.log.replaceChildren()
      return controls()
    }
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
        if (row.state === 'interrupted') {
          const retry = document.createElement('button')
          retry.type = 'button'
          retry.dataset.coach = 'retry'
          retry.textContent = '같은 질문 다시 연결'
          retry.disabled = !enabled()
          retry.onclick = () => { if (enabled()) void conversation.retry(row) }
          item.append(retry)
        }
      }
      return item
    }))
    const item = focus && ui.log.children[conversation.rows().indexOf(focus)]
    if (item && item !== ui.log.lastElementChild)
      ui.log.scrollTop += item.getBoundingClientRect().top - ui.log.getBoundingClientRect().top
    else if (host.open && !host.hidden) ui.log.scrollTop = ui.log.scrollHeight
    controls()
  }

  function choose(quote) {
    const draft = draftFor(target, ui.keeper.value, ui.input.value, selectionKey, project, takes)
    if (ui.input.value !== draft) ui.input.value = draft
    conversation.select(target, ui.keeper.value, selectionKey, { project_id: project, revision }, takes)
    if (quote && conversation.rows().includes(quote)) cite(quote)
    draw()
  }

  async function refresh() {
    if (!available || !project || host.hidden || destroyed || conversation.listening()) return
    read?.abort()
    const controller = new AbortController()
    read = controller
    rosterError = ''
    draw()
    const live = () => !destroyed && bridge.active() && read === controller
    try {
      const names = await projectKeepers(bridge.access, project, controller.signal)
      if (!live()) return
      const options = Array.from(names, name => makeOption(name, name))
      // The musician can switch takes while this list is in flight.
      // Never substitute a new recipient for one who lost access.
      const recipient = names.has(preferred) ? preferred : !preferred && options.length === 1 ? options[0].value : ''
      if (recipient) preferred = recipient
      if (options.length > 1 || (options.length && !recipient)) options.unshift(makeOption('선택하세요', ''))
      ui.keeper.replaceChildren(...options)
      ui.keeper.value = recipient
    } catch (error) {
      if (!live()) return
      rosterError = error.message
      ui.keeper.replaceChildren()
    } finally {
      if (live()) { read = null; choose() }
    }
  }

  function ask(text) {
    if (destroyed || host.hidden || !target) return
    if (ui.input.value.trim() && ui.input.value !== text && !window.confirm('작성 중인 질문을 이 초안으로 바꿀까요?')) return
    host.open = true
    ui.input.value = text
    ui.input.focus()
    controls()
  }

  // Opening a passage leaves the draft for this recipient intact. Only
  // an explicit submit below can start a conversation.
  function open() {
    if (!canOpen()) return false
    host.open = true
    ui.input.focus({ preventScroll: true })
    host.scrollIntoView?.({ block: 'nearest' })
    ui.input.scrollIntoView?.({ block: 'nearest' })
    return true
  }
  function back() {
    if (busy || !bridge.returnToEditor) return
    bridge.returnToEditor()
    host.open = false
  }
  async function save() {
    if (!canOpen() || !dirty || !bridge.saveScore) return
    const before = project
    saveError = ''
    let failure
    try { failure = await bridge.saveScore(ui.input) }
    catch (error) { failure = error.message }
    if (destroyed || project !== before || !bridge.active()) return
    if (host.open && document.activeElement === ui.input) form.scrollIntoView?.({ block: 'nearest' })
    if (failure && dirty) {
      saveError = failure
      controls()
    }
  }
  ui.back.onclick = back
  ui.manage.onclick = () => bridge.manageAccess?.()
  ui.save.onclick = () => void save()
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
  function leave(event) {
    if (event.key !== 'Escape' || !bridge.returnToEditor || !host.open || event.defaultPrevented ||
        event.isComposing || event.altKey || event.shiftKey || event.ctrlKey || event.metaKey) return
    event.preventDefault()
    if (!event.repeat) back()
  }
  host.addEventListener('keydown', leave)
  ui.input.onkeydown = event => {
    if (event.isComposing || event.altKey || event.shiftKey || !(event.metaKey || event.ctrlKey)) return
    if (event.key === 'Enter') {
      event.preventDefault()
      if (!event.repeat && !ui.send.disabled) form.requestSubmit()
    } else if ((event.key.toLowerCase() === 's' || event.code === 'KeyS') && bridge.saveScore) {
      event.preventDefault()
      if (!event.repeat) void save()
    }
  }
  ui.stop.onclick = () => { conversation.disconnect(); draw() }
  ui.keeper.onchange = () => { preferred = ui.keeper.value; choose() }
  ui.refresh.onclick = () => void refresh()
  ui.history.ontoggle = () => {
    if (host.open && ui.history.open) host.scrollIntoView?.({ block: 'nearest' })
  }
  host.ontoggle = () => {
    if (!host.open) {
      ui.history.open = false
      return
    }
    if (parent && !host.hidden) ui.excerpt.scrollTop = 0
    void refresh()
  }

  return {
    update({ song, track, range, selection, takes: versions, dirty: edited, busy: working, visible = true }) {
      const next = noteTarget(song, track, range)
      const switched = project !== song?.id
      const moved = switched || versions !== takes || versions?.active() !== take ||
        selection?.key !== selectionKey || next?.part_id !== target?.part_id ||
        next?.start_tick !== target?.start_tick || next?.end_tick !== target?.end_tick
      const newVersion = switched || revision !== song?.revision
      const choice = returnTo(versions, next, preferred, parent, switched, newVersion)
      if (moved || newVersion || !edited) saveError = ''
      const wasHidden = host.hidden
      updateControl(host, { hidden: !visible || !song || !track })
      const changed = moved || newVersion || dirty !== edited || busy !== working || wasHidden !== host.hidden
      if (newVersion || host.hidden) {
        read?.abort()
        read = null
      }
      if (switched) {
        preferred = ''
        ui.keeper.replaceChildren()
        rosterError = ''
        host.open = false
      } else if (choice) {
        const only = ui.keeper.options.length === 1 ? ui.keeper.options[0].value : ''
        preferred = choice.keeper || only
        ui.keeper.value = preferred
      }
      project = song?.id
      revision = song?.revision
      target = next
      takes = versions
      take = takes?.active()
      if (form.hidden !== !target) form.hidden = ui.prompts.hidden = !target
      selectionKey = selection?.key
      dirty = edited
      busy = working
      if (dirty || busy || host.hidden) conversation.disconnect()
      const label = target ? track.name + ' · ' + (selection?.label ??
        (range.firstBar === range.lastBar ? range.firstBar : range.firstBar + '–' + range.lastBar) + '마디') : ''
      writeLabel(ui.scope, inComparison(target, takes) ? label + ' · ' + take + '안' : label)
      if (changed) choose(choice?.quote)
      if ((wasHidden || newVersion) && !host.hidden && host.open) void refresh()
    },
    ask, open, canOpen,
    destroy() {
      destroyed = true
      host.removeEventListener('keydown', leave)
      read?.abort()
      conversation.disconnect()
      ui.history.ontoggle = null
      host.ontoggle = null
    },
  }
}
