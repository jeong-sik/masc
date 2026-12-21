import { TerminalScreen } from './terminal-screen.mjs'
import { emitKeypressEvents } from 'node:readline'
import { isDeepStrictEqual } from 'node:util'
import { newUmpEditor, umpEditorRows, umpEditorAction, umpEditorCommand } from './ump-editor.mjs'
import { captureSecondsAtHost } from './capture-time.mjs'
import { fitLine } from './terminal-style.mjs'
import { StatusReader } from './status-reader.mjs'

const help = [
  ':scope SOURCE GROUP CHANNEL (1–16) selects its first event in the current view; :select PACKET:WORD selects an exact attack',
  ':pitch-absolute 60.5 sets exact MIDI-note units (1/512); :velocity 0–65535; :reset-note restores original fields',
  ':expressions / :notes / :clocks / :events switches views; :select-expression / :select-clock / :select-event selects by ID',
  ':value32 0–4294967295 edits its raw data word; :reset-expression restores its original value',
  ':select-voice [NOTE_ID] pairs one unambiguous MIDI2 attack, release and per-note controllers/bend/pressure/management',
  ':voice-shift-ticks / -seconds / -beats OFFSET moves the paired voice and its per-note followers atomically',
  ':voice-at-ticks / -seconds / -beats START repositions the paired voice; :voice-duration-ticks / -seconds / -beats LEN sets release',
  ':voice-stretch RATIO scales paired voice distances in BigInt; :remove-voice [NOTE_ID] removes the whole paired voice',
  ':remove-event [ID...] removes explicit, grouped or selected UMP messages without shifting original packet:word IDs',
  ':insert-ump[-seconds|-beats] SOURCE TIME WORD... inserts one complete native UMP message (decimal or 0x hex words)',
  ':insert-note-ticks|-seconds|-beats SOURCE GROUP CHANNEL INDEX PITCH VEL START DUR inserts paired NoteOn/NoteOff',
  ':insert-expression-ticks|-seconds|-beats SOURCE GROUP CHANNEL INDEX rpn|nrpn CTRL VALUE TIME (or pitch-bend|poly-pressure VALUE TIME)',
  ':clock-value V, :jr-clock V, :jr-timestamp V, :dctpq V, :delta-clock V edit Type-0 clock utilities; :reset-clock restores original',
  ':insert-clock KIND SOURCE HOST_TICKS VALUE inserts a clock utility; :strip-clocks [SOURCE] removes them to unlock host-time edits',
  ':events shows all active messages; :time HOST_TICKS edits the selected event',
  ':select-events ID... replaces an explicit event group; + marks its messages in every view; :deselect-events clears it',
  ':shift-events-ticks N / :shift-events-seconds S / :shift-events-beats B moves the whole group in one Undo',
  ':stretch-events RATIO [ANCHOR_BEATS] scales exact tick distances about the earliest selected event or explicit beat',
  ':reset-event-times restores only grouped timestamps; other timing/value edits and original WAV remain intact',
  ':note-time OFF_ID START_HOST END_HOST edits an explicitly chosen attack/release; :duration-ticks OFF_ID TICKS sets release',
  ':at-seconds S / :shift-seconds S / :note-seconds / :duration-seconds edit decimal seconds relative to fixed source zero',
  ':at-beats B / :shift-beats B / :note-beats / :duration-beats edit quarter notes at opening arrangement tempo',
  ':reset-time restores selected original time; :clock inspects exact current, original and source-zero host ticks',
  ':revoice Cmaj7 drop2 [OCTAVE [INVERSION]] changes the exact-onset group in this source/group/channel',
  ':harmony shows onset candidates; key indices do not resolve MTS/per-note tuning; fractional pitches stay fractional',
  ':play opens native audition for capture takes (practice variants play in the arrangement via Space)',
  ':export NEW_DIRECTORY writes edited/original UMP, provenance and original audio/context; no PPQ conversion',
]

