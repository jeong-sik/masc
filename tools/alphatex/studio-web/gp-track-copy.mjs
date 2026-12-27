import { append, attr, children, field, gpPlace, one, refs, textOf } from './gp-tree.mjs'
import { anotherBar } from './gp-rhythm.mjs'
import { appendTrackView } from './gp-track-views.mjs'
import { midiConnections, trackName } from './gp-track.mjs'
import { drumChannel } from './harmony.mjs'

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

function sameNotes(source, copy) {
  return source.voices.length === copy.voices.length && source.voices.every((voice, i) => {
    const other = copy.voices[i]
    return voice.beats.length === other.beats.length && voice.beats.every((beat, j) => {
      const target = other.beats[j]
      return beat.playbackDuration === target.playbackDuration && beat.notes.length === target.notes.length
        && beat.notes.every((note, k) => note.realValue === target.notes[k].realValue)
    })
  })
}

// Append without moving the existing track IDs, staff slots or automation
// addresses. The new bars and voices own their links to copy-on-write beats.
export function copyTrack(pos, { name, empty }) {
  return (tree, score, views) => {
    const { part, staff } = gpPlace(tree, score, pos)
    const source = staff.track, title = trackName(name)
    const count = score.tracks.length
    const route = routeFor(score, source)
    const slots = score.tracks.reduce((sum, item) => sum + item.staves.length, 0)
    const first = score.tracks.slice(0, pos.track).reduce((sum, item) => sum + item.staves.length, 0)
    if (typeof empty !== 'boolean' || tree.order.length !== count || new Set(tree.order).size !== count)
      throw new Error('복제할 트랙을 확인하세요.')
    appendTrackView(views, count, pos.track)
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
    tree.setLinks(one(tree.root, 'MasterTrack'), 'Tracks', [...tree.order, attr(copy, 'id')])
    for (const master of tree.masters) {
      const bars = refs(master, 'Bars')
      if (bars.length !== slots || bars.includes('-1')) throw new Error('마디마다 모든 보표가 있어야 트랙을 추가할 수 있습니다.')
      const added = bars.slice(first, first + source.staves.length).map(id => anotherBar(tree, id, empty))
      tree.setLinks(master, 'Bars', [...bars, ...added])
    }
    return reopened => {
      const track = reopened.score.tracks[count]
      const sound = { ...route, program: source.playbackInfo.program, bank: source.playbackInfo.bank, volume: source.playbackInfo.volume,
        balance: source.playbackInfo.balance, isMute: source.playbackInfo.isMute, isSolo: source.playbackInfo.isSolo }
      if (reopened.score.tracks.length !== count + 1 || track.name !== title
        || Object.entries(sound).some(([key, value]) => track.playbackInfo[key] !== value)
        || track.isVisibleOnMultiTrack !== source.isVisibleOnMultiTrack
        || track.staves.length !== source.staves.length)
        throw new Error('다시 연 트랙의 설정이 달라져 추가를 취소했습니다.')
      for (const [i, staff] of track.staves.entries()) {
        const original = source.staves[i]
        if (staff.bars.length !== tree.masters.length || staff.bars.length !== original.bars.length
          || staff.isPercussion !== original.isPercussion || staff.capo !== original.capo
          || staff.showStandardNotation !== original.showStandardNotation || staff.showTablature !== original.showTablature
          || staff.showSlash !== original.showSlash || staff.showNumbered !== original.showNumbered
          || staff.tuning.length !== original.tuning.length || staff.tuning.some((n, j) => n !== original.tuning[j])
          || staff.bars.some((bar, j) => empty ? !bar.isEmpty : !sameNotes(original.bars[j], bar)))
          throw new Error('다시 연 트랙의 보표나 음표가 달라져 추가를 취소했습니다.')
      }
    }
  }
}
