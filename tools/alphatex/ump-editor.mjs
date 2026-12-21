import { isDeepStrictEqual } from 'node:util'
import { captureRange, captureHostAtSeconds, captureSecondsAtHost, captureSecondsToTicks, captureBeatsToTicks, captureHostAtBeats } from './capture-time.mjs'
import { practiceRange } from './practice-source.mjs'
import { binary } from './exact-time.mjs'
import { scaleTicks } from './tick-units.mjs'
import {
  absoluteUmpPitch, umpAssetSha256, isEmptyUmpOverlay, makeUmpClockWord, umpClockMax, umpSourceView,
  editUmpNotes, editUmpExpressions, editUmpClocks, editUmpTimes, editUmpNoteTime,
  insertUmpEvents, removeUmpEvents, stripUmpClocks, umpVoiceForNote, editUmpVoiceTimes, removeUmpVoice, revoiceUmpNotes, umpOnsetHarmony,
} from './ump-source.mjs'

const TIME_COMMAND_MODE = Object.freeze(Object.assign(Object.create(null), {
  'shift-events-ticks': 'ticks',
  'shift-events-seconds': 'seconds',
  'shift-events-beats': 'beats',
  'voice-shift-ticks': 'ticks',
  'voice-shift-seconds': 'seconds',
  'voice-shift-beats': 'beats',
  'voice-at-ticks': 'ticks',
  'voice-at-seconds': 'seconds',
  'voice-at-beats': 'beats',
  'voice-duration-ticks': 'ticks',
  'voice-duration-seconds': 'seconds',
  'voice-duration-beats': 'beats',
  'insert-ump': 'ticks',
  'insert-ump-seconds': 'seconds',
  'insert-ump-beats': 'beats',
  'insert-note-ticks': 'ticks',
  'insert-note-seconds': 'seconds',
  'insert-note-beats': 'beats',
  'insert-expression-ticks': 'ticks',
  'insert-expression-seconds': 'seconds',
  'insert-expression-beats': 'beats',
}))

function parseUInt(text, max, name) {
  if (!Number.isSafeInteger(max) || typeof text !== 'string' || !/^(0|[1-9][0-9]*)$/.test(text)) {
    throw new Error(`Invalid ${name}`)
  }
  const value = Number(text)
  if (!Number.isSafeInteger(value) || value < 0 || value > max) throw new Error(`Invalid ${name}`)
  return value
}
function parseWord(text) {
  if (typeof text !== 'string') throw new Error('Invalid UMP word')
  if (/^0[xX][0-9a-fA-F]+$/.test(text)) {
    const value = BigInt(text)
    if (value > 0xffffffffn) throw new Error('UMP word exceeds UInt32')
    return Number(value)
  }
  return parseUInt(text, 0xffffffff, 'UMP word')
}
function parseSignedTicks(text) {
  if (typeof text !== 'string' || !/^(0|-?[1-9][0-9]*)$/.test(text)) throw new Error('Use an exact signed host-tick offset')
  return BigInt(text)
}
function parseUnsignedTicks(text) {
  if (typeof text !== 'string' || !/^(0|[1-9][0-9]*)$/.test(text)) throw new Error('Use exact unsigned UInt64 host ticks')
  const value = BigInt(text)
  if (value > 0xffffffffffffffffn) throw new Error('Host tick exceeds UInt64')
  return value
}
function parseOneBased(text, name) {
  const value = parseUInt(text, 16, name)
  if (value < 1) throw new Error(`${name} uses 1–16`)
  return value - 1
}
function noteMessageWords(group, channel, index, pitch, velocity) {
  const attr = pitch === index * 512 ? 0 : 3
  const word0 = ((0x40900000 | (group << 24) | (channel << 16) | (index << 8) | attr) >>> 0)
  const word1 = (((velocity << 16) | (attr === 3 ? pitch : 0)) >>> 0)
  return [word0, word1]
}
function noteOffWords(group, channel, index, velocity = 0) {
  return [((0x40800000 | (group << 24) | (channel << 16) | (index << 8)) >>> 0), ((velocity << 16) >>> 0)]
}
function expressionWords(group, channel, index, kind, args) {
  const base = (0x40000000 | (group << 24) | (channel << 16) | (index << 8)) >>> 0
  if (kind === 'rpn' || kind === 'nrpn') {
    const controller = parseUInt(args[0], 127, 'controller')
    const value = parseUInt(args[1], 0xffffffff, 'expression value')
    return { words: [((base | ((kind === 'rpn' ? 0 : 1) << 20) | controller) >>> 0), value], timeArg: args[2] }
  }
  if (kind === 'pitch-bend' || kind === 'poly-pressure') {
    const value = parseUInt(args[0], 0xffffffff, 'expression value')
    return { words: [((base | ((kind === 'pitch-bend' ? 6 : 10) << 20)) >>> 0), value], timeArg: args[1] }
  }
  throw new Error('Choose expression kind rpn, nrpn, pitch-bend or poly-pressure')
}

