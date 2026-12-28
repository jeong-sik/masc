import { TerminalScreen } from './terminal-screen.mjs'
import { readdir, readFile } from 'node:fs/promises'
import { join, resolve, basename, dirname, extname } from 'node:path'
import { homedir } from 'node:os'
import { emitKeypressEvents } from 'node:readline'
import cliTruncate from 'cli-truncate'
import { safeText } from './terminal.mjs'
import { bold, accent, muted, selection, paint } from './terminal-style.mjs'
import { StatusReader } from './status-reader.mjs'
import { studioList, studioCommand } from './studio-command.mjs'
import { inspectMusicEntry } from './music-library-info.mjs'

const actions = [
  { kind: 'phrase', name: 'New phrase' },
  { kind: 'arrangement', name: 'New arrangement' },
  { kind: 'recording', name: 'Record audio / MIDI' },
  { kind: 'choose-import', name: 'Open WAV, score, MIDI or DAW project…' },
  { kind: 'choose-new', name: 'New Studio project…' },
]
const identity = entry => entry ? JSON.stringify([entry.kind, entry.id ?? entry.path ?? null]) : null
const searchable = text => text.normalize('NFC').toLowerCase()

export async function musicLibrary({ projectRoot, sessionRoot }, { signal } = {}) {
  const read = async (root, kind) => {
    signal?.throwIfAborted()
    let files
    try { files = await readdir(root, { withFileTypes: true }) }
    catch (error) { if (error.code === 'ENOENT') return []; throw error }
    signal?.throwIfAborted()
    const entries = files.filter(file => kind === 'project'
      ? file.isFile() && file.name.endsWith('.json') : file.isDirectory())
      .sort((a, b) => a.name.localeCompare(b.name))
      .map(file => ({ kind, name: file.name, path: join(root, file.name) }))
    return entries
  }
  const results = await Promise.allSettled([read(projectRoot, 'project'), read(sessionRoot, 'session'), studioList(projectRoot).then(list =>
    list.filter(p => p.kind !== 'native').map(p => ({ id: p.id, name: p.title, kind: 'studio' })))])
  signal?.throwIfAborted()
  return { entries: [...actions, ...results.flatMap(result => result.status === 'fulfilled' ? result.value : [])],
    errors: results.flatMap((result, index) => result.status === 'rejected'
      ? [{ root: index === 1 ? sessionRoot : projectRoot, message: result.reason.message }] : []) }
}

// The Studio command an entry opens. A Cubase project imported again becomes
// a new revision of the Cubase project first put in under its file name, or
// else of the same title.
export async function studioRequest(entry, { projectRoot, signal }) {
  if (entry.kind === 'studio') return { op: 'open', id: entry.id }
  if (entry.kind === 'studio-new') return { op: 'new', title: entry.name }
  const request = { op: 'import', name: basename(entry.path), data: (await readFile(entry.path, { signal })).toString('base64') }
  if (extname(entry.path).toLowerCase() !== '.cpr') return request
  // The host also looks for the clips' audio files in the Audio folder beside the CPR.
  request.folder = dirname(resolve(entry.path))
  const { projects } = await studioCommand(projectRoot, { op: 'list' })
  const cubase = projects.filter(p => p.kind === 'cubase')
  const target = cubase.find(p => p.sourceName === basename(entry.path))
    ?? cubase.find(p => p.title === basename(entry.path, extname(entry.path)))
  if (!target) return request
  const { revision } = await studioCommand(projectRoot, { op: 'open', id: target.id })
  return { ...request, op: 'reimport', id: target.id, revision }
}

// Both the library and a direct /music path arrive here. A short first
// measure needs an explicit choice for this exact file, even if the path
// on disk changes while the musician is deciding.
export async function openStudioProject(entry, options, terminal = process) {
  const { signal, projectRoot } = options
  signal?.throwIfAborted()
  const request = await studioRequest(entry, options)
  signal?.throwIfAborted()
  try { return await studioCommand(projectRoot, request) }
  catch (error) {
    if (request.op !== 'import' || error.code !== 'PTB_FIRST_BAR' || error.studioSaveDisposition !== 'rejected')
      throw error
    const { choosePowerTabBar } = await import('./studio-tui-powertab.mjs')
    const firstBar = await choosePowerTabBar(terminal, request.name, error, options)
    signal?.throwIfAborted()
    return firstBar === null ? null : studioCommand(projectRoot, { ...request, firstBar })
  }
}

