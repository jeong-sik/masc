import './keeper-prompt-tab.css'
import { html } from 'htm/preact'
import { useEffect, useId, useRef, useState } from 'preact/hooks'
import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { KeeperProviderInputParts } from './keeper-provider-input-parts'
import { KeeperAutomaticMemoryFormation } from './keeper-reply-memory-formation'
import { KeeperAutomaticWorldRecall } from './keeper-reply-world-memory'
import { fetchKeeperProviderInputApi, fetchKeeperReplyEvidenceApi } from './keepers-api'

type EvidenceRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unbound' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'unavailable'; readonly reason: keyof typeof UNAVAILABLE_LABELS }
  | { readonly kind: 'confirmed'; readonly snapshot: ProviderInputSnapshot; readonly replyId?: string }

const UNAVAILABLE_LABELS = {
  unobserved: '이 답변의 생성 요청을 확인할 수 없어요.',
  storage_failed: '이 답변의 요청 입력을 보관하지 못했어요.',
  capture_unavailable: '이 답변과 연결된 요청 입력이 보관소에 없어요.',
} as const

export type ReplyEvidenceTarget =
  | { readonly kind: 'reply'; readonly replyId: string; readonly turnRef: string | null }
  | { readonly kind: 'turn'; readonly turnRef: string | null }
  | { readonly kind: 'pending'; readonly operationId: string; readonly turnRef: string | null }

const DATE_TIME = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'medium' })

function EvidenceTime({ instant }: { readonly instant: Date }) {
  if (!Number.isFinite(instant.getTime())) return null
  return html`<time datetime=${instant.toISOString()}>${DATE_TIME.format(instant)}</time>`
}

