import './keeper-prompt-tab.css'
import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { KeeperProviderInputParts } from './keeper-provider-input-parts'
import { fetchKeeperProviderInputApi } from './keepers-api'

type EvidenceRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unbound' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'confirmed'; readonly snapshot: ProviderInputSnapshot }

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
  readonly replyTime: string | null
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
          ${replyTime && html`<figcaption><time>${replyTime}</time></figcaption>`}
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
          <section class="kp-reply-evidence-call" data-testid="keeper-reply-evidence-confirmed" aria-label="답변을 생성한 모델 호출">
            <h3>생성 호출</h3>
            <div class="kp-reply-evidence-model">
              <strong>${evidence.snapshot.wire.model}</strong>
              <span>${evidence.snapshot.wire.provider}</span>
            </div>
            <details class="kp-reply-evidence-reference">
              <summary>호출 참조</summary>
              <code>${evidence.snapshot.replyRequest?.nodeId}</code>
            </details>
            <div class="kp-reply-evidence-input-head">
              <h3>모델 입력 기록</h3>
              <span class="tnum">${evidence.snapshot.parts.length}개</span>
            </div>
            <${KeeperProviderInputParts}
              key=${evidence.snapshot.wire.bodySha256}
              snapshot=${evidence.snapshot}
              showMemoryFormation=${true}
              onOpenSourceTurn=${onOpenSourceTurn}
            />
          </section>
        `}
      </div>
    </aside>
  `
}
