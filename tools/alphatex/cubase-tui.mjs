import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { fileURLToPath } from 'node:url'
import { emitKeypressEvents } from 'node:readline'
import { basename, resolve } from 'node:path'
import { readFile } from 'node:fs/promises'
import { inspectCubaseProject } from './studio-web/cubase-project.mjs'
import { TerminalScreen } from './terminal-screen.mjs'
import { bold, accent, muted, fitLine } from './terminal-style.mjs'

const execute = promisify(execFile)
const helper = fileURLToPath(new URL('./music-cubase', import.meta.url))

async function cubaseApplication(action, path) {
  const result = await execute(helper, [action, path])
  return result.stdout.trim()
}

// Only an explicit local keypress hands the file to Launch Services. Opening
// the inspector reads bytes and discovers the registered Cubase application.
export async function viewCubaseProject(path, { signal, embedded = false } = {}) {
  path = resolve(path)
  const info = inspectCubaseProject(await readFile(path, { signal }), basename(path))
  signal?.throwIfAborted()
  let app, status = '', offset = 0, alive = true, opening = null
  const screen = new TerminalScreen(process.stdout)
  const wasRaw = process.stdin.isRaw
  let finish
  const done = new Promise(resolve => { finish = resolve })
  const body = [
    ...info.tracks.map((track, index) => [[String(index + 1).padStart(2) + '  ', [muted]], [track.name || track.kind, [bold]], [track.name ? '   ' + track.kind : '', [accent]]]),
    ...info.sections.map(section => '· ' + section),
  ]
  function draw() {
    if (!alive) return
    const rows = process.stdout.rows || 24, width = process.stdout.columns || 80
    const height = Math.max(1, rows - 6)
    offset = Math.min(Math.max(0, offset), Math.max(0, body.length - height))
    const lines = [
      [['Music › Studio', [bold, accent]], ['  /  ', [muted]], [info.name, [bold]]],
      `Cubase project   ${[info.application, info.applicationVersion].filter(Boolean).join(' ')}   ${info.byteLength.toLocaleString()} bytes`,
      info.trackListComplete ? `${info.tracks.length} tracks` : `Partial track information · ${info.tracks.length} identified`,
      ...body.slice(offset, offset + height),
    ]
    lines[Math.max(0, rows - 2)] = status || 'Edit and export the arrangement in Cubase. DAWproject and MIDI can be edited in Studio.'
    lines[rows - 1] = `↑/↓ scroll   ${app ? 'o open in ' + app + '   ' : ''}q return`
    screen.present(lines.map(line => fitLine(line, width)))
  }
  const open = () => {
    if (!app || opening) return
    opening = cubaseApplication('open', path).then(name => { status = `Sent to ${name}` },
      err => { status = err.stderr?.trim() || err.message }).finally(() => { opening = null; draw() })
    status = `Opening in ${app}…`; draw()
  }
  function keypress(_, key = {}) {
    if (['escape','q'].includes(key.name) || key.ctrl && key.name === 'c') finish()
    else if (key.name === 'o') open()
    else if (key.name === 'down' || key.name === 'j') offset++
    else if (key.name === 'up' || key.name === 'k') offset--
    else if (key.name === 'pagedown') offset += Math.max(1, (process.stdout.rows || 24) - 6)
    else if (key.name === 'pageup') offset -= Math.max(1, (process.stdout.rows || 24) - 6)
    draw()
  }
  emitKeypressEvents(process.stdin)
  process.stdin.setRawMode(true); process.stdin.resume()
  process.stdin.on('keypress', keypress); process.stdin.on('end', finish); process.stdout.on('resize', draw)
  for (const name of ['SIGINT','SIGTERM','SIGHUP']) process.on(name, finish)
  signal?.addEventListener('abort', finish, { once: true })
  if (!embedded) process.stdout.write('\x1b[?1049h\x1b[?25l')
  const discovery = process.platform === 'darwin' ? cubaseApplication('discover', path)
    .then(name => { app = name }, err => { status = err.code === 'ENOENT' ? 'Install the local Cubase helper to open this file in Cubase.' : err.stderr?.trim() || err.message })
    .finally(draw) : Promise.resolve()
  try { draw(); if (signal?.aborted) finish(); await done }
  finally {
    alive = false
    process.stdin.off('keypress', keypress); process.stdin.off('end', finish); process.stdout.off('resize', draw)
    for (const name of ['SIGINT','SIGTERM','SIGHUP']) process.off(name, finish)
    signal?.removeEventListener('abort', finish)
    if (!embedded) { process.stdout.write('\x1b[?25h\x1b[?1049l'); process.stdin.setRawMode(Boolean(wasRaw)); process.stdin.pause() }
    await Promise.allSettled([discovery, opening])
  }
}
