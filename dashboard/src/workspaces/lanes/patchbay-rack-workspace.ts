import { html } from '../../lib/html'
import { rejectReasonCode, type JackCompatibility, type PatchbayCable } from '../../patchbay/patchbay-model'
import { useLayoutEffect, type ChangeEvent, type Ref, type RefObject } from 'react'
import type { PreviewGateStop } from './patchbay-signal-flow'
import { previewStopLabel, previewStopMark } from './patchbay-wire-packet'
import './patchbay-rack-workspace.css'

/** The rack header scrolls away before the inspector sticks to the top.
 * At each position the inspector can use only the space below its own top.
 * CSS subtracts the measured save bar and its margin from this distance. */
export function useInspectorRoom(ref: RefObject<HTMLElement | null>, inspecting: boolean, fullscreen: boolean) {
  useLayoutEffect(() => {
    const panel = ref.current
    if (!inspecting || !panel) return
    const screen = panel.closest<HTMLElement>(fullscreen ? '.pb-root' : '.ap-main')
    if (!screen) return
    let frame: number | null = null
    const measure = () => {
      frame = null
      if (getComputedStyle(panel).position !== 'sticky') return
      const top = screen.getBoundingClientRect().top + screen.clientTop
      const offset = Math.max(0, panel.getBoundingClientRect().top - top)
      const room = Math.floor(screen.clientHeight - offset)
      if (room <= 0) panel.style.removeProperty('--pb-inspector-room')
      else panel.style.setProperty('--pb-inspector-room', `${room}px`)
    }
    const schedule = () => {
      if (frame === null) frame = window.requestAnimationFrame(measure)
    }
    measure()
    const sizes = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(schedule)
    sizes?.observe(screen)
    sizes?.observe(panel)
    const rack = panel.closest('.pb-root')
    if (rack) sizes?.observe(rack)
    screen.addEventListener('scroll', schedule, { passive: true })
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame)
      sizes?.disconnect()
      screen.removeEventListener('scroll', schedule)
      panel.style.removeProperty('--pb-inspector-room')
    }
  }, [ref, inspecting, fullscreen])
}

/** Separate the reasons of branches that may stop at the same point. */
export function PreviewBranches({ choices, picked, onPick }: {
  readonly choices: readonly { id: string; label: string; stop: PreviewGateStop }[]
  readonly picked: string | null
  readonly onPick: (id: string) => void
}) {
  return html`
    <div className="pb-preview-branches" role="group" aria-label="미리보기에서 멈춘 연결">
      ${choices.map(({ id, label, stop }) => html`
        <button key=${id} className="pb-btn" type="button" aria-pressed=${id === picked} onClick=${() => onPick(id)}>
          <strong><span aria-hidden="true">${previewStopMark[stop]}</span> ${previewStopLabel[stop]}</strong>
          <span>${label}</span>
        </button>
      `)}
    </div>
  `
}

/** The guide points to the same sockets used by click, keyboard and drag. */
export function WiringGuide({ source, receiver, cable, onFocusJack, onInspect, onDrop, onDismiss }: {
  readonly source: string | null
  readonly receiver: { readonly label: string; readonly compatibility: JackCompatibility } | null
  readonly cable: PatchbayCable | null
  readonly onFocusJack: (direction: 'out' | 'in') => void
  readonly onInspect: () => void
  readonly onDrop: () => void
  readonly onDismiss: () => void
}) {
  const receiverName = receiver?.label ?? (cable === null ? '연결할 수신 잭' : '받는 잭 연결됨')
  const receiverRefusal = receiver !== null && !receiver.compatibility.ok
    ? rejectReasonCode(receiver.compatibility.reason) : null
  return html`
    <div className="pb-wiring-guide" role="region" aria-label="한 가닥 잇기">
      <ol className="pb-guide-path">
        <li aria-current=${source === null && cable === null ? 'step' : undefined}>
          <span>내보냄</span>
          ${source ?? (cable === null ? '신호가 시작되는 잭' : '출발 잭 연결됨')}
        </li>
        <li aria-current=${source !== null && cable === null ? 'step' : undefined}>
          <span>받음</span>
          <div className="pb-guide-receiver" role="status" aria-atomic="true"
            data-compat=${receiver === null ? undefined : receiver.compatibility.ok ? 'yes' : 'no'}>
            <span title=${receiverName}>${receiverName}</span>
            ${receiver !== null && html`<strong title=${receiverRefusal ?? undefined}>
              ${receiverRefusal ?? '연결 가능'}
            </strong>`}
          </div>
        </li>
        <li aria-current=${cable !== null ? 'step' : undefined}>
          <span>통과 조건</span>
          조건을 정하고 미리보기
        </li>
      </ol>
      <div className="pb-deck-actions">
        ${cable !== null
          ? html`<button key="inspect-connection" type="button" className="pb-btn" data-pb-cable-settings-opener="true"
            onClick=${onInspect}>조건과 미리보기 열기</button>`
          : html`<button key="find-jack" type="button" className="pb-btn" onClick=${() => onFocusJack(source === null ? 'out' : 'in')}>
              ${source === null ? '내보냄 잭으로 이동' : '연결 가능한 받음 잭으로 이동'}
            </button>`}
        ${source !== null && html`<button type="button" className="pb-btn pb-btn--quiet" onClick=${onDrop}>케이블 내려놓기</button>`}
        <button type="button" className="pb-btn pb-btn--quiet" onClick=${onDismiss}>안내 닫기</button>
      </div>
    </div>
  `
}

export function TracePicker({ choices, picked, onPick, pickerRef }: {
  readonly choices: readonly { id: string; label: string }[]
  readonly picked: string | null
  readonly onPick: (id: string) => void
  readonly pickerRef: Ref<HTMLSelectElement>
}) {
  return html`
    <div className="pb-trace-picker">
      <label>
        <span>통과 기록을 읽을 저장된 연결</span>
        <select className="pb-dsl-select" value=${picked ?? ''} ref=${pickerRef}
          onChange=${(e: ChangeEvent<HTMLSelectElement>) => { if (e.currentTarget.value) onPick(e.currentTarget.value) }}>
          <option value="" disabled>연결 선택</option>
          ${choices.map(({ id, label }) => html`<option key=${id} value=${id}>${label}</option>`)}
        </select>
      </label>
      ${choices.length === 0 && html`<p role="status">이 범위에 기록을 열 수 있는 저장된 연결이 없습니다.</p>`}
    </div>
  `
}