export async function openMusicEntry(entry, options) {
  switch (entry.kind) {
    case 'studio': case 'studio-import': case 'studio-new': {
      const cubase = entry.kind === 'studio-import' && extname(entry.path).toLowerCase() === '.cpr'
      if (cubase && !entry.library) {
        const { viewCubaseProject } = await import('./cubase-tui.mjs')
        return viewCubaseProject(entry.path, options)
      }
      const project = await openStudioProject(entry, options)
      if (!project) return
      options.signal?.throwIfAborted()
      if (project.kind === 'audio') {
        const { viewStudioAudio } = await import('./studio-audio-tui.mjs')
        return viewStudioAudio(project, options)
      }
      const { viewStudio } = await import('./studio-tui.mjs')
      return viewStudio(project, options)
    }
    case 'phrase': case 'project': case 'midi': {
      const { viewSequencer } = await import('./sequencer-tui.mjs')
      const initialDocument = entry.kind === 'midi'
        ? (await import('./midi-import.mjs')).importMidiDocument(await readFile(entry.path, { signal: options.signal }), { name: basename(entry.path) })
        : undefined
      options.signal.throwIfAborted()
      return viewSequencer({ ...options, root: options.projectRoot,
        path: entry.kind === 'project' ? entry.path : undefined, initialDocument })
    }
    case 'arrangement': {
      const { viewArrangement } = await import('./arrangement-tui.mjs')
      options.signal.throwIfAborted()
      return viewArrangement({ ...options, root: options.projectRoot })
    }
    case 'recording': case 'session': {
      const { viewSession } = await import('./music-session.mjs')
      options.signal.throwIfAborted()
      return viewSession({ ...options, root: options.sessionRoot,
        directory: entry.kind === 'session' ? entry.path : undefined })
    }
    default: throw new Error('Unknown music library entry')
  }
}

