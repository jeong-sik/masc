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

export function KeeperCapturedAutomaticMemory({ snapshot, onOpenSourceTurn }: RecordedReplyProps) {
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
            <span class="tnum">${digest.facts.length}개 · 스냅샷 버전 ${digest.snapshotRevision}</span>
          </header>
          <${KeeperAutomaticMemoryFormation} capturedReply=${{ keeper, turnRef, onOpenSourceTurn }} digest=${digest} />
        </article>
      `}
      ${recall && html`
        <article class="kp-reply-evidence-memory-entry">
          <header>
            <h4>월드 메모리</h4>
            <span class="tnum">${recall.facts.length}개</span>
          </header>
          <${KeeperAutomaticWorldRecall} keeper=${keeper} turnRef=${turnRef} recall=${recall} />
        </article>
      `}
    </section>
  `
}

function RecordedModelInputs({ snapshot, onOpenSourceTurn }: RecordedReplyProps) {
  const [open, setOpen] = useState(false)
  return html`
    <details class="kp-reply-evidence-inputs" onToggle=${(event: Event) => {
      setOpen((event.currentTarget as HTMLDetailsElement).open)
    }}>
      <summary>모델 입력 전체 <span class="tnum">${snapshot.parts.length}개</span></summary>
      ${open && html`<${KeeperProviderInputParts} snapshot=${snapshot} showReplyEvidence=${true}
        onOpenSourceTurn=${onOpenSourceTurn} />`}
    </details>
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
        ${evidence.kind === 'loading' && html`<p class="kp-reply-evidence-status" role="status">답변에 연결된 입력을 확인하는 중…</p>`}
        ${evidence.kind === 'unbound' && html`
          <p class="kp-reply-evidence-status" role="status" data-testid="keeper-reply-evidence-unbound">
            이 답변을 생성한 호출에 연결된 입력 기록이 없어요.
          </p>
        `}
        ${evidence.kind === 'failed' && html`
          <p class="ap-error" role="alert">입력 기록을 읽지 못했어요. ${evidence.message}</p>
          <button type="button" class="btn-ghost kp-reply-evidence-retry" onClick=${() => setRetry((n) => n + 1)}>다시 시도</button>
        `}
        ${evidence.kind === 'confirmed' && html`
          <div class="kp-reply-evidence-confirmed" data-testid="keeper-reply-evidence-confirmed">
            <section class="kp-reply-evidence-call" aria-label="답변을 생성한 모델 호출">
              <div class="kp-reply-evidence-call-time">
                <h3>모델 입력 기록</h3>
                <${EvidenceTime} instant=${new Date(evidence.snapshot.capturedAt * 1000)} />
              </div>
              <div class="kp-reply-evidence-model">
                <strong>${evidence.snapshot.wire.model}</strong>
                <span>${evidence.snapshot.wire.provider}</span>
              </div>
              <details class="kp-reply-evidence-reference">
                <summary>호출 참조</summary>
                <code>${evidence.snapshot.replyRequest?.nodeId}</code>
              </details>
            </section>
            <${KeeperCapturedAutomaticMemory} snapshot=${evidence.snapshot} onOpenSourceTurn=${onOpenSourceTurn} />
            <${RecordedModelInputs} key=${evidence.snapshot.wire.bodySha256} snapshot=${evidence.snapshot}
              onOpenSourceTurn=${onOpenSourceTurn}
            />
          </div>
        `}
      </div>
    </aside>
  `
}
