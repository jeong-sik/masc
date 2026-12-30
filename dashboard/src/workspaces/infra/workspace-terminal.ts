import { useCallback, useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import type { KeyboardEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { KeeperSandboxTerminal } from '../keepers/keeper-sandbox-terminal'
import type { Connection, Target, TerminalStatus } from './workspace-pty'
import type { PoolView, WorkspaceGuest } from './workspace-pool'
import './workspace-terminal.css'

const operator = { kind: 'operator' } as const
const keys = [['Ctrl+C', '\x03'], ['Tab', '\t'], ['Esc', '\x1b'], ['Enter', '\r']] as const

type Screen = 'watch' | 'review' | 'shell'

function Shell({ target, leave }: { target: Target; leave: () => void }) {
  const host = useRef<HTMLDivElement>(null)
  const finish = useRef<HTMLButtonElement>(null)
  const channel = useRef<Connection | null>(null)
  const [status, setStatus] = useState<TerminalStatus>({ kind: 'connecting' })
  useLayoutEffect(() => {
    const epoch = currentSessionEpoch()
    let mounted = true
    void import('./workspace-pty').then(({ attach }) => {
      if (!mounted || !host.current || !isEpochCurrent(epoch)) return
      channel.current = attach(host.current, target, setStatus)
    }).catch(() => {
      if (mounted) setStatus({ kind: 'closed', reason: '터미널을 열 수 없습니다. 화면을 새로고침한 뒤 다시 확인하세요.' })
    })
    return () => {
      mounted = false
      channel.current?.dispose()
      channel.current = null
    }
  }, [target])
  const ready = status.kind === 'ready'
  useEffect(() => {
    if (status.kind === 'closed') finish.current?.focus()
  }, [status.kind])
  return html`
    <div className="fc-shell">
      <div className="fc-term-bar">
        <span className="fc-term-mode" data-active=${ready} role="status">
          ${ready ? '직접 입력 중' : status.kind === 'connecting' ? '선택한 VM에 연결 중…' : '입력 연결 종료'}
        </span>
        <button type="button" ref=${finish} className="btn-ghost" onClick=${leave}>
          ${status.kind === 'closed' ? '출력 보기로 돌아가기' : ready ? '연결 종료' : '연결 취소'}
        </button>
      </div>
      ${status.kind === 'closed'
        ? html`<p className="fc-term-note">${status.reason} 입력이 자동으로 다시 전송되지는 않습니다.</p>`
        : html`
          <div className="fc-pty" ref=${host} role="group" aria-label="VM 셸"
            onKeyDown=${(event: KeyboardEvent) => event.stopPropagation()}
            onKeyDownCapture=${(event: KeyboardEvent) => {
              if (event.shiftKey && event.key === 'Escape') {
                event.preventDefault()
                event.stopPropagation()
                finish.current?.focus()
              }
            }}></div>
          <div className="fc-term-bar">
            <div className="fc-shell-keys" role="group" aria-label="터미널 특수 키">
              ${keys.map(([label, data]) => html`<button key=${label} type="button" disabled=${!ready}
                onClick=${() => channel.current?.key(data)}>${label}</button>`)}
            </div>
            <small>연결 중에는 VM이 유지됩니다. Shift+Esc로 종료 버튼에 이동합니다.</small>
          </div>`}
    </div>
  `
}

function unavailable(view: PoolView, guest: WorkspaceGuest, fresh: boolean): string | null {
  const worker = view.worker
  if (!fresh || worker?.state !== 'running' || view.operation?.phase === 'running') {
    return '워커 상태를 다시 확인한 뒤 직접 입력할 수 있습니다.'
  }
  if (!view.source || worker.usage.worker_current !== true || worker.usage.shim_source !== view.source) {
    return '관리 워커 설정에서 서비스와 게스트 버전을 확인하세요.'
  }
  if (worker.usage.scheduler?.capacity.stopping || guest.users === undefined) {
    return '이 VM의 연결 가능 여부가 확인되지 않았습니다.'
  }
  if (guest.terminal) return '이 VM에 이미 운영자 터미널이 연결돼 있습니다.'
  return null
}

interface Props {
  target: Target
  guest: WorkspaceGuest
  view: PoolView
  fresh: boolean
  onClose: () => void
}

function Console({ target, guest, view, fresh, onClose }: Props) {
  const title = useId()
  const viewport = useRef<HTMLDivElement>(null)
  const start = useRef<HTMLButtonElement>(null)
  const cancel = useRef<HTMLButtonElement>(null)
  const [screen, setScreen] = useState<Screen>('watch')
  const blocked = unavailable(view, guest, fresh)
  const leave = useCallback(() => setScreen('watch'), [])
  const previous = useRef(screen)
  useLayoutEffect(() => {
    const visible = window.visualViewport
    const root = viewport.current
    if (!visible || !root) return
    // On phone browsers the software keyboard can cover the layout
    // viewport. Resize the PTY along with the visible part of the screen.
    const fit = () => {
      if (visible.scale !== 1) return
      root.style.setProperty('--fc-height', `${visible.height}px`)
      root.style.setProperty('--fc-top', `${visible.offsetTop}px`)
    }
    fit()
    visible.addEventListener('resize', fit)
    visible.addEventListener('scroll', fit)
    return () => {
      visible.removeEventListener('resize', fit)
      visible.removeEventListener('scroll', fit)
    }
  }, [])
  useEffect(() => {
    if (screen === 'review') cancel.current?.focus()
    if (screen === 'watch' && previous.current !== 'watch') start.current?.focus()
    previous.current = screen
  }, [screen])
  useEffect(() => {
    const epoch = currentSessionEpoch()
    return sessionEpoch.subscribe(next => { if (epoch !== next) onClose() })
  }, [onClose])
  return createPortal(html`
    <div ref=${viewport}>
    <${DialogOverlay} labelledBy=${title} onClose=${screen === 'review' ? leave : onClose}
      overlayClass="fc-term-backdrop" panelClass="fc-term-dialog">
      <header className="fc-term-bar">
        <h2 id=${title}>${target.keeper} · VM 터미널</h2>
        <button type="button" className="btn-ghost" onClick=${onClose} aria-label="터미널 닫기">닫기</button>
        <div className="fc-term-path"><span>${target.worker}</span><span aria-hidden="true">→</span>
          <span>${guest.id ?? target.keeper}</span><code title=${target.generation}>${target.generation.slice(0, 12)}</code>
        </div>
      </header>
      ${screen === 'shell'
        ? html`<${Shell} target=${target} leave=${leave} />`
        : screen === 'review'
          ? html`<section className="fc-term-review" aria-label="직접 입력 확인">
              <h3>${target.keeper}의 실행 중인 VM에서 셸을 열까요?</h3>
              <p>별도 셸에서 같은 작업 디스크를 사용합니다. 파일 변경은 Keeper에게도 반영됩니다.
                실행 중인 작업에 영향을 줄 수 있습니다.</p>
              <p>연결 중에는 VM이 꺼지지 않습니다. 한 번에 한 명만 연결할 수 있고 최대 1시간 동안 유지됩니다.
                명령과 출력은 운영 감사 로그에 저장하지 않습니다.</p>
              ${blocked && html`<p role="alert">${blocked}</p>`}
              <div className="fc-term-buttons">
                <button type="button" ref=${cancel} className="btn-ghost" onClick=${leave}>취소</button>
                <button type="button" className="btn-primary" disabled=${!!blocked}
                  onClick=${() => { if (!blocked) setScreen('shell') }}>이 VM에서 입력 허용</button>
              </div>
            </section>`
          : html`
              <div className="fc-term-bar">
                <span className="fc-term-mode">읽기 전용</span>
                <button type="button" ref=${start} className="btn-primary" disabled=${!!blocked}
                  onClick=${() => setScreen('review')}>직접 입력</button>
              </div>
              <p className="fc-term-note">Keeper가 실행한 명령의 출력입니다. 이전 VM의 기록이 포함될 수 있습니다.
                ${blocked && html`<strong>${blocked}</strong>`}</p>
              <${KeeperSandboxTerminal} keeperName=${target.keeper} ownership=${operator} inVmDialog=${true} />
            `}
    </${DialogOverlay}>
    </div>`, document.body)
}

export function TerminalButton({ view, guest, fresh }: {
  view: PoolView; guest: WorkspaceGuest; fresh: boolean
}) {
  const [selected, setSelected] = useState<Target | null>(null)
  const close = useCallback(() => setSelected(null), [])
  const worker = view.worker
  if (worker?.state !== 'running' || guest.state !== 'running' || !guest.generation || !guest.operator_console) return null
  const generation = guest.generation
  const matches = selected && selected.revision === view.revision && selected.generation === generation
    && selected.keeper === guest.keeper && selected.worker === worker.name
  return html`
    <button type="button" className="fc-terminal-open" aria-haspopup="dialog"
      aria-label=${`${guest.keeper} VM 터미널 열기`} onClick=${() => setSelected({
        worker: worker.name, keeper: guest.keeper, generation, revision: view.revision,
      })}>
      <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true" fill="none" stroke="currentColor"
        strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
        <rect x="1" y="2" width="14" height="12" rx="2" /><path d="m4 6 2 2-2 2m4.5 0h3" />
      </svg>터미널
    </button>
    ${matches && html`<${Console} target=${selected} view=${view} guest=${guest} fresh=${fresh} onClose=${close} />`}
  `
}
