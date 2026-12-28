import { emitKeypressEvents } from 'node:readline'
import { mkdtemp, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { tmpdir, homedir } from 'node:os'
import { randomUUID } from 'node:crypto'
import { lacksChannel, newPartSound, normalizeParts, validatePartRoutes } from './studio-performance.mjs'
import { studioCommand } from './studio-command.mjs'
import { saveStudioFromTui } from './studio-tui-commands.mjs'
import { projectClock, playStudio, studioWorker } from './studio-tui-playback.mjs'
import { StudioNoteAudition } from './studio-tui-audition.mjs'
import { rhythmTicks } from './studio-web/piano-roll.mjs'
import { editOverlaps, portAt, stepOccupancy, tieTarget } from './studio-web/note-edits.mjs'
import { StatusReader } from './status-reader.mjs'
import { TerminalScreen } from './terminal-screen.mjs'
import { studioViewport, pitchName, noteLength, musicTime, trackList, pianoRows, studioFrame } from './studio-tui-layout.mjs'
import { bold, accent, muted as mutedInk, green, magenta, attention, playheadInk } from './terminal-style.mjs'
import { transmit, retire, place } from './terminal.mjs'
import { barSpan, meterSegments } from './meter-bars.mjs'

const targetPath = value => value.startsWith('~/') ? join(homedir(), value.slice(2)) : resolve(value)
// What the song plays a track with: the instrument set for it, or the file's.
const programOf = track => track.sound?.program ?? track.program
const noteValues = ['1/1', '1/2', '1/4', '1/8', '1/16', '1/32', '1/64']
const help = [
  't  focus track list · arrows select · Enter edit · f follows the playhead',
  'Tab/Shift-Tab  select track     v  score / tab / piano roll     n  add MIDI part',
  '← →  grid position    ↑ ↓  pitch    Enter  insert    x  delete',
  '1–7  step and grid (whole through 64th)',
  'd dotted   D double-dotted   j triplet',
  'Press the active modifier again for straight',
  'g cycles straight grid without changing note length',
  'i  enter note, then advance    r  rest, then advance',
  'r on a note removes it and moves to its end',
  '= tie next attack   a apply length to current note',
  ':rhythm 1/8 triplet  choose value and modifier',
  'Shift+arrows  move note    [ ]  shorten/lengthen note    –/+  velocity    g  grid',
  'Loop edits join at the next available loop boundary · R forces a restart with the edited mix',
  'Space  play/pause    .  stop    { }  loop start/end    l  enable loop    0  song start',
  'm/o  mute/solo    u/y  undo/redo    s  save    q  save and return',
  ':bar N  go to bar    :part NAME  melodic part    :bass NAME  fingered bass    :drums NAME  GM drums',
  ':save-as TITLE  fork project · Enter auditions inserted/selected notes through the SoundFont',
  ':midi PATH  export editable performance    :original PATH  export original bytes',
  ':reload  discard local edits and reopen latest revision    ?  close help',
]

export async function viewStudio(project, options) {
  const { projectRoot, signal, embedded = false, cellWidth, cellHeight, soundfontPath, output } = options
  const importWarnings = new StatusReader()
  const screen = new TerminalScreen(process.stdout), tmux = Boolean(process.env.TMUX)
  const geometry = Number(cellWidth) > 0 && Number(cellHeight) > 0
  const run = request => studioCommand(projectRoot, request)
  let base = project, current = project, draft = { parts: project.parts, edits: [] }, saved = draft
  let undo = [], redo = [], trackId = project.tracks[0]?.id ?? project.parts[0]?.id
  let tick = 0, pitch = 60, velocity = 96
  const subdivision = project.ppq % 4 === 0 ? 4 : 1
  let denominator = subdivision * 4, feel = 'straight', length = project.ppq / subdivision, gridTicks = length
  let mode = project.kind === 'gp' ? 'tab' : 'piano', loopStart = 0, loopEnd = null, loop = false
  let trackFocus = false, follow = true
  const trackPitches = new Map()
  let muted = new Set(), solo = new Set(), status = '', prompt = null, helping = false
  let scoreOwner = null, drawnScore = null, placed = '', playing = null, alive = true, queue = Promise.resolve()
  let pendingMix = null, mixRevision = 0, scoreScope = ''
  const loopImages = new Map()
  const jobs = new Set()
  let finish
  const done = new Promise(resolve => { finish = resolve })
  const tracks = () => [...current.tracks, ...current.parts]
  const track = () => tracks().find(t => t.id === trackId)
  const note = () => track()?.notes.find(n => n.pitch === pitch && n.tick <= tick && n.tick + n.duration > tick)
  const cursorBar = t => current.bars.find(b => t >= b.tick && t < b.end)
  const endTick = () => current.parts.reduce((end, part) => part.notes.reduce((e, n) => Math.max(e, n.tick + n.duration), end), current.ticks)
  const dirty = () => draft !== saved
  const request = () => ({ id: base.id, revision: base.revision, ...draft })
  const trackIsPart = () => current.parts.some(p => p.id === trackId)
  const isMuted = t => current.parts.includes(t) ? t.muted === true : muted.has(t.id)
  const isSolo = t => current.parts.includes(t) ? t.solo === true : solo.has(t.id)
  function audible() {
    const all = tracks(), soloed = all.some(isSolo)
    return all.filter(t => !isMuted(t) && (!soloed || isSolo(t))).map(t => t.id)
  }
  function watch(job) { jobs.add(job); job.finally(() => jobs.delete(job)).catch(() => {}) }
  const audition = new StudioNoteAudition({ soundfontPath, output, failed(e) { status = e.message; draw() } })
  function stop() {
    audition.stop()
    pendingMix?.controller.abort(); pendingMix = null
    if (playing) { tick = playing.position; playing.controller.abort(); playing = null }
  }
  function cancelScore() {
    scoreOwner?.controller.abort()
    scoreOwner = null
  }
  function adopt(project, initial = false) {
    base = current = project
    draft = saved = { parts: project.parts, edits: [] }
    undo = []; redo = []
    trackId = tracks().some(t => t.id === trackId) ? trackId : tracks()[0]?.id
    if (initial) {
      muted = new Set(project.parts.filter(p => p.muted).map(p => p.id))
      solo = new Set(project.parts.filter(p => p.solo).map(p => p.id))
    }
  }
  async function edit(next) {
    // Part notes are independent of the score. Editing a bass or drum part
    // over a loop should neither reparse the backing nor reload it from disk.
    const projection = next.edits === draft.edits
      ? { ...current, parts: normalizeParts(next.parts) }
      : await run({ op: 'open', ...request(), ...next })
    mixRevision++
    undo.push({ draft, current, trackId }); redo = []
    draft = next; current = projection
  }
  function history(from, to) {
    const next = from.pop()
    if (!next) return
    mixRevision++; audition.stop(); to.push({ draft, current, trackId })
    draft = next.draft; current = next.current; trackId = next.trackId
  }
  async function addPart(name, kind) {
    const part = { id: randomUUID(), name, ...newPartSound(current, kind === 'drums', kind === 'bass' ? 33 : 0), notes: [] }
    if (lacksChannel(current, current.parts, part)) throw new Error(kind === 'drums' ? 'This phrase file has a drum part already' : 'This phrase file has no MIDI channel left for another part')
    await edit({ ...draft, parts: [...draft.parts, part] })
    trackPitches.set(trackId, pitch); trackId = part.id; mode = 'piano'; trackFocus = false
    if (kind === 'drums') pitch = 36
    else if (kind === 'bass') pitch = 40
  }
  function requireEditableTrack() {
    if (!trackIsPart() && !['midi', 'dawproject'].includes(current.kind)) {
      throw new Error('Choose n to add an editable part alongside the Guitar Pro score')
    }
  }
  async function changeNote(action, fields = {}) {
    if (!track()) {
      if (action !== 'insert') return
      await addPart('MIDI part 1')
    }
    const selected = note()
    if (action !== 'insert' && !selected) return
    requireEditableTrack()
    const value = action === 'insert' ? { tick, pitch, duration: length, velocity } : { ...selected, ...fields }
    if (action !== 'remove' && (value.tick < 0 || value.pitch < 0 || value.pitch > 127 || value.duration < 1 || value.velocity < 1 || value.velocity > 127)) return
    if (action === 'change' && editOverlaps(current, track(), [[selected, value]])) throw new Error('The edit overlaps another note on this MIDI key')
    if (trackIsPart()) {
      const parts = draft.parts.map(part => {
        if (part.id !== trackId) return part
        const index = track().notes.indexOf(selected)
        const notes = action === 'insert' ? [...part.notes, { ...value, id: randomUUID() }]
          : action === 'remove' ? part.notes.filter((_, i) => i !== index)
          : part.notes.map((n, i) => i === index ? { ...n, ...fields } : n)
        return { ...part, notes }
      })
      if (action !== 'remove') validatePartRoutes(parts, current.tracks)
      await edit({ ...draft, parts })
    } else {
      const command = action === 'insert' ? { kind: action, track: track().index, channel: track().channel, ...value }
        : { kind: action, id: selected.id, ...fields }
      await edit({ ...draft, edits: [...draft.edits, command] })
    }
    if (action === 'change') { tick = value.tick; pitch = value.pitch }
    if (action !== 'remove') auditionNote(value)
  }
  function chooseRhythm(base, modifier) {
    const ticks = rhythmTicks(current.ppq, base, modifier)
    if (ticks === null) throw new Error(`1/${base} ${modifier} does not fit whole ticks at PPQ ${current.ppq}`)
    denominator = base
    feel = modifier
    length = gridTicks = ticks
    status = ''
  }
  function entrySpace(t) {
    const port = portAt(t, tick)
    const space = stepOccupancy(current, t, { tick, pitch, duration: length, port, channel: t.channel })
    if (space.kind === 'port') throw new Error('The attack and release of this step use different MIDI ports')
    if (space.kind === 'overlap') throw new Error('A later attack lies inside this step')
    return space
  }
  async function stepEntry(rest) {
    const selected = note()
    if (track()) requireEditableTrack()
    let end = selected ? selected.tick + selected.duration : tick + length
    let occupied = Boolean(selected)
    const t = track()
    if (!rest && t && !selected) {
      const space = entrySpace(t)
      if (space.kind === 'occupied') { occupied = true; end = space.end }
    }
    if (!Number.isSafeInteger(end)) throw new Error('Step exceeds the MIDI tick range')
    if (rest) {
      if (selected) await changeNote('remove')
    } else if (selected) auditionNote(selected)
    else if (!occupied) await changeNote('insert')
    tick = end
    status = ''
    if (playing) follow = false
  }
  async function tie() {
    if (!track()) throw new Error('Select a note to tie')
    requireEditableTrack()
    const first = note()
    const t = track()
    const next = first && tieTarget(current, t, first)
    if (!next) throw new Error('Tie requires adjacent notes of the same pitch, channel and port')
    const duration = first.duration + next.duration
    if (trackIsPart()) {
      const start = t.notes.indexOf(first), end = t.notes.indexOf(next)
      const parts = draft.parts.map(part => part.id !== trackId ? part : {
        ...part, notes: part.notes.map((n, i) => i === start ? { ...n, duration } : n).filter((_, i) => i !== end),
      })
      await edit({ ...draft, parts })
    } else {
      await edit({ ...draft, edits: [...draft.edits, { kind: 'tie', id: first.id, nextId: next.id }] })
    }
    tick = first.tick
    status = 'Tied notes'
    auditionNote({ ...first, duration })
  }
  function auditionNote(n) {
    const t = track()
    if (!t || isMuted(t)) return
    const clock = projectClock(current)
    audition.note(t.channel, programOf(t) ?? 0, n, clock.seconds(n.tick + n.duration) - clock.seconds(n.tick))
  }
  async function save(asTitle) {
    if (!asTitle && !dirty()) return
    const result = await saveStudioFromTui(projectRoot, { op: asTitle ? 'save-as' : 'save', ...request(), ...(asTitle ? { title: asTitle } : {}) })
    adopt(result); status = `Saved ${result.title}`
  }
  function sound(refresh = false, auto = false) {
    if (playing && !refresh) {
      pendingMix?.controller.abort(); pendingMix = null
      if (playing.state === 'playing') playing.handle.pause()
      else if (playing.state === 'paused') playing.handle.resume()
      else stop()
      return
    }
    const previous = playing
    if (!previous) audition.stop()
    pendingMix?.controller.abort(); pendingMix = null
    const end = endTick(), from = loop ? loopStart : previous?.position ?? tick, to = loop ? Math.min(end, loopEnd ?? end) : end
    if (from >= to) throw new Error('Move the cursor before the end of the music')
    const controller = new AbortController(), { signal } = controller
    const owner = { controller, state: 'preparing', position: from, mixRevision }
    const clock = projectClock(current)
    if (previous) pendingMix = owner
    else playing = owner
    const job = (async () => {
      const { data } = await run({ op: 'export', format: 'midi', ...request(), audibleTracks: audible() })
      signal.throwIfAborted()
      await playStudio(data, { from, to, loop, signal, output, soundfontPath,
        scheduleLoop: auto && loop && previous ? (path, range) => {
          signal.throwIfAborted()
          if (mixRevision !== owner.mixRevision) return Promise.resolve()
          const scheduled = previous.handle?.replaceLoop(path, range)
          return scheduled?.then(() => {
            previous.mixRevision = owner.mixRevision
            if (playing === previous) status = 'Updated backing scheduled at the next loop boundary'
          })
        } : undefined,
        beforeStart: async () => {
          if (previous) {
            if (playing && playing !== previous) throw new Error('The previous transport was replaced')
            previous.controller.abort()
            await previous.job
            signal.throwIfAborted()
            playing = owner; pendingMix = null
          }
        },
        onHandle: handle => { owner.handle = handle },
        onEvent: e => {
          if (playing !== owner || !['playing', 'paused'].includes(e.kind)) return
          owner.state = e.kind; owner.position = clock.tick(clock.seconds(from) + e.currentTime)
          draw()
        } })
    })().catch(e => { if (!signal.aborted) status = e.message }).finally(() => {
      if (playing === owner) playing = null
      if (pendingMix === owner) pendingMix = null
      draw()
    })
    owner.job = job; watch(job)
  }
  function scoreContent(track, number, width) {
    const scope = JSON.stringify([current.id, track.index, mode, width, loop, loopStart, loopEnd])
    if (scope !== scoreScope) { loopImages.clear(); scoreScope = scope }
    const key = JSON.stringify([scope, number])
    if (scoreOwner?.key === key) return scoreOwner
    cancelScore()
    const owner = { key, controller: new AbortController(), result: loopImages.get(number) }
    scoreOwner = owner
    if (owner.result) return owner
    const file = current.gpSource ?? current.source
    const job = studioWorker({ kind: 'score', source: file.data, sourceName: file.name, track: track.index, bar: number,
      gpEncoding: file.gpEncoding, staff: mode, width }, owner.controller.signal).then(result => {
      owner.result = result
      if (loop && scoreOwner === owner) loopImages.set(number, result)
    },
      error => { owner.error = error.message }).finally(() => { if (scoreOwner === owner && alive) draw() })
    watch(job)
    return owner
  }
  function draw() {
    if (!alive) return
    const reading = importWarnings.render(process.stdout)
    if (reading !== null) {
      screen.present(reading, drawnScore ? retire(tmux) : '')
      drawnScore = null; placed = ''
      return
    }
    const view = studioViewport(process.stdout.columns || 80, process.stdout.rows || 24)
    const t = track(), all = tracks(), position = playing && playing.state !== 'preparing' ? playing.position : tick
    const time = musicTime(current), selected = note()
    const score = mode !== 'piano' && t && current.kind === 'gp' && !trackIsPart()
    const bar = cursorBar(playing && !follow ? tick : position)
    const meter = current.meters.findLast(m => m.tick <= position)
    const tempo = current.tempos.findLast(t => t.tick <= position)?.bpm
    const section = helping ? 'Keys' : score ? mode === 'score' ? 'Score' : 'Tablature' : t?.channel === 9 ? 'Drum editor' : 'Piano roll'
    const title = [['Music › Studio', [bold, accent]], ['  /  ', [mutedInk]], [current.title, [bold]], [dirty() ? '  *' : '', [attention]]]
    const state = playing?.state ?? 'stopped'
    const transport = [[state === 'playing' ? '▶ PLAY' : state === 'paused' ? 'Ⅱ PAUSE' : state === 'preparing' ? '… PREPARE' : '■ STOP', state === 'playing' ? [bold, playheadInk] : [bold]],
      ['  ' + time.label(position), [bold]], [`   ${Number.isFinite(tempo) ? Number(tempo.toFixed(2)) + ' BPM' : ''}   ${meter?.numerator ?? 4}/${meter?.denominator ?? 4}`, []],
      [`   Loop ${loop ? time.label(loopStart) + '–' + time.label(loopEnd ?? endTick()) : 'off'}`, loop ? [attention] : [mutedInk]],
      [pendingMix ? '   Preparing updated backing' : playing && !loop && playing.mixRevision !== mixRevision ? '   R apply edits' : '', [attention]]]
    const trackHeader = [['Tracks', trackFocus ? [bold, accent] : [bold]], ['  ' + all.length, [mutedInk]]]
    const entryLabel = length === rhythmTicks(current.ppq, denominator, feel)
      ? '1/' + denominator + (feel === 'straight' ? '' : ' ' + feel)
      : noteLength(length, current.ppq)
    const gridLabel = gridTicks === length ? `Input & grid ${entryLabel}` : `Input ${entryLabel}   Grid ${noteLength(gridTicks, current.ppq)}`
    const scoreTrack = current.kind === 'gp' && !trackIsPart()
    const editorHeader = [[section, trackFocus ? [bold] : [bold, accent]],
      [!scoreTrack && !helping ? '   ' + gridLabel : '', [mutedInk]], [t ? '   ' + t.name : '', []]]
    let image, editor = []
    if (helping) editor = help
    else if (score && bar && (!trackFocus || view.sidebar)) {
      const owner = scoreContent(t, bar.index, geometry ? Math.max(1, (view.editor - 1) * cellWidth) : null)
      if (owner.result?.png) image = owner.result
      else if (!owner.error && !owner.result && drawnScore) { image = drawnScore; editor = ['Reading next measure…'] }
      else editor = owner.result?.lines ?? [owner.error || 'Reading score…']
    } else if (!score && (!trackFocus || view.sidebar)) {
      editor = pianoRows({ track: t, width: view.editor, height: view.body, pitch, tick, step: gridTicks,
        time, playhead: playing?.state === 'playing' || playing?.state === 'paused' ? playing.position : null,
        follow, loop, loopStart, loopEnd: loopEnd ?? endTick() })
    }
    let graphics = ''
    if (drawnScore !== image) {
      if (drawnScore) graphics = retire(tmux)
      if (image) graphics += transmit(image.png, tmux)
      drawnScore = image; placed = ''
    }
    if (image) {
      const w = Math.max(1, view.editor - 1), h = Math.max(1, Math.min(view.body, Math.ceil(image.height / image.width * w * cellWidth / cellHeight)))
      const cols = Math.max(1, Math.min(w, Math.ceil(image.width / image.height * h * cellHeight / cellWidth)))
      const placement = `\x1b[4;${view.sidebar ? view.sidebar + 4 : 1}H` + place({ top: 0, height: image.height, cols, rows: h }, tmux)
      if (placed !== placement) { graphics += placement; placed = placement }
    }
    const inspector = [['◆ Edit ', [magenta]], [time.label(tick), [bold]], [`   ${pitchName(pitch)}   Length ${noteLength(selected?.duration ?? length, current.ppq)}   Velocity ${selected?.velocity ?? velocity}`, []],
      [`   Follow ${follow ? 'on' : 'off'}`, [mutedInk]]]
    const feedback = prompt !== null ? ':' + prompt : status || inspector
    const controls = trackFocus ? '↑/↓ track   Enter edit   m mute   o solo   Space play/pause'
      : scoreTrack ? 'Space play   v view   n add part   ? keys'
      : view.columns < 64 ? 'i step   r rest   = tie   Space play   ? keys' : 'i step   r rest   = tie   1–7 length   t tracks   Space play/pause   ? keys   s save   q return'
    const count = current.warnings?.length ?? 0
    const footer = count ? [[`! ${count} import warning${count === 1 ? '' : 's'}`, [attention]], ['   ' + controls, []]] : controls
    const frame = studioFrame(view, { title, transport, trackHeader, editorHeader, trackFocus,
      tracks: trackList(all, t, trackFocus, isMuted, isSolo, view.body, view.sidebar && t ? [
        [['Inspector', [bold]]],
        current.parts.includes(t) ? 'MIDI part' : current.kind === 'gp' ? 'Guitar Pro track' : 'MIDI source',
        `Ch ${(t.channels ?? [t.channel]).map(ch => ch + 1).join(', ')}${programOf(t) === undefined ? '' : '   Program ' + (programOf(t) + 1)}`,
        `${t.notes.length} notes`,
        [['m Mute ', [mutedInk]], [isMuted(t) ? 'on' : 'off', isMuted(t) ? [attention] : []],
          ['   o Solo ', [mutedInk]], [isSolo(t) ? 'on' : 'off', isSolo(t) ? [green] : []]],
      ] : null), editor, status: feedback, footer })
    screen.present(frame, graphics)
  }
  async function command(line) {
    const space = line.indexOf(' '), cmd = space < 0 ? line : line.slice(0, space)
    const value = space < 0 ? '' : line.slice(space + 1).trim()
    switch (cmd) {
      case 'save-as':
        if (!value) throw new Error('Enter a title after :save-as')
        return save(value)
      case 'reload':
        if (value) throw new Error('Use :reload')
        stop(); adopt(await run({ op: 'open', id: base.id }), true); status = 'Reopened'; return
      case 'rhythm': {
        const [valueName, modifier = 'straight', ...extra] = value.split(/\s+/)
        const index = noteValues.indexOf(valueName)
        if (extra.length || index < 0 || !['straight', 'dotted', 'double-dotted', 'triplet'].includes(modifier)) {
          throw new Error('Use :rhythm 1/1…1/64 [straight|dotted|double-dotted|triplet]')
        }
        return chooseRhythm(2 ** index, modifier)
      }
      case 'part': return addPart(value || `MIDI part ${current.parts.length + 1}`)
      case 'bass': return addPart(value || 'Bass', 'bass')
      case 'drums': return addPart(value || 'Drums', 'drums')
      case 'bar': {
        const number = Number(value)
        if (!Number.isSafeInteger(number) || number < 1) throw new Error('Enter a positive bar number')
        let at = current.bars.find(b => b.index === number - 1)?.tick
        if (at === undefined) {
          const meters = meterSegments(current.meters)
          at = 0
          for (let i = 1; i < number; i++) {
            at = barSpan(at, meters, current.ppq).end
            if (at > Math.max(endTick(), tick)) throw new Error('Bar is beyond this project')
          }
        }
        stop(); tick = at; return
      }
      case 'midi': case 'original': {
        if (!value) throw new Error(`Enter a new destination path after :${cmd}`)
        const target = targetPath(value)
        const exported = await run({ op: 'export', ...request(), format: cmd })
        await writeFile(target, Buffer.from(exported.data, 'base64'), { flag: 'wx', mode: 0o600 })
        status = `Exported ${target}`; return
      }
      default: throw new Error('Press ? to see available Studio commands')
    }
  }
  function chooseTrack(delta, cycle = false) {
    audition.stop()
    const all = tracks()
    if (!all.length) return
    const index = all.findIndex(t => t.id === trackId) + delta
    const next = all[cycle ? (index + all.length) % all.length : Math.min(all.length - 1, Math.max(0, index))]
    if (next.id === trackId) return
    trackPitches.set(trackId, pitch)
    trackId = next.id
    const at = next.notes.find(n => n.tick <= tick && tick < n.tick + n.duration) ?? next.notes.find(n => n.tick >= tick) ?? next.notes[0]
    pitch = trackPitches.get(next.id) ?? at?.pitch ?? (next.channel === 9 ? 36 : pitch)
    if (trackIsPart()) mode = 'piano'
    status = ''
  }
  async function key(text, key) {
    if (key.ctrl && key.name === 'c') { await save(); finish(); return }
    if (importWarnings.keypress(text, key, process.stdout)) return
    if (prompt !== null) {
      if (key.name === 'return') { const line = prompt; prompt = null; await command(line.trim()) }
      else if (key.name === 'escape') prompt = null
      else if (key.name === 'backspace') prompt = [...prompt].slice(0, -1).join('')
      else if (text && !key.ctrl && !key.meta) prompt += text
      return
    }
    if (text === '!' && current.warnings?.length) {
      importWarnings.open('Import warnings · ' + current.title, current.warnings.map((message, index) => `${index + 1}. ${message}`).join('\n\n'))
      return
    }
    if (helping) { if (['q','escape','return'].includes(key.name) || text === '?') helping = false; return }
    if (text === ':') { prompt = ''; return }
    if (text === '?') { helping = true; return }
    if (key.name === 't') { trackFocus = !trackFocus; status = ''; return }
    if (key.name === 'f') { follow = !follow; status = ''; return }
    if (trackFocus) {
      if (key.name === 'up' || key.name === 'down') { chooseTrack(key.name === 'down' ? 1 : -1); return }
      if (key.name === 'return' || key.name === 'escape') { trackFocus = false; return }
    }
    if (text === '{') { stop(); loopStart = tick; if (loopEnd !== null && loopEnd <= tick) loopEnd = null; return }
    if (text === '}') {
      if (tick <= loopStart) throw new Error('Place the loop end after its start')
      stop(); loopEnd = tick; return
    }
    if (text === 'R') { sound(true); return }
    if (text === '.') { stop(); return }
    if (text === '0') { stop(); tick = 0; return }
    const t = track()
    switch (key.name) {
      case 'q': case 'escape': await save(); finish(); return
      case 's': await save(); return
      case 'u': case 'z': if (key.name === 'u' || key.ctrl) history(undo, redo); return
      case 'y': history(redo, undo); return
      case 'space': sound(); return
      case 'l': stop(); loop = !loop; return
      case 'n': prompt = 'part '; return
      case 'v': mode = current.kind !== 'gp' || trackIsPart() ? 'piano' : { piano: 'tab', tab: 'score', score: 'piano' }[mode]; return
      case 'tab': chooseTrack(key.shift ? -1 : 1, true); return
      case 'm': case 'o': {
        if (!t) return
        const set = key.name === 'm' ? muted : solo, field = key.name === 'm' ? 'muted' : 'solo'
        const enabled = !(key.name === 'm' ? isMuted(t) : isSolo(t))
        if (trackIsPart()) await edit({ ...draft, parts: draft.parts.map(p => p.id === t.id ? { ...p, [field]: enabled } : p) })
        else if (enabled) set.add(t.id); else set.delete(t.id)
        if (!trackIsPart()) mixRevision++
        return
      }
    }
    if (trackFocus) return
    if (/^[1-7]$/.test(text)) { chooseRhythm(2 ** (Number(text) - 1), feel); return }
    if (text === 'd' || text === 'D' || text === 'j') {
      const modifier = text === 'j' ? 'triplet' : text === 'D' ? 'double-dotted' : 'dotted'
      chooseRhythm(denominator, feel === modifier ? 'straight' : modifier)
      return
    }
    if (text === '=') { await tie(); return }
    if (text === 'i' || text === 'r') { await stepEntry(text === 'r'); return }
    if (text === 'a') {
      const selected = note()
      if (selected && selected.duration !== length) await changeNote('change', { duration: length })
      return
    }
    if (text === '[' || text === ']') {
      const n = note(), duration = Math.max(1, (n?.duration ?? length) + (text === '[' ? -gridTicks : gridTicks))
      if (n) await changeNote('change', { duration })
      length = duration; return
    }
    if (text === '+' || text === '-') {
      const n = note(), next = Math.min(127, Math.max(1, (n?.velocity ?? velocity) + (text === '+' ? 1 : -1)))
      if (n) await changeNote('change', { velocity: next })
      velocity = next; return
    }
    switch (key.name) {
      case 'g': {
        const finer = [1, 2, 4, 8, 16].find(v => current.ppq % v === 0 && current.ppq / v < gridTicks)
        gridTicks = current.ppq / (finer ?? 1)
        status = ''
        break
      }
      case 'return':
        if (note()) { const selected = note(); auditionNote(selected); pitch = selected.pitch; tick = selected.tick; status = 'Selected note · Shift+arrows move · [ ] length · +/– velocity · x delete' }
        else {
          const t = track()
          if (t) {
            requireEditableTrack()
            if (entrySpace(t).kind === 'occupied') throw new Error('A note already sounds on this MIDI key')
          }
          await changeNote('insert')
        }
        break
      case 'x': case 'delete': await changeNote('remove'); break
      case 'left': case 'right': case 'up': case 'down': {
        status = ''; if (playing) follow = false
        const dx = key.name === 'left' ? -gridTicks : key.name === 'right' ? gridTicks : 0
        const dy = key.name === 'up' ? 1 : key.name === 'down' ? -1 : 0
        const selected = note()
        if (key.shift && selected) await changeNote('change', { tick: selected.tick + dx, pitch: selected.pitch + dy })
        else { tick = Math.max(0, tick + dx); pitch = Math.max(0, Math.min(127, pitch + dy)) }
        break
      }
    }
  }
  function keypress(text, event = {}) {
    queue = queue.then(async () => { if (alive) await key(text, event) })
      .catch(e => { status = e.studioCode === 'conflict' ? e.message + ' · :save-as TITLE to retain edits' : e.message }).finally(draw)
  }
  const onResize = () => draw(), onEnd = () => finish()
  const wasRaw = process.stdin.isRaw
  adopt(project, true)
  pitch = track()?.notes[0]?.pitch ?? (track()?.channel === 9 ? 36 : pitch)
  const last = options.studioPositions?.get(project.id)
  if (last) {
    tick = last.tick; pitch = last.pitch; mode = last.mode
    if (last.ppq === current.ppq) {
      ({ denominator, feel, length } = last.rhythm)
      gridTicks = last.gridTicks
    } else if (current.ppq % last.grid === 0) gridTicks = current.ppq / last.grid
    loopStart = last.loopStart; loopEnd = last.loopEnd; loop = last.loop
    if (tracks().some(t => t.id === last.trackId)) trackId = last.trackId
  }
  emitKeypressEvents(process.stdin)
  process.stdin.setRawMode(true); process.stdin.resume()
  process.stdin.on('keypress', keypress); process.stdin.on('end', onEnd); process.stdout.on('resize', onResize)
  for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(name, onEnd)
  signal?.addEventListener('abort', onEnd, { once: true })
  if (!embedded) process.stdout.write('\x1b[?1049h\x1b[?25l')
  const timer = setInterval(() => { if (playing?.handle && ['playing', 'paused'].includes(playing.state)) {
    if (loop && playing.state === 'playing' && !pendingMix && playing.attempted !== mixRevision && playing.mixRevision !== mixRevision) {
      playing.attempted = mixRevision
      try { sound(true, true) } catch (error) { status = error.message; draw() }
    }
    try { playing.handle.status() } catch (e) { stop(); status = e.message; draw() }
  } }, 100)
  try { draw(); if (signal?.aborted) finish(); await done }
  finally {
    alive = false; clearInterval(timer)
    process.stdin.off('keypress', keypress); process.stdin.off('end', onEnd); process.stdout.off('resize', onResize)
    for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.off(name, onEnd)
    signal?.removeEventListener('abort', onEnd); stop(); cancelScore()
    try {
      await queue
      options.studioPositions?.set(current.id, { tick, pitch, ppq: current.ppq, gridTicks, rhythm: { denominator, feel, length }, mode, loopStart, loopEnd, loop, trackId })
      audition.stop(); await audition.queue; await Promise.allSettled(jobs)
      if (dirty()) {
        try { await save() }
        catch (error) {
          const directory = await mkdtemp(join(tmpdir(), 'masc-studio-draft-'))
          const path = join(directory, 'draft.json')
          await writeFile(path, JSON.stringify({ projectRoot, ...request() }), { mode: 0o600 })
          throw new Error(`${error.message}. Unsaved draft retained at ${path}`)
        }
      }
    } finally {
      if (drawnScore) process.stdout.write(retire(tmux))
      if (!embedded) { process.stdout.write('\x1b[?25h\x1b[?1049l'); process.stdin.setRawMode(Boolean(wasRaw)); process.stdin.pause() }
    }
  }
}