// The arrangement lends its terminal. All file/device effects remain owned by
// callbacks which settle before this child returns or the parent adopts edits.
export async function viewUmpEditor({ asset, packets, tempo, signal, onPreview, onExport }) {
  if (!process.stdin.isTTY || !process.stdout.isTTY) throw new Error('UMP editor requires a terminal')
  if (signal?.aborted) return { changed: false, asset }
  let editor = newUmpEditor(asset, packets, { tempo }), prompt = null, status = 'Select a MIDI2 event; :help lists commands'
  let accepting = true, suspended = false, tail = Promise.resolve(), commit = true
  const close = new AbortController(), operationSignal = signal ? AbortSignal.any([signal, close.signal]) : close.signal
  let finish
  const done = new Promise(resolve => { finish = () => { accepting = false; close.abort(); resolve() } })
  const screen = new TerminalScreen(process.stdout)
  const helpReader = new StatusReader()
  function draw() {
    if (!accepting || suspended) return
    const reading = helpReader.render(process.stdout)
    if (reading !== null) { screen.present(reading); return }
    const screenRows = process.stdout.rows || 24
    const kind = editor.selection.kind
    const noteView = kind === 'note', eventView = kind === 'event', clockView = kind === 'clock', rows = umpEditorRows(editor)
    const selected = rows.findIndex(row => row.id === editor.selection.id), height = Math.max(1, screenRows - 6)
    const first = Math.max(0, selected - Math.floor(height / 2))
    const lines = [`Native UMP · ${asset.name} · ${editor.eventSelection.length} grouped events${tempo === undefined ? '' : ` · ${tempo} BPM`} · ${status}`,
      noteView ? 'Pitch edits override this attack with Pitch7.9; :select-voice / :voice-* follow paired per-note messages.'
        : clockView ? 'Type-0 JR/DCTPQ/delta-clock utilities own embedded timing; :strip-clocks unlocks host-time editing.'
          : eventView ? 'Original packet:word IDs survive inserts/removals/reordering; inserted IDs use ins-N.'
            : 'Expression values retain note addresses; authored time edits stay separate from recorded timestamps.',
      'Up/Down: select · Tab: cycle views · u/y: undo/redo · Space: audition · :command · q: return · Ctrl+C: discard']
    for (const row of rows.slice(first, first + height)) {
      const marker = `${row.id === editor.selection.id ? '>' : ' '}${editor.eventSelection.includes(row.id) ? '+' : ' '}`
      const time = `t:${captureSecondsAtHost(editor.asset, row.hostTime).toFixed(6)}s${row.inserted ? '+' : row.hostTime === row.originalHostTime ? '' : '*'}`
      const scope = clockView || row.type === 0 ? `${row.source}` : `${row.source} g${row.group + 1}/ch${row.channel + 1}`
      const body = noteView ? `index:${row.index} pitch:${row.pitch / 512} (${row.basis}) vel16:${row.velocity}`
        : clockView ? `${row.kind} value:${row.value} (0–${row.max})${row.valid ? '' : ' [invalid]'}`
          : eventView ? row.words.map(word => word.toString(16).padStart(8, '0')).join(' ')
            : `index:${row.index} ${row.kind}${row.controller === undefined ? '' : ` #${row.controller}`} value32:${row.value}`
      lines.push(`${marker} ${row.id} ${scope} ${time} ${body}`)
    }
    const frame = lines.slice(0, Math.max(0, screenRows - 1))
    if (prompt !== null) frame[screenRows - 1] = `:${prompt}`
    screen.present(frame.map(line => fitLine(line, process.stdout.columns || 80)))
  }
  function enqueue(action) {
    tail = tail.then(action).catch(error => { if (accepting) status = error.message }).finally(draw)
  }
  function cycleViewCommand() {
    const order = ['notes', 'expressions', 'clocks']
    const available = [
      editor.notes.length > 0,
      editor.expressions.length > 0,
      editor.clocks.length > 0,
    ]
    if (!available.some(Boolean)) return 'events'
    const currentIdx = { note: 0, expression: 1, clock: 2 }[editor.selection.kind] ?? -1
    for (let step = 1; step <= order.length; step++) {
      const next = (currentIdx + step) % order.length
      if (available[next]) return order[next]
    }
    return 'events'
  }
  async function command(line) {
    const result = umpEditorCommand(editor, line); editor = result.editor
    if (result.harmony) status = `${result.harmony.kind}: ${result.harmony.candidates.join(', ') || 'no 12-TET chord label'}`
    else if (result.clock) status = `host:${result.clock.hostTime} original:${result.clock.originalHostTime} zero:${result.clock.sourceOrigin}`
    else if (result.voice) status = `Voice ${result.voice.on.id}..${result.voice.off.id} (${result.voice.memberIds.length} msgs)`
    else if (result.inserted) status = `Inserted ${result.inserted.join(', ')}`
    else status = 'Edited'
    if (result.effect?.kind === 'help') helpReader.open('Native UMP commands', help.join('\n'))
    if (result.effect?.kind === 'play') {
      if (operationSignal.aborted) return
      await onPreview(editor.asset, operationSignal, async run => {
        operationSignal.throwIfAborted()
        suspended = true; process.stdin.off('keypress', keypress)
        try { await run() }
        finally { suspended = false; if (accepting) process.stdin.on('keypress', keypress) }
      })
    }
    if (result.effect?.kind === 'export' && !operationSignal.aborted) {
      await onExport(editor.asset, result.effect.path, operationSignal); status = `Exported ${result.effect.path}`
    }
  }
  function keypress(text, key = {}) {
    if (!accepting || suspended) return
    if (key.ctrl && key.name === 'c') { commit = false; finish(); return }
    if (helpReader.keypress(text, key, process.stdout)) { draw(); return }
    if (prompt !== null) {
      if (key.name === 'escape') prompt = null
      else if (key.name === 'return') { const line = prompt; prompt = null; enqueue(() => command(line)) }
      else if (key.name === 'backspace') prompt = [...prompt].slice(0, -1).join('')
      else if (text && !key.ctrl && !key.meta) prompt += text
      draw(); return
    }
    if (key.name === 'q' || key.name === 'escape') { finish(); return }
    if (text === ':') prompt = ''
    else if (key.name === 'tab') enqueue(() => command(cycleViewCommand()))
    else if (key.name === 'space') enqueue(() => command('play'))
    else if (['up', 'down'].includes(key.name)) enqueue(() => { editor = umpEditorAction(editor, { kind: 'move', direction: key.name === 'up' ? -1 : 1 }) })
    else if (['u', 'y'].includes(key.name)) enqueue(() => command(key.name === 'u' ? 'undo' : 'redo'))
    draw()
  }
  const aborted = () => { commit = false; finish() }
  const wasRaw = process.stdin.isRaw
  emitKeypressEvents(process.stdin); process.stdin.setRawMode(true); process.stdin.resume()
  process.stdin.on('keypress', keypress); process.stdout.on('resize', draw); signal?.addEventListener('abort', aborted, { once: true })
  if (signal?.aborted) aborted()
  try { draw(); await done; await tail }
  finally {
    signal?.removeEventListener('abort', aborted); process.stdin.off('keypress', keypress); process.stdout.off('resize', draw)
    process.stdin.setRawMode(Boolean(wasRaw))
  }
  return { asset: editor.asset, changed: commit && !signal?.aborted && !isDeepStrictEqual(asset, editor.asset) }
}
