import { Terminal } from '@xterm/xterm'
import { FitAddon } from '@xterm/addon-fit'
import '@xterm/xterm/css/xterm.css'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { readDashboardStyleNonce } from '../../lib/dashboard-style-nonce'

export type Target = Readonly<{ keeper: string; worker: string; generation: string; revision: string }>
export type TerminalStatus = { kind: 'connecting' | 'ready' } | { kind: 'closed'; reason: string }
export interface Connection {
  key: (data: string) => void
  dispose: () => void
}

const path = '/api/v1/infra/sandboxes/workspace-pool/terminal'
const maxInputBytes = 0xffff // length field on the guest channel
const encoder = new TextEncoder()
type Write = { type: 'data'; bytes: Uint8Array<ArrayBuffer> } | { type: 'resize'; cols: number; rows: number }

function reason(code: number, wasReady: boolean): string {
  switch (code) {
    case 1000: return '셸이 종료됐습니다.'
    case 4403: return '관리자 세션이나 Keeper 권한이 변경됐습니다.'
    case 4409: return '대상 VM 또는 배정이 변경됐습니다. 워커 상태를 다시 확인하세요.'
    case 4408: return '브라우저나 VM의 응답이 없어 연결을 닫았습니다.'
    case 4410: return '1시간 제한으로 연결이 끝났습니다. 마지막 입력의 실행 여부를 확인하세요.'
    case 4503: return wasReady
      ? '사용 중이던 VM 연결이 끊겼습니다. 마지막 입력의 실행 여부를 확인하세요.'
      : '선택한 VM에 연결할 수 없습니다. VM 상태와 다른 터미널의 사용 여부를 확인하세요.'
    default: return '연결이 끊겼습니다. 마지막 입력의 실행 여부를 확인하세요.'
  }
}

// xterm's DOM renderer creates styles for character metrics and ANSI
// colours. Give only those sheets the response nonce before insertion.
// Never change document.createElement or the page's policy globally.
function rendererDocument(doc: Document): Document {
  const nonce = readDashboardStyleNonce(doc)
  if (!nonce) return doc
  const create = (name: string, options?: ElementCreationOptions) => {
    const element = doc.createElement(name, options)
    if (element.localName === 'style') element.nonce = nonce
    return element
  }
  return new Proxy(doc, {
    get(target, property) {
      if (property === 'createElement') return create
      const value: unknown = Reflect.get(target, property, target)
      return typeof value === 'function' ? value.bind(target) : value
    },
  })
}

// Called only after confirmation. One transport per user action. A new
// socket never inherits queued keystrokes or output from the old one.
export function attach(host: HTMLElement, target: Target, update: (status: TerminalStatus) => void): Connection {
  const epoch = currentSessionEpoch()
  const url = new URL(resolveWorkspaceUrl(path), location.origin)
  if (url.origin !== location.origin || !['http:', 'https:'].includes(url.protocol)) throw new Error('origin')
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:'
  const terminal = new Terminal({
    documentOverride: rendererDocument(host.ownerDocument),
    cursorBlink: true, cursorStyle: 'bar', scrollback: 2000, fontSize: 14, lineHeight: 1.22,
    fontFamily: 'ui-monospace, SFMono-Regular, Menlo, Consolas, monospace', disableStdin: true,
    allowTransparency: false, screenReaderMode: true,
    // A guest cannot open a browser URL or write the system clipboard.
    linkHandler: { activate: () => {} },
    theme: { background: '#101a26', foreground: '#e4ecf7', cursor: '#63ded3',
      selectionBackground: '#30506e', green: '#82ddbf', cyan: '#69d6e2', blue: '#82b9ff' },
  })
  const fit = new FitAddon()
  let socket: WebSocket | null = null
  let active = false
  let disposed = false
  let writing = false
  let unwatch: (() => void) | undefined
  let observer: ResizeObserver | undefined
  let queuedBytes = 0
  const queue: Write[] = []
  function dispose() {
    if (disposed) return
    disposed = true
    active = false
    unwatch?.()
    window.removeEventListener('pagehide', leave)
    observer?.disconnect()
    queue.length = 0
    if (socket) {
      socket.onmessage = socket.onopen = socket.onerror = socket.onclose = null
      socket.close()
    }
    terminal.dispose()
  }
  function end(message: string) {
    if (disposed) return
    dispose()
    update({ kind: 'closed', reason: message })
  }
  function leave() { end('화면을 벗어나 연결을 닫았습니다.') }
  function open() {
    return !disposed && socket?.readyState === WebSocket.OPEN && isEpochCurrent(epoch)
      && new URL(resolveWorkspaceUrl(path), location.origin).pathname === url.pathname
  }
  function sendNext() {
    if (!active || writing || !queue.length) return
    if (!open() || !socket) return leave()
    const next = queue.shift()!
    writing = true
    if (next.type === 'data') {
      queuedBytes -= next.bytes.length
      socket.send(next.bytes)
    } else {
      socket.send(JSON.stringify(next))
    }
  }
  function input(bytes: Uint8Array<ArrayBuffer>) {
    if (!active || bytes.length === 0) return
    if (queuedBytes + bytes.length > maxInputBytes) {
      end('한 번에 보낼 수 있는 입력량을 초과해 연결을 닫았습니다. 내용을 나눠 입력하세요.')
      return
    }
    queue.push({ type: 'data', bytes })
    queuedBytes += bytes.length
    sendNext()
  }
  const resize = ({ cols, rows }: { cols: number; rows: number }) => {
    if (!active) return
    if (queue.at(-1)?.type === 'resize') queue.pop()
    queue.push({ type: 'resize', cols, rows })
    sendNext()
  }
  try {
    terminal.loadAddon(fit)
    terminal.open(host)
    fit.fit()
    terminal.onData(data => input(encoder.encode(data)))
    terminal.onBinary(data => input(Uint8Array.from(data, c => c.charCodeAt(0))))
    terminal.onResize(resize)
    observer = new ResizeObserver(() => { if (!disposed) fit.fit() })
    observer.observe(host)
    window.addEventListener('pagehide', leave)
    unwatch = sessionEpoch.subscribe(next => { if (next !== epoch) leave() })
    const ws = new WebSocket(url.href)
    socket = ws
    ws.binaryType = 'arraybuffer'
    ws.onopen = () => {
      if (!open()) return leave()
      ws.send(JSON.stringify({ type: 'open', ...target, confirmed: true }))
    }
    ws.onmessage = ({ data }: MessageEvent<unknown>) => {
      if (!open()) return leave()
      if (data === 'ready' && !active) {
        active = true
        terminal.options.disableStdin = false
        resize(terminal)
        update({ kind: 'ready' })
        terminal.focus()
      } else if (data === 'written' && active && writing) {
        writing = false
        sendNext()
      } else if (data instanceof ArrayBuffer && active) {
        terminal.write(new Uint8Array(data), () => {
          if (open()) ws.send(JSON.stringify({ type: 'ack' }))
        })
      } else {
        end('예상과 다른 터미널 응답을 받아 종료했습니다.')
      }
    }
    ws.onclose = e => end(reason(e.code, active))
    ws.onerror = () => end(active ? reason(4503, true) : '터미널 연결에 실패했습니다. 로그인 상태와 WebSocket 연결을 확인하세요.')
  } catch (error) {
    dispose()
    throw error
  }
  return { dispose, key: data => { input(encoder.encode(data)); if (active) terminal.focus() } }
}