export function newUmpEditor(asset, packets, { tempo } = {}) {
  if (tempo !== undefined) binary(tempo)
  const { notes, expressions, clocks, events } = umpSourceView(packets, asset.ump, umpAssetSha256(asset))
  if (!events.length) throw new Error('Captured source has no UMP events to edit')
  const selection = notes.length ? { kind: 'note', id: notes[0].id }
    : expressions.length ? { kind: 'expression', id: expressions[0].id }
      : clocks.length ? { kind: 'clock', id: clocks[0].id }
        : { kind: 'event', id: events[0].id }
  return { asset, packets, tempo, notes, expressions, clocks, events, selection, eventSelection: [], undo: [], redo: [] }
}
export const umpEditorRows = editor => {
  switch (editor.selection.kind) {
    case 'note': return editor.notes
    case 'expression': return editor.expressions
    case 'clock': return editor.clocks
    default: return editor.events
  }
}
function adopt(editor, asset, history = {}) {
  const view = umpSourceView(editor.packets, asset.ump, umpAssetSha256(asset))
  const rows = umpEditorRows({ ...editor, ...view })
  let selection = editor.selection
  if (!rows.some(row => row.id === selection.id)) {
    if (rows.length) selection = { kind: selection.kind, id: rows[0].id }
    else if (view.notes.length) selection = { kind: 'note', id: view.notes[0].id }
    else if (view.expressions.length) selection = { kind: 'expression', id: view.expressions[0].id }
    else if (view.clocks.length) selection = { kind: 'clock', id: view.clocks[0].id }
    else selection = { kind: 'event', id: view.events[0].id }
  }
  const available = new Set(view.events.map(event => event.id))
  const eventSelection = editor.eventSelection.filter(id => available.has(id))
  return { ...editor, ...history, asset, ...view, selection, eventSelection }
}
function change(editor, ump, selectionOverride) {
  const asset = { ...editor.asset, ump }
  if (isEmptyUmpOverlay(ump)) delete asset.ump
  if (isDeepStrictEqual(asset, editor.asset)) return editor
  const next = adopt(editor, asset, { undo: [...editor.undo, editor.asset], redo: [] })
  return selectionOverride ? { ...next, ...selectionOverride } : next
}
export function umpEditorAction(editor, action) {
  if (['select', 'select-expression', 'select-clock', 'select-event'].includes(action.kind)) {
    const kind = action.kind === 'select' ? 'note'
      : action.kind === 'select-expression' ? 'expression'
        : action.kind === 'select-clock' ? 'clock' : 'event'
    const rows = umpEditorRows({ ...editor, selection: { kind } })
    if (!rows.some(row => row.id === action.id)) throw new Error(`Unknown native MIDI2 ${kind} identity`)
    return { ...editor, selection: { kind, id: action.id } }
  }
  if (action.kind === 'view') {
    if (!['note', 'expression', 'clock', 'event'].includes(action.view)) throw new Error('Unknown UMP view')
    const rows = umpEditorRows({ ...editor, selection: { kind: action.view } })
    if (!rows.length) throw new Error(`Captured source has no native MIDI2 ${action.view} events`)
    return { ...editor, selection: editor.selection.kind === action.view ? editor.selection : { kind: action.view, id: rows[0].id } }
  }
  if (action.kind === 'move') {
    const rows = umpEditorRows(editor)
    const index = rows.findIndex(row => row.id === editor.selection.id)
    return { ...editor, selection: { ...editor.selection, id: rows[Math.max(0, Math.min(rows.length - 1, index + action.direction))].id } }
  }
  if (['undo', 'redo'].includes(action.kind)) {
    const from = editor[action.kind], other = action.kind === 'undo' ? 'redo' : 'undo'
    return from.length ? adopt(editor, from.at(-1), { [action.kind]: from.slice(0, -1), [other]: [...editor[other], editor.asset] }) : editor
  }
  throw new Error('Unknown UMP editor action')
}

