import { mkdtemp, writeFile, link, rm } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { homedir, tmpdir } from 'node:os'
import { emitKeypressEvents } from 'node:readline'
import { studioCommand } from './studio-command.mjs'
import { saveStudioFromTui } from './studio-tui-commands.mjs'
import { checkedAudioEdit } from './studio-audio.mjs'
import { openPlayback } from './playback.mjs'
import { TerminalScreen } from './terminal-screen.mjs'
import { StatusReader } from './status-reader.mjs'
import { bold, accent, muted, playheadInk, selection, attention, cellSegments, fitLine } from './terminal-style.mjs'

const fields = [
  ['startFrame', 'Start'], ['endFrame', 'End'], ['gainDb', 'Gain'],
  ['fadeInFrames', 'Fade in'], ['fadeOutFrames', 'Fade out'],
]
const help = [
  'Tab / Shift+Tab   Choose Start, End, Gain, Fade in or Fade out',
  '← →               Move the selected edge by one waveform column, or adjust gain by 1 dB',
  'Shift+← / →       Move one sample frame, or adjust gain by 0.1 dB',
  'Space             Audition the edited range; Space again to stop',
  'u / y             Undo / redo',
  'r  :range START END    Trim to original source frames; end is exclusive',
  'g  :gain DB            Set clip gain in decibels',
  'f  :fades IN OUT       Set fade lengths. Positions and lengths also accept 0.25s or 5ms',
  's  Save     :save-as TITLE   Save a new copy     q  Save and return',
  'w  :wav NEW_PATH       Export the current edit as WAV',
  '   :original NEW_PATH  Copy the original file',
].join('\n')

const sameEdit = (a, b) => fields.every(([key]) => a[key] === b[key])
const clamp = (n, min, max) => Math.max(min, Math.min(n, max))
const time = (frame, rate) => (frame / rate).toFixed(3) + ' s'

// Integer positions address original frames. A time suffix explicitly requests
// conversion to the nearest frame, including at the exclusive end of the clip.
function frameValue(text, rate) {
  if (/^\d+$/.test(text)) return Number(text)
  const match = /^(\d+(?:\.\d+)?|\.\d+)(ms|s)$/.exec(text)
  if (!match) throw new Error('Use a whole frame number or a time such as 0.25s or 5ms')
  return Math.round(Number(match[1]) * rate / (match[2] === 'ms' ? 1000 : 1))
}

function trim(edit, startFrame, endFrame) {
  const length = endFrame - startFrame
  return { ...edit, startFrame, endFrame, fadeInFrames: Math.min(edit.fadeInFrames, length),
    fadeOutFrames: Math.min(edit.fadeOutFrames, length) }
}

function waveform(audio, edit, width, height) {
  const { frames, peaks } = audio
  const center = Math.floor(height / 2)
  const amplitudeRow = n => Math.round((1 - clamp(n, -1, 1)) * (height - 1) / 2)
  const rows = Array.from({ length: height }, () => [])
  const edge = f => clamp(Math.floor(f * width / frames), 0, width - 1)
  const start = edge(edit.startFrame), end = edge(edit.endFrame - 1)
  const markers = []
  const gain = 10 ** (edit.gainDb / 20)
  const fade = (n, length) => n >= length ? 1 : length === 1 ? 0 : n / (length - 1)
  for (let x = 0; x < width; x++) {
    const first = Math.min(peaks.length - 1, Math.floor(x * peaks.length / width))
    const last = Math.min(peaks.length, Math.ceil((x + 1) * peaks.length / width))
    let min = Infinity, max = -Infinity
    for (let i = first; i < last; i++) {
      min = Math.min(min, peaks[i][0]); max = Math.max(max, peaks[i][1])
    }
    const inside = x >= start && x <= end
    const at = clamp(Math.floor((x + 0.5) * frames / width), edit.startFrame, edit.endFrame - 1)
    const level = gain * fade(at - edit.startFrame, edit.fadeInFrames) * fade(edit.endFrame - 1 - at, edit.fadeOutFrames)
    const sourceTop = amplitudeRow(max), sourceBottom = amplitudeRow(min)
    const top = amplitudeRow(max * level), bottom = amplitudeRow(min * level)
    for (let row = 0; row < height; row++) {
      if (inside && row >= top && row <= bottom) rows[row].push(['█', [accent]])
      else rows[row].push([row >= sourceTop && row <= sourceBottom ? '░' : row === center ? '─' : ' ', [muted]])
    }
    const fading = inside && (at < edit.startFrame + edit.fadeInFrames || at >= edit.endFrame - edit.fadeOutFrames)
    const mark = x === start && x === end ? '◆' : x === start ? '╞' : x === end ? '╡'
      : fading ? '┄' : inside ? '━' : ' '
    markers.push([mark, fading ? [attention] : [accent]])
  }
  return [...rows.map(cellSegments), cellSegments(markers)]
}

