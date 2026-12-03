import './keeper-prompt-tab.css'
import { html } from 'htm/preact'
import { useEffect, useId, useRef, useState } from 'preact/hooks'
import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { KeeperProviderInputParts } from './keeper-provider-input-parts'
import { KeeperAutomaticMemoryFormation } from './keeper-reply-memory-formation'
import { KeeperAutomaticWorldRecall } from './keeper-reply-world-memory'
import { fetchKeeperProviderInputApi } from './keepers-api'

type EvidenceRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unbound' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'confirmed'; readonly snapshot: ProviderInputSnapshot }

const DATE_TIME = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'medium' })

function EvidenceTime({ instant }: { readonly instant: Date }) {
  if (!Number.isFinite(instant.getTime())) return null
  return html`<time datetime=${instant.toISOString()}>${DATE_TIME.format(instant)}</time>`
}

interface RecordedReplyProps {
  readonly snapshot: ProviderInputSnapshot
  readonly onOpenSourceTurn?: (turnRef: string) => void
}

function InputPosition({ index, context, onClick }: {
  readonly index: number
  readonly context?: string
  readonly onClick: () => void
}) {
  const label = `입력 ${String(index + 1).padStart(2, '0')}`
  return html`<button class="kp-reply-evidence-position tnum" type="button" onClick=${onClick}
    aria-label=${context === undefined ? undefined : `${context} · ${label}`}>
    ${label} <span aria-hidden="true">↘</span>
  </button>`
}

export function KeeperCapturedAutomaticMemory({ snapshot, onOpenSourceTurn, onOpenInput }: RecordedReplyProps & {
  readonly onOpenInput?: (index: number) => void
}) {
  const headingId = useId()
  const { automaticMemoryDigest: digest, automaticWorldRecall: recall, keeper, turnRef, replyRequest } = snapshot
  if (replyRequest === null || (digest === null && recall === null)) return null

  return html`
    <section class="kp-reply-evidence-memory kpt-automatic-formation" aria-labelledby=${headingId}>
      <h3 id=${headingId}>모델 입력에 포함된 기억</h3>
      ${digest && html`
        <article class="kp-reply-evidence-memory-entry">
          <header>
            <h4>자동 기억</h4>
            <span class="kp-reply-evidence-entry-meta">
              <span class="tnum">${digest.facts.length}개 · 버전 ${digest.snapshotRevision}</span>
              ${onOpenInput && html`<${InputPosition} index=${digest.partIndex} context="자동 기억"
                onClick=${() => onOpenInput(digest.partIndex)} />`}
            </span>
          </header>
          <${KeeperAutomaticMemoryFormation} capturedReply=${{ keeper, turnRef, onOpenSourceTurn }} digest=${digest} />
        </article>
      `}
      ${recall && html`
        <article class="kp-reply-evidence-memory-entry">
          <header>
            <h4>월드 메모리</h4>
            <span class="kp-reply-evidence-entry-meta">
              <span class="tnum">${recall.facts.length}개</span>
              ${onOpenInput && html`<${InputPosition} index=${recall.partIndex} context="월드 메모리"
                onClick=${() => onOpenInput(recall.partIndex)} />`}
            </span>
          </header>
          <${KeeperAutomaticWorldRecall} keeper=${keeper} turnRef=${turnRef} recall=${recall} />
        </article>
      `}
    </section>
  `
}

function RecordedModelInputs({ snapshot, onOpenSourceTurn, jump }: RecordedReplyProps & {
  readonly jump: { readonly index: number } | null
}) {
  const container = useRef<HTMLDetailsElement>(null)
  const reached = useRef<typeof jump>(null)
  const [open, setOpen] = useState(false)
  useEffect(() => {
    if (jump === null || !container.current) return
    container.current.open = true
    setOpen(true)
  }, [jump])
  useEffect(() => {
    if (jump === null || !open || reached.current === jump) return
    const part = container.current?.querySelector<HTMLDetailsElement>(`details[data-provider-part-index="${jump.index}"]`)
    if (!part) return
    reached.current = jump
    part.open = true
    const summary = part.querySelector('summary')
    summary?.focus({ preventScroll: true })
    summary?.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
  }, [jump, open])

  return html`
    <details ref=${container} class="kp-reply-evidence-inputs" onToggle=${(event: Event) => {
      setOpen((event.currentTarget as HTMLDetailsElement).open)
    }}>
      <summary>저장된 모델 입력 <span class="tnum">${snapshot.parts.length}개</span></summary>
      ${open && html`<${KeeperProviderInputParts} snapshot=${snapshot} showReplyEvidence=${true}
        onOpenSourceTurn=${onOpenSourceTurn} />`}
    </details>
  `
}

