import { carries, move, point } from './gp-continuity.mjs'
import { soundId } from './gp-track.mjs'
import { child, children, field, one, textOf, words } from './gp-tree.mjs'

// Keep one lane per GP owner, including a slot for tracks without changes.
// Adding a first pedal change after copying must not shift the other tracks.
function lanes(tree) {
  const owners = [one(tree.root, 'MasterTrack'), ...tree.order.map(id => tree.row('Tracks', id))]
  const groups = owners.map(owner => ({ owner, node: one(owner, 'Automations') }))
  const known = new Set(groups.map(group => group.node))
  for (const node of tree.doc.getElementsByTagName('Automations'))
    if (!known.has(node)) groups.push({ owner: node.parentElement, node })
  for (const group of groups) {
    const points = children(group.node, 'Automation').map(point).filter(Boolean)
    group.tail = points.filter(e => e.index >= tree.masters.length)
    group.events = points.filter(e => e.index >= 0 && e.index < tree.masters.length)
      .sort((a, b) => a.index - b.index || a.position - b.position)
  }
  return groups
}

function slice(events, start, end) {
  const prior = new Map(), inside = []
  for (const event of events) {
    if (event.index >= end) break
    if (event.index >= start) inside.push(event)
    else if (carries.has(event.type)) prior.set(event.type, event)
  }
  return { prior, inside }
}

export function copyEvents(tree, start, end, doc, cut) {
  const clone = event => point(doc.importNode(event.node, true))
  return lanes(tree).map(({ events }) => {
    const { prior, inside } = slice(events, start, end)
    // A frame offset names a single instant in the original recording.
    if (cut && inside.some(e => e.type === 'SyncPoint'))
      throw new Error('반주 동기화점이 있는 구간은 ‘선택 구간 이동’을 사용하세요.')
    return {
      prior: new Map([...prior].map(([type, event]) => [type, clone(event)])),
      inside: inside.filter(e => e.type !== 'SyncPoint').map(clone),
    }
  })
}

const value = event => textOf(event?.node, 'Value')
const pedal = 'SustainPedal'

// The start of a file need not contain explicit settings. When that music
// now follows a change, return to its original defaults at the new seam.
function restoreDefaults(owner, tempo, active, prior, written) {
  function restore(type, initial) {
    if (prior.has(type) || written.has(type) || !active.has(type) || value(active.get(type)) === initial) return
    const doc = owner.ownerDocument, node = doc.createElement('Automation')
    field(node, 'Type', type)
    field(node, 'Linear', 'false')
    field(node, 'Bar', 0)
    field(node, 'Position', 0)
    field(node, 'Visible', 'false')
    if (type === 'Sound') child(node, 'Value').appendChild(doc.createCDATASection(initial))
    else field(node, 'Value', initial)
    prior.set(type, point(node))
  }
  if (owner.localName === 'MasterTrack') restore('Tempo', tempo + ' 2')
  if (owner.localName === 'Track') {
    const sound = one(one(owner, 'Sounds'), 'Sound')
    if (sound) restore('Sound', soundId(sound))
    if (words(value(active.get(pedal)))[1] === '1') restore(pedal, '0 3')
  }
}

// At each splice restore the state in force just before the incoming music.
// A change written at the new bar's first beat takes precedence. Keep the
// original node for moves so unknown fields and CDATA sound IDs travel too.
function planLane(lane, slot, spans, tempo) {
  const output = [], active = new Map()
  let offset = 0, sync = -1
  for (const { start, end, clip } of spans) {
    if (clip?.omit?.has(slot === 0 ? 'master' : 'track')) {
      offset += end - start
      continue
    }
    const { prior: previous, inside } = clip ? clip.events[slot] : slice(lane.events, start, end)
    const prior = new Map(previous)
    const written = new Set(inside.filter(e => e.index === start && e.position === 0).map(e => e.type))
    restoreDefaults(lane.owner, clip ? clip.tempo : tempo, active, prior, written)
    for (const [type, event] of prior) {
      if (written.has(type) || value(active.get(type)) === value(event)) continue
      if (type === pedal && !active.has(type) && words(value(event))[1] === '3') continue
      output.push({ event, index: offset, carry: true })
      active.set(type, event)
    }
    for (const event of inside) {
      if (event.type === 'SyncPoint') {
        if (sync > event.index) throw new Error('반주 동기화점의 순서가 바뀝니다. 이동할 구간을 확인하세요.')
        sync = event.index
      }
      output.push({ event, index: offset + event.index - start, copy: !!clip })
      if (carries.has(event.type)) active.set(event.type, event)
    }
    offset += end - start
  }
  return output
}

export function arrangeEvents(tree, spans, tempo) {
  const groups = lanes(tree)
  const delta = spans.reduce((n, span) => n + span.end - span.start, -tree.masters.length)
  if (spans.some(span => span.clip && span.clip.events.length !== groups.length))
    throw new Error('자동화가 속한 트랙이 바뀌었습니다. 다시 복사하세요.')
  for (const [slot, lane] of groups.entries()) {
    const output = planLane(lane, slot, spans, tempo)
    // Clone carried values before changing their original bar coordinates.
    const mapped = output.map(({ event, index, copy, carry }) => {
      const target = copy || carry ? point(tree.doc.importNode(event.node, true)) : event
      if (carry) field(target.node, 'Position', 0)
      return { target, index }
    })
    for (const event of lane.events) event.node.remove()
    for (const { target, index } of mapped) {
      move(target, index)
      const group = lane.node ?? child(lane.owner, 'Automations')
      group.appendChild(target.node)
    }
    for (const event of lane.tail) {
      move(event, event.index + delta)
      lane.node.appendChild(event.node)
    }
  }
}