interface RecordedReplyProps {
  readonly snapshot: ProviderInputSnapshot
  readonly replyId?: string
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

export function KeeperCapturedAutomaticMemory({ snapshot, replyId, onOpenSourceTurn, onOpenInput }: RecordedReplyProps & {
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
          <${KeeperAutomaticMemoryFormation} capturedReply=${{ keeper, turnRef, replyId, onOpenSourceTurn }} digest=${digest} />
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
          <${KeeperAutomaticWorldRecall} keeper=${keeper} turnRef=${turnRef} replyId=${replyId} recall=${recall} />
        </article>
      `}
    </section>
  `
}

function RecordedModelInputs({ snapshot, replyId, onOpenSourceTurn, jump }: RecordedReplyProps & {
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
      ${open && html`<${KeeperProviderInputParts} snapshot=${snapshot} replyId=${replyId} showReplyEvidence=${true}
        onOpenSourceTurn=${onOpenSourceTurn} />`}
    </details>
  `
}

function RecordedReplyPath({ snapshot, replyId, onOpenSourceTurn }: RecordedReplyProps) {
  const headingId = useId()
  const [jump, setJump] = useState<{ readonly index: number } | null>(null)
  const openInput = (index: number) => setJump({ index })
  const toolResults = snapshot.parts.filter((part) => part.kind === 'message' && part.role === 'tool')
  const hasAutomaticMemory = snapshot.automaticMemoryDigest !== null || snapshot.automaticWorldRecall !== null

  return html`
    <section class="kp-reply-evidence-confirmed" aria-labelledby=${headingId} data-testid="keeper-reply-evidence-confirmed">
      <h3 id=${headingId}>${replyId === undefined ? '턴의 요청과 입력' : '이 답변의 요청과 입력'}</h3>
      <ol class="kp-reply-evidence-path" role="list">
        <li class="kp-reply-evidence-stop" data-stop="call">
          <section class="kp-reply-evidence-call" aria-label=${replyId === undefined ? '턴에서 관측한 생성 요청' : '이 답변을 생성한 요청'}>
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
            <${KeeperCapturedAutomaticMemory} snapshot=${snapshot} replyId=${replyId} onOpenSourceTurn=${onOpenSourceTurn} onOpenInput=${openInput} />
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
          <${RecordedModelInputs} snapshot=${snapshot} replyId=${replyId} onOpenSourceTurn=${onOpenSourceTurn} jump=${jump} />
        </li>
      </ol>
    </section>
  `
}

async function readReplyEvidence(
  keeperName: string,
  turnRef: string | null,
  journalReplyId: string | undefined,
  signal: AbortSignal,
): Promise<EvidenceRead> {
  if (journalReplyId !== undefined) {
    const result = await fetchKeeperReplyEvidenceApi(keeperName, journalReplyId, signal)
    if (!result.ok) return result.error.kind === 'not_found'
      ? { kind: 'unbound' } : { kind: 'failed', message: result.error.message }
    const evidence = result.value
    if (evidence.turnRef !== null && turnRef !== null && evidence.turnRef !== turnRef) {
      return { kind: 'failed', message: '선택한 답변의 턴과 요청 기록이 일치하지 않아요.' }
    }
    if (evidence.status === 'captured') {
      return { kind: 'confirmed', snapshot: evidence.snapshot, replyId: journalReplyId }
    }
    if (evidence.status !== 'legacy') return { kind: 'unavailable', reason: evidence.status }
    turnRef = evidence.turnRef
  }
  if (turnRef === null || signal.aborted) return { kind: 'unbound' }
  const result = await fetchKeeperProviderInputApi(keeperName, turnRef, signal)
  if (!result.ok) return result.error.kind === 'not_found'
    ? { kind: 'unbound' } : { kind: 'failed', message: result.error.message }
  return result.value.replyRequest === null
    ? { kind: 'unbound' } : { kind: 'confirmed', snapshot: result.value }
}

function RecordedReplyEvidence({
  keeperName, target, onOpenSourceTurn,
}: {
  readonly keeperName: string
  readonly target: Exclude<ReplyEvidenceTarget, { kind: 'pending' }>
  readonly onOpenSourceTurn?: (turnRef: string) => void
}) {
  const { turnRef } = target
  const journalReplyId = target.kind === 'reply' ? target.replyId : undefined
  const [retry, setRetry] = useState(0)
  const [evidence, setEvidence] = useState<EvidenceRead>(() => turnRef === null && journalReplyId === undefined
    ? { kind: 'unbound' }
    : { kind: 'loading' })

  useEffect(() => {
    if (turnRef === null && journalReplyId === undefined) return
    const controller = new AbortController()
    setEvidence({ kind: 'loading' })
    void readReplyEvidence(keeperName, turnRef, journalReplyId, controller.signal).then((result) => {
      if (!controller.signal.aborted) setEvidence(result)
    })
    return () => controller.abort()
  }, [keeperName, turnRef, journalReplyId, retry])

  switch (evidence.kind) {
    case 'loading':
      return html`<p class="kp-reply-evidence-status" role="status">${journalReplyId === undefined ? '턴의 입력 기록을 확인하는 중…' : '이 답변의 요청 기록을 확인하는 중…'}</p>`
    case 'unbound':
      return html`
        <p class="kp-reply-evidence-status" role="status" data-testid="keeper-reply-evidence-unbound">
          이 턴에서 확인할 수 있는 생성 요청 기록이 없어요.
        </p>
      `
    case 'unavailable':
      return html`<p class="kp-reply-evidence-status" role="status">${UNAVAILABLE_LABELS[evidence.reason]}</p>`
    case 'failed':
      return html`
        <p class="ap-error" role="alert">입력 기록을 읽지 못했어요. ${evidence.message}</p>
        <button type="button" class="btn-ghost kp-reply-evidence-retry" onClick=${() => setRetry((n) => n + 1)}>다시 시도</button>
      `
    case 'confirmed':
      return html`<${RecordedReplyPath} snapshot=${evidence.snapshot} replyId=${evidence.replyId} onOpenSourceTurn=${onOpenSourceTurn} />`
  }
}

export function KeeperReplyEvidence({
  id,
  keeperName,
  target,
  replyPreview,
  replyTime,
  onClose,
  onOpenSourceTurn,
}: {
  readonly id: string
  readonly keeperName: string
  readonly target: ReplyEvidenceTarget
  readonly replyPreview: string
  readonly replyTime: Date | null
  readonly onClose: () => void
  readonly onOpenSourceTurn?: (turnRef: string) => void
}) {
  const heading = useRef<HTMLHeadingElement>(null)

  useEffect(() => {
    heading.current?.focus()
  }, [])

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
        ${target.kind === 'pending'
          ? html`<p class="kp-reply-evidence-status" role="status">저장된 답변을 확인하는 중…</p>`
          : html`<${RecordedReplyEvidence} keeperName=${keeperName} target=${target} onOpenSourceTurn=${onOpenSourceTurn} />`}
      </div>
    </aside>
  `
}
