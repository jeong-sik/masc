import { emitKeypressEvents } from 'node:readline'
import cliTruncate from 'cli-truncate'
import { TerminalScreen } from './terminal-screen.mjs'
import { safeText } from './terminal.mjs'

const signals = ['SIGINT', 'SIGTERM', 'SIGHUP']

export async function choosePowerTabBar(terminal, name, question, { embedded, signal }) {
  const { stdin, stdout } = terminal
  if (!stdin.isTTY || !stdout.isTTY) throw question
  signal?.throwIfAborted()
  const screen = new TerminalScreen(stdout)
  const wasRaw = Boolean(stdin.isRaw)
  const wasFlowing = stdin.readableFlowing === true
  const { promise, resolve } = Promise.withResolvers()
  const cancel = () => resolve(null)
  function keypress(text, key = {}) {
    if (key.name === 'escape' || key.ctrl && key.name === 'c') cancel()
    if (key.ctrl || key.meta) return
    if (text === 'p' || text === 'P') resolve('pickup')
    if (text === 'f' || text === 'F') resolve('full')
  }
  function draw() {
    const lines = [
      'P  못갖춘마디로 열기',
      'F  끝에 쉼표를 넣어 온마디로 열기',
      'Esc  취소',
      '',
      name,
      question.message,
    ]
    screen.present(lines.map(line => cliTruncate(safeText(line), stdout.columns || 80)))
  }
  if (!embedded) emitKeypressEvents(stdin)
  stdin.on('keypress', keypress)
  stdin.on('end', cancel)
  stdout.on('resize', draw)
  for (const event of signals) terminal.on(event, cancel)
  signal?.addEventListener('abort', cancel, { once: true })
  try {
    if (!embedded) {
      stdin.setRawMode(true)
      stdin.resume()
      stdout.write('\x1b[?1049h\x1b[?25l')
    }
    draw()
    return await promise
  } finally {
    stdin.off('keypress', keypress)
    stdin.off('end', cancel)
    stdout.off('resize', draw)
    for (const event of signals) terminal.off(event, cancel)
    signal?.removeEventListener('abort', cancel)
    if (!embedded) {
      stdin.setRawMode(wasRaw)
      if (!wasFlowing) stdin.pause()
      stdout.write('\x1b[?25h\x1b[?1049l')
    }
  }
}
