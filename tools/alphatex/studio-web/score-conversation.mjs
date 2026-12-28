// A conversation belongs to one saved passage and one invited Keeper.
// Changing passage detaches the listener. Returning can reconnect the same
// operation, even if the first response disappeared before its acceptance.
export function sectionConversation({ arrangements, access, revision, active }, changed) {
  const threads = new Map()
  let selected, scope, key, rows = [], listening
  function disconnect() {
    if (!listening) return
    const { controller, row } = listening
    listening = null
    controller.abort()
    row.state = 'interrupted'
    row.message = '답변 수신을 멈췄습니다. Keeper는 계속 답할 수 있습니다.'
  }
  function select(target, keeper, selectionKey) {
    // Different written beats or staves can have identical playback ticks.
    // Their identity stays in this window and never enters the read request.
    const nextKey = target && keeper ? JSON.stringify([target, keeper, selectionKey]) : null
    const changedSong = target?.project_id !== scope?.project_id || target?.revision !== scope?.revision
    if (key === nextKey && !changedSong) return
    disconnect()
    // A temporary roster failure can remove the recipient without
    // changing the saved song. Hide the conversation until selected again.
    if (changedSong) threads.clear()
    scope = target
    key = nextKey
    selected = key && { target, keeper }
    rows = threads.get(key) ?? []
  }
  function send(text, parent) {
    if (!selected || listening || !active() || !text.trim()) return
    if (parent && (parent.state !== 'answered' || !rows.includes(parent))) return
    const previous = parent && { question: parent.request.text, answer: parent.reply }
    const row = { request: { ...selected, requestId: 'music-question-' + crypto.randomUUID(), text: text.trim(),
      ...(previous && { previous }) } }
    rows.push(row)
    threads.set(key, rows)
    return listen(row)
  }
  function retry(row) {
    if (!selected || listening || !active() || !rows.includes(row) || row.state !== 'interrupted') return
    return listen(row)
  }
  async function listen(row) {
    const controller = new AbortController()
    listening = { controller, row }
    const current = () => active() && listening?.controller === controller
    row.state = 'checking'
    changed(row)
    try {
      const answer = await arrangements.question(row.request, {
        access, revision, signal: controller.signal,
        onAccepted() {
          if (!current()) return
          row.state = 'waiting'
          changed(row)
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
        changed(row)
      }
    }
  }
  return { select, send, retry, disconnect, rows: () => rows, listening: () => listening?.row }
}

// Keep unsent questions across a save at the same addresses, separately
// per recipient. A version change still detaches any quoted answer.
// An unaddressed prompt may be given to the first Keeper the user picks.
export function questionDrafts() {
  const drafts = new Map()
  let current
  return (target, keeper, text, selectionKey) => {
    const passage = target && JSON.stringify([target.project_id, target.part_id, target.start_tick, target.end_tick, selectionKey])
    const key = passage && JSON.stringify([passage, keeper])
    if (current?.key === key) return text
    if (current?.project !== target?.project_id) drafts.clear()
    else if (current && text) drafts.set(current.key, text)
    current = target ? { project: target.project_id, key } : null
    if (!current) return ''
    const unaddressed = JSON.stringify([passage, ''])
    const take = drafts.has(key) || !keeper ? key : unaddressed
    const draft = drafts.get(take) ?? ''
    drafts.delete(take)
    return draft
  }
}
