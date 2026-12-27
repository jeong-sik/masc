/** What exists already, brought to the board by a person. It becomes the first draft of a new design. */

import { signal, type Signal } from '@preact/signals-react'
import { useState, type ChangeEvent, type DragEvent } from 'react'
import './design-bring.css'
import { extractTransferFiles } from '../../components/attachments/validation'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { formatDuration } from '../../lib/format-time'
import { html } from '../../lib/html'
import { nowMs1sSignal, useNowMs1sTicker } from '../../lib/now-signal'
import type { Result } from '../../lib/result'
import type { Board } from './design-board'
import { ACCEPTED, type Thing } from './design-bring-files'
import { ScreenPicker } from './design-take'

export interface Begun { readonly design: string; readonly draft: number }

/** Shows the person what they brought. False when they have turned to something else meanwhile. */
type Show = (begun: Begun) => boolean

type Bringing =
  | { readonly kind: 'none' }
  | { readonly kind: 'moving'; readonly name: string; readonly since: number }
  /** `without` are style sheets that the page has, and that did not come with it. */
  | { readonly kind: 'kept'; readonly begun: Begun; readonly shown: boolean; readonly without: readonly string[] }
  /** `again` when it may have got there. It is the same call, so there will be one design. */
  | { readonly kind: 'stopped'; readonly say: string; readonly again?: () => void }

// It goes on while the person looks at something else on the board, and is there when they come back.
const underWay = new WeakMap<Board, Signal<Bringing>>()

export function bringingOn(board: Board): Signal<Bringing> {
  const state = underWay.get(board) ?? signal<Bringing>({ kind: 'none' })
  underWay.set(board, state)
  return state
}

/** The person has seen it: what was taken when they leave, and why something was not when they put the place away. */
export function seen(board: Board, kind: 'kept' | 'stopped') {
  const state = bringingOn(board)
  if (state.peek().kind === kind) state.value = { kind: 'none' }
}

/** Whoever waits for something else on the board goes first, before the studio is asked about a large page again. */
const AGAIN_MS = 250

async function move(board: Board, { sent, without }: Thing, show: Show): Promise<void> {
  const epoch = currentSessionEpoch()
  const state = bringingOn(board)
  state.value = { kind: 'moving', name: sent.brief, since: Date.now() }
  for (;;) {
    const became = await board.line.act('import', sent)
    if (!isEpochCurrent(epoch)) return
    if (became.kind !== 'done') {
      const again = () => { void move(board, { sent, without }, show) }
      state.value = became.kind === 'lost' ? { kind: 'stopped', say: became.say, again } : { kind: 'stopped', say: became.say }
      return
    }
    if (became.value.state === 'kept') {
      const { design, draft } = became.value
      state.value = { kind: 'kept', begun: { design, draft }, shown: show({ design, draft }), without }
      board.store.refresh()
      return
    }
    await new Promise(resolve => { setTimeout(resolve, AGAIN_MS) })
  }
}

export async function bring(board: Board, name: string, thing: Promise<Result<Thing, string>>, show: Show): Promise<void> {
  const epoch = currentSessionEpoch()
  const state = bringingOn(board)
  state.value = { kind: 'moving', name, since: Date.now() }
  const read = await thing
  if (!isEpochCurrent(epoch)) return
  if (read.ok) await move(board, read.value, show)
  else state.value = { kind: 'stopped', say: read.error }
}

/** Files can be let go of anywhere on an element. A place on it that takes them itself comes first. */
export function useDrop(isOpen: boolean, take: (files: readonly File[]) => void) {
  const [over, setOver] = useState(false)
  return {
    over: over && isOpen,
    area: {
      onDragOver(event: DragEvent) {
        const isOurs = !event.defaultPrevented && event.dataTransfer.types.includes('Files')
        setOver(isOurs)
        if (!isOurs) return
        // Otherwise the browser leaves the dashboard and opens the file.
        event.preventDefault()
        event.dataTransfer.dropEffect = isOpen ? 'copy' : 'none'
      },
      onDragLeave({ currentTarget, relatedTarget }: DragEvent) {
        if (!(relatedTarget instanceof Node && currentTarget.contains(relatedTarget))) setOver(false)
      },
      onDrop(event: DragEvent) {
        setOver(false)
        const files = extractTransferFiles(event.dataTransfer)
        if (event.defaultPrevented || files.length === 0) return
        event.preventDefault()
        take(files)
      },
    },
  }
}

function Moving({ name, since }: { name: string; since: number }) {
  useNowMs1sTicker()
  const seconds = Math.max(0, (nowMs1sSignal.value - since) / 1000)
  return html`
    <div className="db-bring" data-moving="true">
      <strong>${name}</strong>
      <p role="status">시안으로 옮기고 있습니다. <span aria-hidden="true">${formatDuration(seconds)}</span></p>
    </div>`
}

const SHEETS = ['.html', '.css', '.json', '.md']

/** `small` when the person has chosen a design already. */
export function BringPlace({ board, design, small, onFiles, onScreen, onPick }: {
  board: Board; design: string; small: boolean
  onFiles: (files: readonly File[]) => void; onScreen: (path: string) => void; onPick: (begun: Begun) => void
}) {
  const bringing = bringingOn(board)
  const state = bringing.value
  if (state.kind === 'moving') return html`<${Moving} name=${state.name} since=${state.since} />`
  const picker = html`
    <label className=${small ? 'db-key db-soft db-file' : 'db-key db-file'}>
      ${small ? '다른 파일 가져오기' : '파일 고르기'}
      <input type="file" multiple accept=${ACCEPTED} title="HTML, CSS, 토큰 JSON, DESIGN.md"
        onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
          onFiles(Array.from(currentTarget.files ?? []))
          currentTarget.value = ''
        }} />
    </label>`
  return html`
    <div className="db-bring" data-small=${small || undefined}>
      ${!small && html`
        <span className="db-bring-sheets" aria-hidden="true">${SHEETS.map(kind => html`<i key=${kind}>${kind}</i>`)}</span>
        <strong className="db-bring-drop">지금 쓰는 화면을 여기에 놓으세요</strong>
        <strong className="db-bring-pick">지금 쓰는 화면을 가져오세요</strong>`}
      <div className="db-bring-keys">
        ${picker}
        <${ScreenPicker} onPick=${onScreen} />
      </div>
      <p>화면에 보이는 이름과 글이 시안에 그대로 들어갑니다.</p>
      ${state.kind === 'stopped' && html`
        <p role="alert">${state.say}</p>
        ${state.again && html`<button type="button" className="db-key" onClick=${state.again}>다시 가져오기</button>`}`}
      ${state.kind === 'kept' && !state.shown && html`
        <p role="status">${state.begun.design} 시안이 생겼습니다.</p>
        <button type="button" className="db-key db-soft" onClick=${() => {
          bringing.value = { ...state, shown: true }
          onPick(state.begun)
        }}>${state.begun.design} 고르기</button>`}
      ${state.kind === 'kept' && state.begun.design === design && state.without.length > 0 && html`
        <p role="status">들어오지 않은 스타일 파일: ${state.without.join(', ')}. HTML과 함께 가져오면 들어갑니다.</p>`}
    </div>`
}