// Own reads and one child view independently of the terminal renderer. The
// child keeps its own drafts and transport; home never substitutes a new one.
export class MusicWorkbench {
  constructor({ projectRoot = resolve('music-projects'), sessionRoot = resolve('music-sessions'),
    open = openMusicEntry, read = musicLibrary, inspect = inspectMusicEntry, changed = () => {}, ...options } = {}) {
    Object.assign(this, { projectRoot: resolve(projectRoot), sessionRoot: resolve(sessionRoot), open, read, inspect, changed, options })
    this.inventory = [...actions]; this.entries = [...actions]; this.errors = []; this.cursor = 0
    this.query = ''; this.search = null
    this.status = ''; this.closed = false; this.child = null; this.reads = new Set(); this.loading = false
    this.inspection = null; this.inspectionOwner = null; this.inspections = new Map()
  }
  updateEntries(selected = identity(this.entries[this.cursor])) {
    const query = searchable(this.query)
    this.entries = this.inventory.filter(entry =>
      searchable(entry.name).includes(query) || searchable(entry.path ?? '').includes(query))
    this.cursor = Math.max(0, this.entries.findIndex(entry => identity(entry) === selected))
    this.inspectSelected()
  }
  setQuery(query) {
    if (this.closed || this.child || query === this.query) return
    this.query = query
    this.updateEntries()
    this.changed()
  }
  beginSearch() {
    if (this.closed || this.child || this.search) return
    this.search = { query: this.query, selected: identity(this.entries[this.cursor]) }
    this.changed()
  }
  finishSearch({ cancel = false } = {}) {
    if (this.closed || this.child || !this.search) return
    const previous = this.search
    this.search = null
    if (cancel) {
      this.query = previous.query
      this.updateEntries(previous.selected)
    }
    this.changed()
  }
  inspectSelected() {
    this.inspectionOwner?.job?.cancel()
    this.inspectionOwner = null; this.inspection = null
    const entry = this.entries[this.cursor]
    if (this.closed || this.child || !entry || !['project', 'session'].includes(entry.kind)) return
    const previous = [...this.inspections.values()], owner = { entry, job: null }
    this.inspectionOwner = owner; this.inspection = { kind: 'loading', entry }
    const pending = (async () => {
      // Retire the old worker before creating its replacement. Intermediate
      // selections can be superseded while cleanup runs; they do not read files.
      await Promise.allSettled(previous)
      if (this.inspectionOwner !== owner || this.closed || this.child) return
      try {
        const job = this.inspect(entry); owner.job = job
        try {
          const info = await job.promise
          if (this.inspectionOwner === owner && !this.closed && !this.child) this.inspection = { kind: 'ready', entry, info }
        } finally { await job.completion }
      } catch (error) {
        if (this.inspectionOwner === owner && !this.closed && !this.child) this.inspection = { kind: 'failed', entry, error: error.message }
      } finally {
        if (this.inspectionOwner === owner) this.changed()
      }
    })()
    this.inspections.set(owner, pending)
    pending.finally(() => this.inspections.delete(owner)).catch(() => {})
  }
  async refresh() {
    if (this.closed || this.child) return
    this.reader?.abort()
    const reader = new AbortController(); this.reader = reader
    this.loading = true; this.changed()
    const pending = Promise.resolve().then(() => this.read(this, { signal: reader.signal }))
    this.reads.add(pending)
    try {
      const result = await pending
      if (this.closed || this.reader !== reader || reader.signal.aborted) return
      this.inventory = result.entries; this.errors = result.errors
      this.updateEntries()
    } catch (error) {
      if (!this.closed && this.reader === reader && !reader.signal.aborted) this.status = error.message
    } finally {
      this.reads.delete(pending)
      if (this.reader === reader) { this.reader = null; this.loading = false; this.changed() }
    }
  }
  move(step) {
    if (this.closed || this.child) return
    const cursor = Math.max(0, Math.min(this.entries.length - 1, this.cursor + step))
    if (cursor !== this.cursor) { this.cursor = cursor; this.inspectSelected() }
    this.changed()
  }
  activate(entry = this.entries[this.cursor]) {
    if (this.closed || this.child || !entry) return this.child?.promise ?? Promise.resolve()
    this.reader?.abort()
    const controller = new AbortController(), child = { controller, promise: null }
    this.child = child
    this.inspectionOwner = null
    for (const owner of this.inspections.keys()) owner.job?.cancel()
    child.promise = Promise.allSettled([...this.inspections.values()]).then(() => {
      controller.signal.throwIfAborted()
      return this.open(entry, { ...this.options, projectRoot: this.projectRoot, sessionRoot: this.sessionRoot,
        embedded: true, signal: controller.signal })
    }).catch(error => {
      if (!this.closed && !controller.signal.aborted) this.status = error.message
    }).finally(async () => {
      if (this.child === child) this.child = null
      if (!this.closed) await this.refresh()
    })
    return child.promise
  }
  async close() {
    this.closed = true; this.reader?.abort(); this.child?.controller.abort()
    this.inspectionOwner = null
    for (const owner of this.inspections.keys()) owner.job?.cancel()
    await Promise.allSettled([...this.reads, this.child?.promise, ...this.inspections.values()])
  }
}