async function fileExport(target, data) {
  const path = resolve(target.startsWith('~/') ? join(homedir(), target.slice(2)) : target)
  const dir = await mkdtemp(join(dirname(path), '.masc-wave-export-'))
  try {
    const temp = join(dir, 'audio.wav')
    await writeFile(temp, Buffer.from(data, 'base64'), { mode: 0o600 })
    await link(temp, path)
  } finally { await rm(dir, { recursive: true, force: true }) }
  return path
}

export async function viewStudioAudio(project, { projectRoot, output, signal, embedded = false } = {}) {
  const { stdin, stdout } = process
  const audio = project.audio, screen = new TerminalScreen(stdout), reader = new StatusReader()
  let edit = audio.edit, saved = edit, field = 0, prompt = null, status = '', alive = true
  let playback = null, queue = Promise.resolve(), finish
  const jobs = new Set(), undo = [], redo = []
  const done = new Promise(resolve => { finish = resolve })
  const dirty = () => !sameEdit(edit, saved)
  const request = () => ({ id: project.id, revision: project.revision, audioEdit: edit })
  const run = req => studioCommand(projectRoot, req)
  const columns = () => Math.max(1, (stdout.columns || 80) - 1)
  const stop = () => { playback?.controller.abort(); playback = null }
  const grid = () => Math.max(1, Math.round(audio.frames / columns()))

  function draw() {
    if (!alive) return
    const reading = reader.render(stdout)
    if (reading !== null) { screen.present(reading); return }
    const width = columns(), rows = stdout.rows || 24
    const lines = [
      [['Music › Studio', [bold, accent]], [' / Audio  ', [muted]], [project.title, [bold]], [dirty() ? '  ● unsaved' : '', [attention]]],
      `${audio.channels} ch · ${audio.sampleRate} Hz · ${time(audio.frames, audio.sampleRate)} · ${audio.frames} source frames`,
      [['Waveform', [bold]], [`    0 s → ${time(audio.frames, audio.sampleRate)}`, [muted]]],
      ...waveform(audio, edit, width, Math.max(1, Math.min(11, rows - 10))),
    ]
    const position = playback?.frame
    if (position !== undefined) {
      const x = clamp(Math.floor(position * width / audio.frames), 0, width - 1)
      lines.push([[' '.repeat(x) + '▲', [playheadInk, bold]]])
    } else lines.push('')
    const visibleFields = width < 74 ? [fields[field]] : fields
    lines.push(visibleFields.flatMap(([name, label]) => [
      [label + ' ', name === fields[field][0] ? [selection] : [muted]],
      [String(edit[name]) + (name === 'gainDb' ? ' dB' : '') + '   ', name === fields[field][0] ? [bold] : []],
    ]))
    lines.push(`Range  ${time(edit.startFrame, audio.sampleRate)} → ${time(edit.endFrame, audio.sampleRate)}    Length  ${time(edit.endFrame - edit.startFrame, audio.sampleRate)}`)
    lines[Math.max(0, rows - 2)] = prompt !== null ? ':' + prompt + '▏'
      : status || (playback ? 'Auditioning edited range · Space stops' : 'r range    g gain    f fades    w export WAV')
    lines[rows - 1] = width < 74 ? 'Tab field  ←/→ edit  Space play  s save  ? keys' : 'Tab field  ←/→ adjust  Shift+←/→ fine  Space audition  u/y undo/redo  s save  ? keys  q return'
    screen.present(lines.map(line => fitLine(line, width + 1)))
  }

  function change(next) {
    const value = checkedAudioEdit(next, audio.frames)
    if (sameEdit(value, edit)) return
    undo.push(edit); redo.length = 0; edit = value; stop(); status = ''
  }
  function history(from, to) {
    if (!from.length) return
    to.push(edit); edit = from.pop(); stop(); status = ''
  }
  function nudge(direction, fine) {
    const [name] = fields[field]
    const delta = direction * (fine ? 1 : grid())
    if (name === 'startFrame') change(trim(edit, clamp(edit.startFrame + delta, 0, edit.endFrame - 1), edit.endFrame))
    else if (name === 'endFrame') change(trim(edit, edit.startFrame, clamp(edit.endFrame + delta, edit.startFrame + 1, audio.frames)))
    else if (name === 'gainDb') change({ ...edit, gainDb: +(edit.gainDb + direction * (fine ? 0.1 : 1)).toFixed(8) })
    else change({ ...edit, [name]: clamp(edit[name] + delta, 0, edit.endFrame - edit.startFrame) })
  }
  async function save(title) {
    if (!title && !dirty()) return
    project = await saveStudioFromTui(projectRoot, { ...request(), op: title ? 'save-as' : 'save', ...(title ? { title } : {}) })
    edit = saved = project.audio.edit
    status = 'Saved ' + project.title
  }
  function audition() {
    if (playback) { stop(); status = ''; return }
    const owner = { controller: new AbortController(), frame: edit.startFrame }
    const sourceStart = edit.startFrame, args = request(), previous = [...jobs]
    const signal = owner.controller.signal
    playback = owner; status = 'Preparing edited audio…'
    const job = (async () => {
      await Promise.allSettled(previous)
      signal.throwIfAborted()
      const { data } = await run({ ...args, op: 'export', format: 'wav' })
      signal.throwIfAborted()
      const dir = await mkdtemp(join(tmpdir(), 'masc-wave-audition-'))
      try {
        const path = join(dir, 'preview.wav')
        await writeFile(path, Buffer.from(data, 'base64'), { mode: 0o600, signal })
        signal.throwIfAborted()
        const handle = openPlayback({ path, output, signal, onEvent(event) {
          if (playback !== owner || event.kind !== 'playing') return
          owner.frame = sourceStart + Math.round(event.currentTime * audio.sampleRate)
          status = 'Audition · ' + time(owner.frame, audio.sampleRate); draw()
        } })
        try { await handle.ready; owner.handle = handle } finally { await handle.completion }
        if (playback === owner) status = 'Audition finished'
      } finally { await rm(dir, { recursive: true, force: true }) }
    })().catch(error => { if (!signal.aborted) status = error.message }).finally(() => {
      if (playback === owner) playback = null
      jobs.delete(job); draw()
    })
    jobs.add(job)
  }

  async function command(line) {
    const [name, ...args] = line.trim().split(/\s+/u)
    const value = line.trim().slice(name.length).trim()
    if (name === 'range' && args.length === 2) change(trim(edit, ...args.map(arg => frameValue(arg, audio.sampleRate))))
    else if (name === 'gain' && args.length === 1) change({ ...edit, gainDb: Number(args[0]) })
    else if (name === 'fades' && args.length === 2) change({ ...edit, fadeInFrames: frameValue(args[0], audio.sampleRate), fadeOutFrames: frameValue(args[1], audio.sampleRate) })
    else if (name === 'save-as' && value) await save(value)
    else if (['wav', 'original'].includes(name) && value) {
      const { data } = await run({ ...request(), op: 'export', format: name })
      const path = await fileExport(value, data)
      status = 'Exported ' + path
    } else throw new Error('Use :range START END, :gain DB, :fades IN OUT, :wav PATH, :original PATH or :save-as TITLE')
  }
  async function key(text, event) {
    if (event.ctrl && event.name === 'c') { await save(); finish(); return }
    if (reader.keypress(text, event, stdout)) return
    if (prompt !== null) {
      if (event.name === 'escape') prompt = null
      else if (event.name === 'backspace') prompt = [...prompt].slice(0, -1).join('')
      else if (event.name === 'return') { const line = prompt; prompt = null; await command(line) }
      else if (text && !event.ctrl && !event.meta) prompt += text
      return
    }
    if (text === '?') reader.open('Audio editor keys', help)
    else if (text === ':') prompt = ''
    else if (event.name === 'tab') field = (field + (event.shift ? -1 : 1) + fields.length) % fields.length
    else if (event.name === 'right' || event.name === 'left') nudge(event.name === 'right' ? 1 : -1, event.shift)
    else if (event.name === 'space' || text === ' ') audition()
    else if (event.name === 'u') history(undo, redo)
    else if (event.name === 'y') history(redo, undo)
    else if (event.name === 's') await save()
    else if (event.name === 'q' || event.name === 'escape') { await save(); finish() }
    else if (event.name === 'r') prompt = 'range '
    else if (event.name === 'g') prompt = 'gain '
    else if (event.name === 'f') prompt = 'fades '
    else if (event.name === 'w') prompt = 'wav '
  }
  function onKey(text, event = {}) {
    queue = queue.then(() => alive && key(text, event)).catch(error => {
      status = error.studioCode === 'conflict' ? error.message + ' · :save-as TITLE to keep your edits' : error.message
    }).finally(draw)
  }
  const wasRaw = stdin.isRaw
  const timer = setInterval(() => {
    try { playback?.handle?.status() } catch (error) { stop(); status = error.message; draw() }
  }, 100)
  emitKeypressEvents(stdin); stdin.setRawMode(true); stdin.resume()
  stdin.on('keypress', onKey); stdin.on('end', finish); stdout.on('resize', draw)
  for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(name, finish)
  signal?.addEventListener('abort', finish, { once: true })
  if (!embedded) stdout.write('\x1b[?1049h\x1b[?25l')
  try { draw(); if (signal?.aborted) finish(); await done }
  finally {
    alive = false; clearInterval(timer); stop()
    stdin.off('keypress', onKey); stdin.off('end', finish); stdout.off('resize', draw)
    for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.off(name, finish)
    signal?.removeEventListener('abort', finish)
    try {
      await queue; await Promise.allSettled(jobs)
      if (dirty()) {
        try { await save() }
        catch (error) {
          const dir = await mkdtemp(join(tmpdir(), 'masc-wave-draft-')), path = join(dir, 'draft.json')
          await writeFile(path, JSON.stringify({ projectRoot, ...request() }), { mode: 0o600 })
          throw new Error(error.message + '. Unsaved audio edits retained at ' + path)
        }
      }
    } finally {
      if (!embedded) { stdout.write('\x1b[?25h\x1b[?1049l'); stdin.setRawMode(Boolean(wasRaw)); stdin.pause() }
    }
  }
}