function RecordedReplyPath({ snapshot, onOpenSourceTurn }: RecordedReplyProps) {
  const headingId = useId()
  const [jump, setJump] = useState<{ readonly index: number } | null>(null)
  const openInput = (index: number) => setJump({ index })
  const toolResults = snapshot.parts.filter((part) => part.kind === 'message' && part.role === 'tool')
  const hasAutomaticMemory = snapshot.automaticMemoryDigest !== null || snapshot.automaticWorldRecall !== null

  return html`
    <section class="kp-reply-evidence-confirmed" aria-labelledby=${headingId} data-testid="keeper-reply-evidence-confirmed">
      <h3 id=${headingId}>턴의 요청과 입력</h3>
      <ol class="kp-reply-evidence-path" role="list">
        <li class="kp-reply-evidence-stop" data-stop="call">
          <section class="kp-reply-evidence-call" aria-label="턴에서 관측한 생성 요청">
            <div class="kp-reply-evidence-call-time">
              <h4>생성 호출</h4>
              <span>기록 시각 <${EvidenceTime} instant=${new Date(snapshot.capturedAt * 1000)} /></span>
            </div>
            <div class="kp-reply-evidence-model">
              <strong>${snapshot.wire.model}</strong>
              <span>${snapshot.wire.provider}</span>
            </div>
            <details class="kp-reply-evidence-reference">
              <summary>요청 기록</summary>
              <p>전송 직전에 직렬화된 요청 본문을 관측했습니다.</p>
              <dl>
                <dt>요청 노드 ID</dt>
                <dd><code>${snapshot.replyRequest?.nodeId}</code></dd>
                <dt>본문 크기</dt>
                <dd class="tnum">${snapshot.wire.bodyBytes.toLocaleString('ko-KR')} 바이트</dd>
                <dt>본문 SHA-256</dt>
                <dd><code>${snapshot.wire.bodySha256}</code></dd>
              </dl>
            </details>
          </section>
        </li>
        ${hasAutomaticMemory && html`
          <li class="kp-reply-evidence-stop" data-stop="memory">
            <${KeeperCapturedAutomaticMemory} snapshot=${snapshot} onOpenSourceTurn=${onOpenSourceTurn} onOpenInput=${openInput} />
          </li>
        `}
        ${toolResults.length > 0 && html`
          <li class="kp-reply-evidence-stop" data-stop="tool">
            <h4>도구 결과 <span class="tnum kp-reply-evidence-count">${toolResults.length}개</span></h4>
            <div class="kp-reply-evidence-positions">
              ${toolResults.map(({ index }) => html`
                <${InputPosition} key=${index} index=${index} onClick=${() => openInput(index)} />
              `)}
            </div>
          </li>
        `}
        <li class="kp-reply-evidence-stop" data-stop="inputs">
          <${RecordedModelInputs} snapshot=${snapshot} onOpenSourceTurn=${onOpenSourceTurn} jump=${jump} />
        </li>
      </ol>
    </section>
  `
}

export function KeeperReplyEvidence({
  id,
  keeperName,
  turnRef,
  replyPreview,
  replyTime,
  onClose,
  onOpenSourceTurn,
}: {
  readonly id: string
  readonly keeperName: string
  readonly turnRef: string | null
  readonly replyPreview: string
  readonly replyTime: Date | null
  readonly onClose: () => void
  readonly onOpenSourceTurn?: (turnRef: string) => void
}) {
  const heading = useRef<HTMLHeadingElement>(null)
  const [retry, setRetry] = useState(0)
  const [evidence, setEvidence] = useState<EvidenceRead>(() => turnRef === null
    ? { kind: 'unbound' }
    : { kind: 'loading' })

  useEffect(() => {
    heading.current?.focus()
  }, [])

  useEffect(() => {
    if (turnRef === null) return
    const controller = new AbortController()
    setEvidence({ kind: 'loading' })
    void fetchKeeperProviderInputApi(keeperName, turnRef, controller.signal).then((result) => {
      if (controller.signal.aborted) return
      if (result.ok) {
        setEvidence(result.value.replyRequest === null
          ? { kind: 'unbound' }
          : { kind: 'confirmed', snapshot: result.value })
      } else if (result.error.kind === 'not_found') {
        setEvidence({ kind: 'unbound' })
      } else {
        setEvidence({ kind: 'failed', message: result.error.message })
      }
    })
    return () => controller.abort()
  }, [keeperName, turnRef, retry])

  return html`
    <aside
      id=${id}
      class="kp-companion kp-reply-evidence"
      aria-labelledby=${`${id}-heading`}
      data-testid="keeper-reply-evidence"
      onKeyDown=${(event: KeyboardEvent) => {
        if (event.key === 'Escape' && !event.defaultPrevented) {
          event.preventDefault()
          onClose()
        }
      }}
    >
      <header class="kp-companion-head">
        <h2 ref=${heading} id=${`${id}-heading`} tabIndex=${-1}>답변의 근거</h2>
        <button type="button" class="btn-ghost" onClick=${onClose}>닫기</button>
      </header>
      <div class="kp-companion-body">
        <figure class="kp-reply-evidence-quote">
          <figcaption>
            <span>답변</span>
            ${replyTime && html`<${EvidenceTime} instant=${replyTime} />`}
          </figcaption>
          <blockquote>${replyPreview}</blockquote>
        </figure>
        ${evidence.kind === 'loading' && html`<p class="kp-reply-evidence-status" role="status">턴의 입력 기록을 확인하는 중…</p>`}
        ${evidence.kind === 'unbound' && html`
          <p class="kp-reply-evidence-status" role="status" data-testid="keeper-reply-evidence-unbound">
            이 턴에서 확인할 수 있는 생성 요청 기록이 없어요.
          </p>
        `}
        ${evidence.kind === 'failed' && html`
          <p class="ap-error" role="alert">입력 기록을 읽지 못했어요. ${evidence.message}</p>
          <button type="button" class="btn-ghost kp-reply-evidence-retry" onClick=${() => setRetry((n) => n + 1)}>다시 시도</button>
        `}
        ${evidence.kind === 'confirmed' && html`
          <${RecordedReplyPath} key=${evidence.snapshot.turnRef} snapshot=${evidence.snapshot} onOpenSourceTurn=${onOpenSourceTurn} />
        `}
      </div>
    </aside>
  `
}