export function umpEditorCommand(editor, line) {
  const [command, ...args] = line.trim().split(/\s+/)
  const count = (min, max = min) => { if (args.length < min || args.length > max) throw new Error(`Wrong arguments for ${command}; use :help`) }
  const hash = umpAssetSha256(editor.asset), current = editor.asset.ump
  const selected = kind => {
    if (editor.selection.kind !== kind) throw new Error(`Select the native MIDI2 ${kind} view first`)
    return editor.selection.id
  }
  const group = () => {
    if (!editor.eventSelection.length) throw new Error('Select active events with :select-events ID... first')
    const ids = new Set(editor.eventSelection), events = editor.events.filter(event => ids.has(event.id))
    if (events.length !== ids.size) throw new Error('The native event selection is stale')
    return events
  }
  const timeGroup = transform => change(editor, editUmpTimes(editor.packets, current, hash,
    group().map(event => ({ kind: 'time', id: event.id, hostTime: String(transform(BigInt(event.hostTime))) }))))
  const voiceOf = (id = selected('note')) => umpVoiceForNote(editor.packets, current, hash, id)
  const setClock = expectedKind => {
    count(1)
    const id = selected('clock')
    const target = editor.clocks.find(row => row.id === id)
    if (expectedKind && target.kind !== expectedKind) throw new Error(`Selected clock utility is ${target.kind}, not ${expectedKind}`)
    return { editor: change(editor, editUmpClocks(editor.packets, current, hash, [{ kind: 'clock', id, value: parseUInt(args[0], target.max, `${target.kind} value`) }])) }
  }
  const timeArgToHost = (mode, text) => mode === 'ticks' ? String(parseUnsignedTicks(text))
    : mode === 'seconds' ? captureHostAtSeconds(editor.asset, text)
      : captureHostAtBeats(editor.asset, text, editor.tempo)
  const deltaArgToTicks = (mode, text) => mode === 'ticks' ? parseSignedTicks(text)
    : mode === 'seconds' ? captureSecondsToTicks(editor.asset, text)
      : captureBeatsToTicks(editor.asset, text, editor.tempo)
  const durationArgToTicks = (mode, text) => {
    const ticks = mode === 'ticks' ? parseUnsignedTicks(text) : deltaArgToTicks(mode, text)
    if (ticks <= 0n) throw new Error('Duration must round to at least one positive host tick')
    return ticks
  }
  const requireInsertSource = source => {
    const allowed = editor.asset.kind === 'practice' || editor.asset.metadata?.input?.source?.id
      ? new Set([editor.asset.metadata.input.source.id])
      : Array.isArray(editor.asset.manifest?.midiSources)
        ? new Set(editor.asset.manifest.midiSources.map(item => item.id))
        : null
    if (allowed !== null && !allowed.has(source)) {
      throw new Error('Inserted UMP message must use one of this source’s recorded MIDI source IDs')
    }
    return source
  }

  switch (command) {
    case 'select-events': {
      count(1, Number.MAX_SAFE_INTEGER)
      const ids = new Set(args), available = new Set(editor.events.map(event => event.id))
      if (ids.size !== args.length || args.some(id => !available.has(id))) throw new Error('Select distinct active UMP event identities')
      return { editor: { ...editor, eventSelection: [...args] } }
    }
    case 'deselect-events': count(0); return { editor: { ...editor, eventSelection: [] } }
    case 'reset-event-times': count(0); return { editor: change(editor, editUmpTimes(editor.packets, current, hash,
      group().map(event => ({ kind: 'reset', id: event.id })))) }
    case 'shift-events-ticks': case 'shift-events-seconds': case 'shift-events-beats': {
      count(1)
      const offset = deltaArgToTicks(TIME_COMMAND_MODE[command], args[0])
      return { editor: timeGroup(tick => tick + offset) }
    }
    case 'stretch-events': {
      count(1, 2)
      const anchor = args[1] === undefined ? group().reduce((min, event) => BigInt(event.hostTime) < min ? BigInt(event.hostTime) : min,
        BigInt(group()[0].hostTime)) : BigInt(captureHostAtBeats(editor.asset, args[1], editor.tempo))
      return { editor: timeGroup(tick => anchor + scaleTicks(tick - anchor, args[0])) }
    }
    case 'select-voice': {
      count(0, 1)
      const voice = voiceOf(args[0] ?? selected('note'))
      return {
        editor: { ...editor, selection: { kind: 'note', id: voice.on.id }, eventSelection: [...voice.memberIds] },
        voice,
      }
    }
    case 'voice-shift-ticks': case 'voice-shift-seconds': case 'voice-shift-beats': {
      count(1)
      const voice = voiceOf()
      const offset = deltaArgToTicks(TIME_COMMAND_MODE[command], args[0])
      const memberSet = new Set(voice.memberIds)
      const changes = editor.events.filter(event => memberSet.has(event.id)).map(event => ({
        kind: 'time', id: event.id, hostTime: String(BigInt(event.hostTime) + offset),
      }))
      return { editor: change(editor, editUmpVoiceTimes(editor.packets, current, hash, voice, changes)), voice }
    }
    case 'voice-at-ticks': case 'voice-at-seconds': case 'voice-at-beats': {
      count(1)
      const voice = voiceOf()
      const target = BigInt(timeArgToHost(TIME_COMMAND_MODE[command], args[0]))
      const offset = target - BigInt(voice.startHostTime)
      const memberSet = new Set(voice.memberIds)
      const changes = editor.events.filter(event => memberSet.has(event.id)).map(event => ({
        kind: 'time', id: event.id, hostTime: String(BigInt(event.hostTime) + offset),
      }))
      return { editor: change(editor, editUmpVoiceTimes(editor.packets, current, hash, voice, changes)), voice }
    }
    case 'voice-duration-ticks': case 'voice-duration-seconds': case 'voice-duration-beats': {
      count(1)
      const voice = voiceOf()
      const duration = durationArgToTicks(TIME_COMMAND_MODE[command], args[0])
      const start = BigInt(voice.startHostTime), newEnd = start + duration, oldEnd = BigInt(voice.endHostTime)
      const changes = [{ kind: 'time', id: voice.off.id, hostTime: String(newEnd) }]
      for (const follower of voice.postRelease) {
        changes.push({ kind: 'time', id: follower.id, hostTime: String(newEnd) })
      }
      for (const follower of voice.mid) {
        if (follower.hostTime === voice.endHostTime && oldEnd !== start) {
          changes.push({ kind: 'time', id: follower.id, hostTime: String(newEnd) })
        } else if (BigInt(follower.hostTime) > newEnd) {
          throw new Error('New voice duration would precede an existing per-note controller message')
        }
      }
      return { editor: change(editor, editUmpVoiceTimes(editor.packets, current, hash, voice, changes)), voice }
    }
    case 'voice-stretch': {
      count(1)
      const voice = voiceOf(), anchor = BigInt(voice.startHostTime), memberSet = new Set(voice.memberIds)
      const changes = editor.events.filter(event => memberSet.has(event.id)).map(event => ({
        kind: 'time', id: event.id, hostTime: String(anchor + scaleTicks(BigInt(event.hostTime) - anchor, args[0])),
      }))
      return { editor: change(editor, editUmpVoiceTimes(editor.packets, current, hash, voice, changes)), voice }
    }
    case 'remove-voice': {
      count(0, 1)
      const voice = voiceOf(args[0] ?? selected('note'))
      return { editor: change(editor, removeUmpVoice(editor.packets, current, hash, voice)), voice }
    }
    case 'remove-event': {
      count(0, Number.MAX_SAFE_INTEGER)
      const ids = args.length ? args : editor.eventSelection.length ? editor.eventSelection : [editor.selection.id]
      return { editor: change(editor, removeUmpEvents(editor.packets, current, hash, ids)) }
    }
    case 'insert-ump': case 'insert-ump-seconds': case 'insert-ump-beats': {
      count(3, 6)
      const mode = TIME_COMMAND_MODE[command]
      const source = requireInsertSource(args[0]), hostTime = timeArgToHost(mode, args[1]), words = args.slice(2).map(parseWord)
      const { ump, ids } = insertUmpEvents(editor.packets, current, hash, [{ hostTime, source, words }])
      return { editor: change(editor, ump, { selection: { kind: 'event', id: ids[0] } }), inserted: ids }
    }
    case 'insert-note-ticks': case 'insert-note-seconds': case 'insert-note-beats': {
      count(8)
      const mode = TIME_COMMAND_MODE[command]
      const source = requireInsertSource(args[0]), groupIndex = parseOneBased(args[1], 'group'), channelIndex = parseOneBased(args[2], 'channel')
      const index = parseUInt(args[3], 127, 'note index'), pitch = absoluteUmpPitch(args[4])
      const velocity = parseUInt(args[5], 65535, 'velocity')
      const start = BigInt(timeArgToHost(mode, args[6])), duration = durationArgToTicks(mode, args[7])
      const { ump, ids } = insertUmpEvents(editor.packets, current, hash, [
        { hostTime: String(start), source, words: noteMessageWords(groupIndex, channelIndex, index, pitch, velocity) },
        { hostTime: String(start + duration), source, words: noteOffWords(groupIndex, channelIndex, index, 0) },
      ])
      return { editor: change(editor, ump, { selection: { kind: 'note', id: ids[0] } }), inserted: ids }
    }
    case 'insert-expression-ticks': case 'insert-expression-seconds': case 'insert-expression-beats': {
      count(7, 8)
      const mode = TIME_COMMAND_MODE[command]
      const source = requireInsertSource(args[0]), groupIndex = parseOneBased(args[1], 'group'), channelIndex = parseOneBased(args[2], 'channel')
      const index = parseUInt(args[3], 127, 'note index'), kind = args[4]
      const expectedArgs = (kind === 'rpn' || kind === 'nrpn') ? 8 : 7
      if (args.length !== expectedArgs) throw new Error(`Wrong arguments for ${command} ${kind}; use :help`)
      const { words, timeArg } = expressionWords(groupIndex, channelIndex, index, kind, args.slice(5))
      const { ump, ids } = insertUmpEvents(editor.packets, current, hash, [{ hostTime: timeArgToHost(mode, timeArg), source, words }])
      return { editor: change(editor, ump, { selection: { kind: 'expression', id: ids[0] } }), inserted: ids }
    }
    case 'select': count(1); return { editor: umpEditorAction(editor, { kind: 'select', id: args[0] }) }
    case 'select-expression': count(1); return { editor: umpEditorAction(editor, { kind: 'select-expression', id: args[0] }) }
    case 'select-clock': count(1); return { editor: umpEditorAction(editor, { kind: 'select-clock', id: args[0] }) }
    case 'select-event': count(1); return { editor: umpEditorAction(editor, { kind: 'select-event', id: args[0] }) }
    case 'notes': case 'expressions': case 'clocks': case 'events':
      count(0)
      return { editor: umpEditorAction(editor, { kind: 'view', view: command === 'notes' ? 'note' : command === 'expressions' ? 'expression' : command === 'clocks' ? 'clock' : 'event' }) }
    case 'scope': {
      count(3)
      const groupNum = Number(args[1]), channelNum = Number(args[2])
      if (![groupNum, channelNum].every(value => Number.isSafeInteger(value) && value >= 1 && value <= 16)) throw new Error('Groups and channels use 1–16')
      const rows = umpEditorRows(editor)
      const row = rows.find(row => row.source === args[0] && row.group === groupNum - 1 && row.channel === channelNum - 1)
      if (!row) throw new Error(`Scope has no native MIDI2 ${editor.selection.kind} events`)
      return { editor: { ...editor, selection: { ...editor.selection, id: row.id } } }
    }
    case 'pitch-absolute': case 'velocity': {
      count(1)
      const field = command === 'pitch-absolute' ? 'pitch' : 'velocity'
      const value = field === 'pitch' ? absoluteUmpPitch(args[0]) : Number(args[0])
      return { editor: change(editor, editUmpNotes(editor.packets, current, hash, [{ kind: 'note', id: selected('note'), [field]: value }])) }
    }
    case 'value32': {
      count(1)
      if (!/^(0|[1-9][0-9]*)$/.test(args[0])) throw new Error('Use an unsigned decimal MIDI2 data word from 0 through 4294967295')
      return { editor: change(editor, editUmpExpressions(editor.packets, current, hash, [{ kind: 'expression', id: selected('expression'), value: Number(args[0]) }])) }
    }
    case 'clock-value': return setClock(null)
    case 'jr-clock': case 'jr-timestamp': case 'dctpq': case 'delta-clock': return setClock(command)
    case 'reset-clock': count(0); return { editor: change(editor, editUmpClocks(editor.packets, current, hash, [{ kind: 'reset', id: selected('clock') }])) }
    case 'insert-clock': {
      count(4)
      const kind = args[0], source = requireInsertSource(args[1]), hostTime = String(parseUnsignedTicks(args[2]))
      const value = parseUInt(args[3], umpClockMax(kind), `${kind} value`)
      const words = makeUmpClockWord(kind, value)
      const { ump, ids } = insertUmpEvents(editor.packets, current, hash, [{ hostTime, source, words }])
      return { editor: change(editor, ump, { selection: { kind: 'clock', id: ids[0] } }), inserted: ids }
    }
    case 'strip-clocks': {
      count(0, 1)
      return { editor: change(editor, stripUmpClocks(editor.packets, current, hash, args[0])) }
    }
    case 'reset-expression': count(0); return { editor: change(editor, editUmpExpressions(editor.packets, current, hash, [{ kind: 'reset', id: selected('expression') }])) }
    case 'reset-note': count(0); return { editor: change(editor, editUmpNotes(editor.packets, current, hash, [{ kind: 'reset', id: selected('note') }])) }
    case 'time': count(1); return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'time', id: editor.selection.id, hostTime: args[0] }])) }
    case 'at-seconds': count(1); return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'time', id: editor.selection.id, hostTime: captureHostAtSeconds(editor.asset, args[0]) }])) }
    case 'at-beats': count(1); return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'time', id: editor.selection.id, hostTime: captureHostAtBeats(editor.asset, args[0], editor.tempo) }])) }
    case 'shift-beats': {
      count(1)
      const event = editor.events.find(event => event.id === editor.selection.id)
      return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'time', id: event.id,
        hostTime: String(BigInt(event.hostTime) + captureBeatsToTicks(editor.asset, args[0], editor.tempo)) }])) }
    }
    case 'shift-seconds': {
      count(1)
      const event = editor.events.find(event => event.id === editor.selection.id)
      return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'time', id: event.id,
        hostTime: String(BigInt(event.hostTime) + captureSecondsToTicks(editor.asset, args[0])) }])) }
    }
    case 'shift-time': {
      count(1)
      const offset = parseSignedTicks(args[0])
      const event = editor.events.find(event => event.id === editor.selection.id)
      return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'time', id: event.id, hostTime: String(BigInt(event.hostTime) + offset) }])) }
    }
    case 'reset-time': count(0); return { editor: change(editor, editUmpTimes(editor.packets, current, hash, [{ kind: 'reset', id: editor.selection.id }])) }
    case 'note-time': count(3); return { editor: change(editor, editUmpNoteTime(editor.packets, current, hash, selected('note'), args[0], args[1], args[2])) }
    case 'note-seconds': count(3); return { editor: change(editor, editUmpNoteTime(editor.packets, current, hash, selected('note'), args[0],
      captureHostAtSeconds(editor.asset, args[1]), captureHostAtSeconds(editor.asset, args[2]))) }
    case 'note-beats': count(3); return { editor: change(editor, editUmpNoteTime(editor.packets, current, hash, selected('note'), args[0],
      captureHostAtBeats(editor.asset, args[1], editor.tempo), captureHostAtBeats(editor.asset, args[2], editor.tempo))) }
    case 'duration-beats': {
      count(2)
      const ticks = captureBeatsToTicks(editor.asset, args[1], editor.tempo), on = editor.notes.find(note => note.id === selected('note'))
      if (ticks <= 0n) throw new Error('Duration must round to at least one positive host tick')
      return { editor: change(editor, editUmpNoteTime(editor.packets, current, hash, on.id, args[0], on.hostTime, String(BigInt(on.hostTime) + ticks))) }
    }
    case 'duration-seconds': {
      count(2)
      const ticks = captureSecondsToTicks(editor.asset, args[1]), on = editor.notes.find(note => note.id === selected('note'))
      if (ticks <= 0n) throw new Error('Duration must round to at least one positive host tick')
      return { editor: change(editor, editUmpNoteTime(editor.packets, current, hash, on.id, args[0], on.hostTime, String(BigInt(on.hostTime) + ticks))) }
    }
    case 'clock': {
      count(0)
      const event = editor.events.find(event => event.id === editor.selection.id)
      const sourceOrigin = editor.asset.kind === 'practice'
        ? practiceRange({ ...editor.asset, ump: undefined }).origin
        : captureRange({ ...editor.asset, ump: undefined }).origin
      return { editor, clock: { sourceOrigin,
        hostTime: event.hostTime, originalHostTime: event.originalHostTime, seconds: captureSecondsAtHost(editor.asset, event.hostTime) } }
    }
    case 'duration-ticks': {
      count(2)
      if (!/^[1-9][0-9]*$/.test(args[1])) throw new Error('Use a positive exact host-tick duration')
      const on = editor.notes.find(note => note.id === selected('note'))
      return { editor: change(editor, editUmpNoteTime(editor.packets, current, hash, on.id, args[0], on.hostTime, String(BigInt(on.hostTime) + BigInt(args[1])))) }
    }
    case 'revoice': {
      count(2, 4)
      return { editor: change(editor, revoiceUmpNotes(editor.packets, current, hash, selected('note'), args[0], {
        mode: args[1], octave: args[2] === undefined ? 4 : Number(args[2]), inversion: args[3] === undefined ? 0 : Number(args[3]) })) }
    }
    case 'harmony': count(0); return { editor, harmony: umpOnsetHarmony(editor.notes, selected('note')) }
    case 'undo': case 'redo': count(0); return { editor: umpEditorAction(editor, { kind: command }) }
    case 'play': case 'help': count(0); return { editor, effect: { kind: command } }
    case 'export': count(1, Number.MAX_SAFE_INTEGER); return { editor, effect: { kind: command, path: line.trim().slice(command.length).trimStart() } }
    default: throw new Error(`Unknown UMP command: ${command}; use :help`)
  }
}
