import { append, attr, children, field, gpPlace, one, textOf } from './gp-tree.mjs'
import { anotherBar } from './gp-rhythm.mjs'
import { applyTrackPlan, trackPlan } from './gp-track-order.mjs'
import { midiConnections, trackName } from './gp-track.mjs'
import { drumChannel } from './harmony.mjs'
import { copyStrip } from './gp-mix-edit.mjs'

// GP8 exposes four MIDI ports. Preserve a separate effects channel where
// the source has one. A drum kit always uses channel 10 on its own port.
const ports = [1, 2, 3, 4]
const melodic = Array.from({ length: 16 }, (_, i) => i).filter(i => i !== drumChannel)

function routeFor(score, source) {
  const info = source.playbackInfo
  const drums = source.staves.some(s => s.isPercussion)
  const pair = !drums && info.primaryChannel !== info.secondaryChannel
  const preferred = ports.includes(info.port) ? [info.port, ...ports.filter(p => p !== info.port)] : ports
  for (const port of preferred) {
    const used = new Set()
    for (const track of score.tracks) {
      const link = track.playbackInfo
      if (link.port !== port) continue
      used.add(link.primaryChannel)
      used.add(link.secondaryChannel)
      if (track.staves.some(s => s.isPercussion)) used.add(drumChannel)
    }
    const free = (drums ? [drumChannel] : melodic).filter(n => !used.has(n))
    if (free.length >= (pair ? 2 : 1))
      return { port, primaryChannel: free[0], secondaryChannel: pair ? free[1] : free[0] }
  }
  throw new Error('기존 트랙과 겹치지 않는 MIDI 채널이 없습니다.')
}

function clearPerformance(part) {
  one(part, 'Lyrics')?.remove()
  for (const event of children(one(part, 'Automations'), 'Automation')) {
    if (textOf(event, 'Type') === 'Sound' && Number(textOf(event, 'Bar')) === 0
      && Number(textOf(event, 'Position')) === 0) continue
    event.remove()
  }
}

// A new instrument and a copy both need a new track identity and a route
// that cannot change the sound of an existing part.
export function createPart(tree, score, source, part, name, empty) {
  const title = trackName(name)
  const route = routeFor(score, source)
  const copy = tree.create('Tracks', part)
  field(copy, 'Name', title)
  field(copy, 'ShortName', '')
  const connections = midiConnections(copy)
  if (!connections.length) connections.push(append(copy, 'MidiConnection'))
  for (const connection of connections) {
    field(connection, 'Port', route.port)
    field(connection, 'PrimaryChannel', route.primaryChannel)
    field(connection, 'SecondaryChannel', route.secondaryChannel)
  }
  if (empty) clearPerformance(copy)
  return { id: attr(copy, 'id'), source, name: title, route, empty }
}

export function copyTrack(pos, { name, empty }) {
  return (tree, score, views) => {
    const plan = trackPlan(tree, score)
    const { part, staff } = gpPlace(tree, score, pos)
    const original = plan[pos.track]
    if (!original || typeof empty !== 'boolean') throw new Error('복제할 트랙을 확인하세요.')
    const entry = createPart(tree, score, staff.track, part, name, empty)
    if (!empty) copyStrip(tree, original.id, entry.id)
    plan.push({ ...entry, view: original.view, bars: ids => original.bars(ids).map(id => anotherBar(tree, id, empty)) })
    return applyTrackPlan(tree, score, views, plan)
  }
}