export async function viewMusic(options = {}) {
  if (!process.stdin.isTTY || !process.stdout.isTTY) throw new Error('Music workbench requires a terminal')
  const wasRaw = process.stdin.isRaw
  let finish, prompt = null
  const done = new Promise(resolve => { finish = resolve })
  const model = new MusicWorkbench({ ...options, studioPositions: new Map(), changed: draw })
  const screen = new TerminalScreen(process.stdout)
  const statusReader = new StatusReader()
  const statusBody = () => [model.status, ...model.errors.map(error => `${error.root}: ${error.message}`),
    `Search: ${model.query}`, `${model.entries.length}/${model.inventory.length} library entries`,
    '', ...details(), '', `Projects: ${model.projectRoot}`, `Takes: ${model.sessionRoot}`].join('\n')
  function details() {
    const selected = model.inspection
    if (!selected) return []
    switch (selected.kind) {
      case 'loading': return ['Selected item', 'Reading project / take details…']
      case 'failed': return ['Selected item unavailable', selected.error]
      case 'ready': {
        const { info } = selected
        const seconds = value => `${value.toFixed(2)} s`
        switch (info.kind) {
          case 'phrase': return [info.title, `Phrase · ${info.tempo} BPM · ${info.meter.join('/')}`,
            `${info.quarterNotes} quarter notes · ${seconds(info.durationSeconds)}`,
            `${info.tracks.length} tracks · ${info.tracks.reduce((sum, track) => sum + track.notes, 0)} notes`,
            info.tracks.map(track => track.name).join(' · ')]
          case 'arrangement': return [info.title, `Arrangement · ${info.tempo} BPM · ${info.meter.join('/')}`,
            `${seconds(info.durationSeconds)} · ${info.lanes} lanes · ${info.clips} clips`,
            `${info.assets.length} sources · document metadata`, info.assets.map(asset => asset.name).join(' · ')]
          case 'midi-source': return [info.title, `Imported MIDI · format ${info.format} · ${info.tracks} tracks`,
            `${info.patterns.length} independent pattern(s)`,
            info.patterns.map(pattern => `${pattern.index + 1}: ${seconds(pattern.durationSeconds)}, ${pattern.notes} notes`).join(' · ')]
          case 'midi-clip': return [info.title, `Native MIDI2 Clip · ${info.ppq} ticks per quarter · ${info.ticks} ticks`,
            `${info.notes} native NoteOn events · ${info.messages} source messages`,
            `${info.edits} authored message edits · original SHA256 ${info.originalSha256}`]
          case 'session': return [info.title, `Recorded take · ${info.state} · ${seconds(info.durationSeconds)}`,
            `${info.channels} audio channels · ${info.sampleRate} Hz · ${info.frames} frames`,
            `${info.midiTracks} MIDI tracks · ${info.midiPackets} packets`, info.failure ?? '']
        }
      }
    }
    return []
  }
  function draw() {
    if (model.closed || model.child) return
    const reading = statusReader.render(process.stdout)
    if (reading !== null) { screen.present(reading); return }
    const rows = process.stdout.rows || 24, columns = process.stdout.columns || 80
    const detail = details()
    const available = Math.max(1, rows - 10 - (detail.length ? detail.length + 1 : 0))
    const first = Math.max(0, model.cursor - available + 1)
    const fit = (text, styles = []) => paint(cliTruncate(safeText(text), Math.max(0, columns - 1)), styles)
    const lines = [fit('Music › Library', [accent, bold]), fit('Phrase · arrangement · audio / MIDI recording', [muted]),
      model.query ? fit(`Search: ${model.query} · ${model.entries.length}/${model.inventory.length} entries`) : '', '',
      ...model.entries.slice(first, first + available).map((entry, index) =>
        fit(`${first + index === model.cursor ? '›' : ' '} ${entry.name}${entry.kind === 'studio' ? '  · Studio' : entry.kind === 'project' ? '  · project' : entry.kind === 'session' ? '  · take' : ''}`,
          first + index === model.cursor ? [bold, selection] : [])),
      ...(model.entries.length ? [] : [fit('No matching library entries')]),
      ...(detail.length ? ['', ...detail.map(line => fit(line))] : []), '', fit(model.loading ? 'Reading library…' : model.status),
      ...model.errors.map(error => fit(`${error.root}: ${error.message}`)),
      fit(`Projects: ${model.projectRoot}`, [muted]), fit(`Takes: ${model.sessionRoot}`, [muted])]
    const frame = lines.slice(0, Math.max(0, rows - 2))
    const footer = model.search ? `/${model.query} · ↑/↓ choose · Enter open · Esc cancel · Ctrl-U clear`
      : prompt === null ? '↑/↓ choose · Enter open · / search · r refresh · :import FILE · :new TITLE · :open PATH · :session PATH' : ':' + prompt
    frame[Math.max(0, rows - 2)] = fit(footer)
    const statusKeys = model.search ? 'Ctrl-L:status'
      : model.query ? 'Ctrl-L:status · q: return · Esc: clear search' : 'Ctrl-L:status · q / Esc: return'
    frame[rows - 1] = fit(statusKeys, [muted])
    screen.present(frame)
  }
  function selectEntry() {
    const entry = model.entries[model.cursor]
    if (entry?.kind === 'choose-import') prompt = 'import '
    else if (entry?.kind === 'choose-new') prompt = 'new '
    else model.activate(entry)
  }
  function keypress(text, key = {}) {
    if (model.closed || model.child) return
    if (key.ctrl && key.name === 'c') { finish(); return }
    if (statusReader.keypress(text, key, process.stdout)) { draw(); return }
    if (key.ctrl && key.name === 'l' || prompt === null && !model.search && text === '!') {
      statusReader.open('Music library status at open', statusBody())
      draw(); return
    }
    if (model.search) {
      if (key.name === 'escape') model.finishSearch({ cancel: true })
      else if (key.name === 'return') { model.finishSearch(); selectEntry() }
      else if (key.name === 'up') model.move(-1)
      else if (key.name === 'down') model.move(1)
      else if (key.ctrl && key.name === 'u') model.setQuery('')
      else if (key.name === 'backspace') model.setQuery([...model.query].slice(0, -1).join(''))
      else if (text && !key.ctrl && !key.meta) model.setQuery(model.query + text)
    } else if (prompt !== null) {
      if (key.name === 'escape') prompt = null
      else if (key.name === 'backspace') prompt = [...prompt].slice(0, -1).join('')
      else if (key.name === 'return') {
        const line = prompt.trim(), split = line.indexOf(' ')
        const command = split < 0 ? line : line.slice(0, split), path = split < 0 ? '' : line.slice(split + 1).trim()
        prompt = null
        if (statusReader.command(line, 'Music library status at open', statusBody())) { draw(); return }
        if (command === 'new' && path) { model.activate({ kind: 'studio-new', name: path }); return }
        const kinds = { open: extname(path).toLowerCase() === '.json' ? 'project' : 'studio-import', import: 'studio-import', midi: 'midi', session: 'session' }
        if (Object.hasOwn(kinds, command) && path) {
          const expanded = path.startsWith('~/') ? join(homedir(), path.slice(2)) : resolve(path)
          model.activate({ kind: kinds[command], path: expanded, name: basename(expanded), ...(command === 'import' ? { library: true } : {}) })
        } else model.status = 'Use :import FILE, :new TITLE, :open WAV_OR_PROJECT, :midi SOURCE.mid or :session TAKE_DIRECTORY'
      } else if (text && !key.ctrl && !key.meta) prompt += text
    } else if (key.name === 'escape' && model.query) model.setQuery('')
    else if (['q', 'escape'].includes(key.name)) finish()
    else if (text === '/') model.beginSearch()
    else if (text === ':') prompt = ''
    else if (['up', 'k'].includes(key.name)) model.move(-1)
    else if (['down', 'j'].includes(key.name)) model.move(1)
    else if (key.name === 'return') selectEntry()
    else if (key.name === 'r') model.refresh()
    draw()
  }
  const onEnd = () => finish(), onSignal = () => finish(), onResize = () => draw()
  emitKeypressEvents(process.stdin); process.stdin.setRawMode(true); process.stdin.resume()
  process.stdin.on('keypress', keypress); process.stdin.on('end', onEnd); process.stdout.on('resize', onResize)
  options.signal?.addEventListener('abort', onSignal, { once: true })
  for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(name, onSignal)
  if (!options.embedded) process.stdout.write('\x1b[?1049h\x1b[?25l\x1b[2J')
  try { model.refresh(); if (options.signal?.aborted) finish(); await done }
  finally {
    await model.close()
    process.stdin.off('keypress', keypress); process.stdin.off('end', onEnd); process.stdout.off('resize', onResize)
    options.signal?.removeEventListener('abort', onSignal)
    for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.off(name, onSignal)
    if (!options.embedded) {
      process.stdout.write('\x1b[?25h\x1b[?1049l'); process.stdin.setRawMode(wasRaw ?? false); process.stdin.pause()
    }
  }
}
