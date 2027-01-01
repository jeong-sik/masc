import { takeNames } from './bar-takes.mjs'

// A take changes only the bars under comparison. Questions for other
// passages stay put. When the comparison ends the chosen take is already
// in the song, so keep its questions and drop the other versions.
export const inComparison = (target, takes) => !!(target && takes &&
  target.start_tick < takes.range.endTick && target.end_tick > takes.range.startTick)

const passageKey = (target, selection) => target &&
  JSON.stringify([target.part_id, target.start_tick, target.end_tick, selection])

// Remember only explicit choices inside this comparison. The caller
// still checks the live roster and the quoted row on every return.
export function takeRecipients() {
  const parked = new Map()
  let comparison, current
  return (takes, target, keeper, quote, switched, revised) => {
    const next = inComparison(target, takes) ? takes.active() : undefined
    if (switched || comparison !== takes) {
      parked.clear()
      current = switched ? next : undefined
      comparison = takes
      if (switched || !takes) return
      parked.set(takeNames[0], { keeper, quote })
    }
    if (revised) for (const item of parked.values()) item.quote = undefined
    if (next === current) return
    parked.set(current, { keeper, quote: revised || !current ? undefined : quote })
    current = next
    // A new take has no addressee, even if the previous take did.
    const choice = parked.get(next) ?? { keeper: '' }
    parked.delete(next)
    return choice
  }
}

function passageStore() {
  const current = new Map(), away = new Map()
  let comparison, name
  function show(takes) {
    if (comparison !== takes) {
      away.clear()
      comparison = takes
      name = takeNames[0]
    }
    if (!takes || takes.active() === name) return false
    const leaving = new Map()
    for (const [key, item] of current) {
      if (!inComparison(item.target, takes)) continue
      leaving.set(key, item)
      current.delete(key)
    }
    away.set(name, leaving)
    name = takes.active()
    for (const [key, item] of away.get(name) ?? []) current.set(key, item)
    away.delete(name)
    return true
  }
  return { current, show, pages: () => [current, ...away.values()], clear() { current.clear(); away.clear() } }
}

// A conversation belongs to one saved passage and one invited Keeper.
// Changing passage detaches the listener. Returning can reconnect the same
// operation, even if the first response disappeared before its acceptance.
export function sectionConversation({ arrangements, access, revision, active }, changed) {
  const threads = passageStore()
  let selected, scope, key, rows = [], history = [], listening
  function disconnect() {
    if (!listening) return
    const { controller, row } = listening
    listening = null
    controller.abort()
    row.state = 'interrupted'
    row.message = '답변 수신을 멈췄습니다. Keeper는 계속 답할 수 있습니다.'
  }
  function select(target, keeper, selectionKey, saved = target, takes) {
    // Different written beats or staves can have identical playback ticks.
    // Their identity stays in this window and never enters the read request.
    const nextKey = target && keeper ? JSON.stringify([passageKey(target, selectionKey), keeper]) : null
    const changedSong = saved?.project_id !== scope?.project_id
    const revised = saved?.revision !== scope?.revision
    const changedTake = threads.show(takes) && inComparison(target, takes)
    if (key === nextKey && !changedSong && !revised && !changedTake) return
    disconnect()
    // Escape clears the passage, and a failed roster read can remove the
    // recipient. Neither changes the saved document in the current window.
    if (changedSong || revised && !takes) threads.clear()
    else if (revised) {
      // A save advances the project revision for all takes. Earlier
      // rows are for reading only, never for retry, quotation or edits.
      for (const page of threads.pages()) for (const [key, thread] of page) {
        if (!inComparison(thread.target, takes)) page.delete(key)
        else if (thread.rows.length) {
          thread.history = thread.history.concat(thread.rows)
          thread.rows = []
        }
      }
    }
    scope = saved
    key = nextKey
    selected = key && { target, keeper }
    const thread = threads.current.get(key)
    rows = thread?.rows ?? []
    history = thread?.history ?? []
  }
  function send(text, parent) {
    if (!selected || listening || !active() || !text.trim()) return
    if (parent && (parent.state !== 'answered' || !rows.includes(parent))) return
    const previous = parent && { question: parent.request.text, answer: parent.reply }
    const row = { request: { ...selected, requestId: 'music-question-' + crypto.randomUUID(), text: text.trim(),
      ...(previous && { previous }) } }
    rows.push(row)
    threads.current.set(key, { target: selected.target, rows, history })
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
  return { select, send, retry, disconnect, rows: () => rows, history: () => history, listening: () => listening?.row }
}

// Keep unsent questions across a save at the same addresses, separately
// per recipient. A version change still detaches any quoted answer.
// An unaddressed prompt may be given to the first Keeper the user picks.
export function questionDrafts() {
  const drafts = passageStore()
  let current
  return (target, keeper, text, selectionKey, project = target?.project_id, takes) => {
    const passage = passageKey(target, selectionKey)
    const key = passage && JSON.stringify([passage, keeper])
    if (current?.project !== project) drafts.clear()
    else if (current?.key === key && current?.takes === takes && current?.name === takes?.active()) return text
    else if (current?.key && text) drafts.current.set(current.key, { target: current.target, text })
    drafts.show(takes)
    current = { project, key, target, takes, name: takes?.active() }
    if (!key) return ''
    const unaddressed = JSON.stringify([passage, ''])
    const take = drafts.current.has(key) || !keeper ? key : unaddressed
    const draft = drafts.current.get(take)?.text ?? ''
    drafts.current.delete(take)
    return draft
  }
}
