import './keeper-prompt-tab.css'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import {
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import type { ProviderInputPart, ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import {
  KeeperProviderInputParts, recordedWireMessages, RUNTIME_CONTEXT_LABELS, type WireMessageRow,
} from './keeper-provider-input-parts'
import { KeeperAutomaticMemoryFormation, type MemoryOpenRequest } from './keeper-reply-memory-formation'
import { KeeperReplyWireOrder, type WireMessageTarget } from './keeper-reply-wire-order'
import { KeeperAutomaticWorldRecall } from './keeper-reply-world-memory'
import { fetchKeeperProviderInputApi, fetchKeeperReplyEvidenceApi } from './keeper-turn-evidence-api'

type EvidenceRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unbound' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'unavailable'; readonly reason: keyof typeof UNAVAILABLE_LABELS }
  | { readonly kind: 'confirmed'; readonly snapshot: ProviderInputSnapshot; readonly replyId?: string }

const UNAVAILABLE_LABELS = {
  unobserved: '이 답변의 생성 요청을 확인할 수 없습니다.',
  storage_failed: '이 답변의 요청 입력을 보관하지 못했습니다.',
  capture_unavailable: '이 답변과 연결된 요청 입력이 보관소에 없습니다.',
} as const

export type ReplyEvidenceTarget =
  | { readonly kind: 'reply'; readonly replyId: string; readonly turnRef: string | null }
  | { readonly kind: 'turn'; readonly turnRef: string | null }
  | { readonly kind: 'pending'; readonly operationId: string; readonly turnRef: string | null }

const DATE_TIME = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'medium' })

const INPUT_LABELS = {
  instructions: '시스템·개발자 지시',
  'private-memory': '자동 기억 포함',
  'world-memory': '공유 기억 포함',
  runtime: '런타임 컨텍스트',
  user: '사용자 대화 입력',
  'user-role': '사용자 역할 메시지',
  assistant: '모델 메시지',
  'tool-result': '도구 결과',
  'tool-schema': '도구 정의',
  other: '기타 메시지',
} as const

type InputKind = keyof typeof INPUT_LABELS

function inputKind(part: ProviderInputPart, snapshot: ProviderInputSnapshot): InputKind {
  if (part.index === snapshot.automaticWorldRecall?.partIndex) return 'world-memory'
  if (part.index === snapshot.automaticMemoryDigest?.partIndex) return 'private-memory'
  if (part.kind === 'system_prompt') return 'instructions'
  if (part.kind === 'tool_schema') return 'tool-schema'
  if (part.origin !== undefined && part.origin !== 'conversation') return 'runtime'
  switch (part.role) {
    case 'system':
    case 'developer': return 'instructions'
    case 'user': return part.origin === 'conversation' ? 'user' : 'user-role'
    case 'assistant': return 'assistant'
    case 'tool': return 'tool-result'
    default: return 'other'
  }
}

function inputOverview(snapshot: ProviderInputSnapshot) {
  const groups = new Map<InputKind, { firstIndex: number; count: number }>()
  const bands: { kind: InputKind; start: number; end: number }[] = []
  const toolResultIndices: number[] = []
  const runtimeInputs: { index: number; label: string }[] = []
  for (const part of snapshot.parts) {
    const kind = inputKind(part, snapshot)
    if (kind === 'tool-result') toolResultIndices.push(part.index)
    if (kind === 'runtime' && part.kind === 'message' && part.origin !== undefined && part.origin !== 'conversation') {
      runtimeInputs.push({ index: part.index, label: RUNTIME_CONTEXT_LABELS[part.origin] })
    }
    const group = groups.get(kind)
    if (group) group.count += 1
    else groups.set(kind, { firstIndex: part.index, count: 1 })
    const previous = bands.at(-1)
    if (previous?.kind === kind) previous.end += 1
    else bands.push({ kind, start: part.index, end: part.index + 1 })
  }
  const count = snapshot.parts.length
  const stops = bands.map(({ kind, start, end }) =>
    `var(--kp-input-${kind}) ${100 * start / count}% ${100 * end / count}%`)
  const bandStyle = bands.length === 1
    ? { backgroundColor: `var(--kp-input-${bands[0]?.kind})` }
    : { backgroundImage: `linear-gradient(to right, ${stops.join(', ')})` }
  return { groups, bandStyle, toolResultIndices, runtimeInputs }
}

function RecordedInputOverview({ snapshot, selectedIndex, wireRows, onOpenInput, onOpenMemory }: {
  readonly snapshot: ProviderInputSnapshot
  readonly selectedIndex: number | undefined
  readonly wireRows?: ReadonlyMap<number, WireMessageRow>
  readonly onOpenInput: (index: number) => void
  readonly onOpenMemory: (index: number) => void
}) {
  const captionId = useId()
  const { groups, bandStyle, toolResultIndices, runtimeInputs } = useMemo(() => inputOverview(snapshot), [snapshot])
  const [showToolResults, setShowToolResults] = useState(false)
  const [showRuntimeInputs, setShowRuntimeInputs] = useState(false)
  if (groups.size === 0) return null
  return html`
    <figure className="kp-reply-input-overview" aria-labelledby=${captionId}>
      <figcaption id=${captionId}>
        <span>제공자 변환 전 입력</span>
        <span className="tnum">${snapshot.parts.length}개 · 저장 순서</span>
      </figcaption>
      <div className="kp-reply-input-band" aria-hidden="true" style=${bandStyle}>
        ${selectedIndex !== undefined && html`<span className="kp-reply-input-cursor" style=${{
          left: `${100 * selectedIndex / snapshot.parts.length}%`,
          width: `${100 / snapshot.parts.length}%`,
        }}></span>`}
      </div>
      <ul className="kp-reply-input-legend" role="list" aria-label="입력 유형별 바로 열기">
        ${Array.from(groups, ([kind, { firstIndex, count }]) => {
          const isMemory = kind === 'private-memory' || kind === 'world-memory'
          const omitted = isMemory && wireRows !== undefined && !wireRows.has(firstIndex)
          const opensMemory = isMemory && !omitted
          const label = omitted
            ? kind === 'private-memory' ? '요청 메시지에서 제외된 자동 기억' : '요청 메시지에서 제외된 공유 기억'
            : INPUT_LABELS[kind]
          const action = !opensMemory ? '열기' : kind === 'private-memory' ? '형성 보기' : '기록 보기'
          return html`
            <li key=${kind}>
              <button type="button" data-kind=${kind}
                aria-current=${selectedIndex === firstIndex ? 'true' : undefined}
                aria-label=${`${label} ${count}개 · 입력 ${String(firstIndex + 1).padStart(2, '0')} ${action}`}
                onClick=${() => (opensMemory ? onOpenMemory : onOpenInput)(firstIndex)}>
                <span aria-hidden="true" className="kp-reply-input-mark"></span>
                <span>${label}</span>
                <span className="tnum">${count}</span>
              </button>
            </li>
          `
        })}
      </ul>
      ${toolResultIndices.length > 1 && html`
        <details className="kp-reply-input-positions" onToggle=${(event: SyntheticEvent) => {
          setShowToolResults((event.currentTarget as HTMLDetailsElement).open)
        }}>
          <summary>개별 도구 결과</summary>
          ${showToolResults && html`
            <ul role="list" aria-label="도구 결과의 저장 위치">
              ${toolResultIndices.map((index) => html`
                <li key=${index}><${InputPosition} index=${index} context="도구 결과" current=${selectedIndex === index}
                  onClick=${() => onOpenInput(index)} /></li>
              `)}
            </ul>
          `}
        </details>
      `}
      ${runtimeInputs.length > 1 && html`
        <details className="kp-reply-input-positions" onToggle=${(event: SyntheticEvent) => {
          setShowRuntimeInputs((event.currentTarget as HTMLDetailsElement).open)
        }}>
          <summary>개별 런타임 입력</summary>
          ${showRuntimeInputs && html`
            <ul role="list" aria-label="런타임 입력의 저장 위치">
              ${runtimeInputs.map(({ index, label }) => html`
                <li key=${index}><${InputPosition} index=${index} context=${label} current=${selectedIndex === index}
                  onClick=${() => onOpenInput(index)} caption=${label} /></li>
              `)}
            </ul>
          `}
        </details>
      `}
    </figure>
  `
}

function EvidenceTime({ instant }: { readonly instant: Date }) {
  if (!Number.isFinite(instant.getTime())) return null
  return html`<time dateTime=${instant.toISOString()}>${DATE_TIME.format(instant)}</time>`
}

interface RecordedReplyProps {
  readonly snapshot: ProviderInputSnapshot
  readonly replyId?: string
  readonly onOpenSourceTurn?: (turnRef: string) => void
}

function InputPosition({ index, context, current, onClick, caption }: {
  readonly index: number
  readonly context?: string
  readonly current?: boolean
  readonly onClick: () => void
  readonly caption?: string
}) {
  const label = `입력 ${String(index + 1).padStart(2, '0')}`
  return html`<button className="kp-reply-evidence-position tnum" type="button" onClick=${onClick}
    aria-label=${context === undefined ? undefined : `${context} · ${label}`}
    aria-current=${current ? 'true' : undefined}>
    ${caption === undefined ? label : `${caption} · ${label}`} <span aria-hidden="true">↘</span>
  </button>`
}

export function KeeperCapturedAutomaticMemory({ snapshot, replyId, onOpenSourceTurn, onOpenInput, memoryRequest, wireRows, onOpenWireRow }: RecordedReplyProps & {
  readonly onOpenInput?: (index: number) => void
  readonly memoryRequest?: MemoryOpenRequest
  readonly wireRows?: ReadonlyMap<number, WireMessageRow>
  readonly onOpenWireRow?: (rowNumber: number, index: number) => void
}) {
  const headingId = useId()
  const { automaticMemoryDigest: digest, automaticWorldRecall: recall, keeper, turnRef, replyRequest } = snapshot
  if (replyRequest === null || (digest === null && recall === null)) return null

  // Only the exact reply can supply the serializer's row mapping. A row
  // establishes ancestry of an input, not that every block survived.
  function position(label: string, index: number) {
    const row = wireRows?.get(index)
    return html`
      ${onOpenInput && html`<${InputPosition} index=${index} context=${label} onClick=${() => onOpenInput(index)} />`}
      ${row && onOpenWireRow && html`<button className="kp-reply-evidence-position tnum" type="button"
        aria-label=${`${label} · 요청 메시지 ${row.number} 보기`}
        onClick=${() => onOpenWireRow(row.number, index)}>요청 메시지 ${row.number} ↗</button>`}
    `
  }

  return html`
    <section className="kp-reply-evidence-memory kpt-automatic-formation" aria-labelledby=${headingId}>
      <h3 id=${headingId}>보관 입력에서 확인한 기억</h3>
      <p className="kpt-formation-note">${wireRows === undefined
        ? '제공자 요청에서 이 입력의 위치를 확인할 수 없습니다.'
        : '기억을 담은 입력이 어느 요청 메시지로 변환됐는지 확인할 수 있습니다.'}
        답변에 영향을 줬는지는 알 수 없습니다.</p>
      ${digest && html`
        <article className="kp-reply-evidence-memory-entry">
          <header>
            <h4>자동 기억</h4>
            <span className="kp-reply-evidence-entry-meta">
              <span className="tnum">${digest.facts.length}개 · 버전 ${digest.snapshotRevision}</span>
              ${position('자동 기억', digest.partIndex)}
            </span>
          </header>
          <${KeeperAutomaticMemoryFormation} capturedReply=${{ keeper, turnRef, replyId, onOpenSourceTurn }} digest=${digest}
            openRequest=${memoryRequest?.index === digest.partIndex ? memoryRequest : undefined} />
        </article>
      `}
      ${recall && html`
        <article className="kp-reply-evidence-memory-entry">
          <header>
            <h4>공유 기억</h4>
            <span className="kp-reply-evidence-entry-meta">
              <span className="tnum">${recall.facts.length}개</span>
              ${position('공유 기억', recall.partIndex)}
            </span>
          </header>
          <${KeeperAutomaticWorldRecall} keeper=${keeper} turnRef=${turnRef} replyId=${replyId} recall=${recall}
            openRequest=${memoryRequest?.index === recall.partIndex ? memoryRequest : undefined} />
        </article>
      `}
    </section>
  `
}

function RecordedModelInputs({
  snapshot, replyId, onOpenSourceTurn, jump, onOpenMemory, onOpenInput, wireRows, onOpenWireRow,
}: RecordedReplyProps & {
  readonly jump: { readonly index: number } | null
  readonly onOpenMemory: (index: number) => void
  readonly onOpenInput: (index: number) => void
  readonly wireRows?: ReadonlyMap<number, WireMessageRow>
  readonly onOpenWireRow?: (rowNumber: number, partIndex: number) => void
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
    summary?.scrollIntoView?.({ block: 'start', behavior: 'instant' })
  }, [jump, open])

  return html`
    <details ref=${container} className="kp-reply-evidence-inputs" onToggle=${(event: SyntheticEvent) => {
      setOpen((event.currentTarget as HTMLDetailsElement).open)
    }}>
      <summary>보관 입력 원문</summary>
      ${open && html`<${KeeperProviderInputParts} snapshot=${snapshot} replyId=${replyId} showReplyEvidence=${true} focusedIndex=${jump?.index}
        onOpenSourceTurn=${onOpenSourceTurn} onOpenMemory=${onOpenMemory} onOpenInput=${onOpenInput}
        wireRows=${wireRows} onOpenWireRow=${onOpenWireRow} />`}
    </details>
  `
}

function RecordedReplyPath({ snapshot, replyId, onOpenSourceTurn }: RecordedReplyProps) {
  const headingId = useId()
  const [selection, setSelection] = useState<
    { readonly kind: 'input' | 'memory'; readonly index: number } | ({ readonly kind: 'wire' } & WireMessageTarget) | null
  >(null)
  const wire = useMemo(() => replyId === undefined ? undefined : recordedWireMessages(snapshot), [replyId, snapshot])
  const openInput = (index: number) => setSelection({ kind: 'input', index })
  const openMemory = (index: number) => setSelection({ kind: 'memory', index })
  const openWireRow = (rowNumber: number, index?: number) => setSelection({ kind: 'wire', rowNumber, index })
  const { automaticMemoryDigest, automaticWorldRecall } = snapshot
  const includedDigest = !wire || (automaticMemoryDigest && wire.byPart.has(automaticMemoryDigest.partIndex))
    ? automaticMemoryDigest : null
  const includedRecall = !wire || (automaticWorldRecall && wire.byPart.has(automaticWorldRecall.partIndex))
    ? automaticWorldRecall : null

  return html`
    <section className="kp-reply-evidence-confirmed" aria-labelledby=${headingId} data-testid="keeper-reply-evidence-confirmed">
      <h3 id=${headingId}>${replyId === undefined ? '턴의 입력 기록' : '이 답변의 입력 기록'}</h3>
      <ol className="kp-reply-evidence-path" role="list">
        <li className="kp-reply-evidence-stop" data-stop="call">
          <section className="kp-reply-evidence-call" aria-label=${replyId === undefined ? '턴에서 관측한 생성 요청' : '이 답변을 생성한 요청'}>
            <div className="kp-reply-evidence-call-time">
              <h4>생성 호출</h4>
              <span>기록 시각 <${EvidenceTime} instant=${new Date(snapshot.capturedAt * 1000)} /></span>
            </div>
            <div className="kp-reply-evidence-model">
              <strong>${snapshot.wire.model}</strong>
              <span>${snapshot.wire.provider}</span>
            </div>
            <details className="kp-reply-evidence-reference">
              <summary>요청 기록</summary>
              <p>전송 직전에 직렬화된 요청 본문을 관측했습니다.</p>
              <dl>
                <dt>요청 노드 ID</dt>
                <dd><code>${snapshot.replyRequest?.nodeId}</code></dd>
                <dt>본문 크기</dt>
                <dd className="tnum">${snapshot.wire.bodyBytes.toLocaleString('ko-KR')} 바이트</dd>
                <dt>본문 SHA-256</dt>
                <dd><code>${snapshot.wire.bodySha256}</code></dd>
              </dl>
            </details>
          </section>
        </li>
        ${wire && html`
          <li className="kp-reply-evidence-stop" data-stop="wire">
            <${KeeperReplyWireOrder} rows=${wire.rows} omitted=${wire.omitted} snapshot=${snapshot}
              target=${selection?.kind === 'wire' ? selection : undefined} selectedIndex=${selection?.index}
              onOpenInput=${openInput} onOpenRow=${openWireRow} />
          </li>
        `}
        ${snapshot.parts.length > 0 && html`
          <li className="kp-reply-evidence-stop" data-stop="overview">
            <${RecordedInputOverview} snapshot=${snapshot} selectedIndex=${selection?.index} wireRows=${wire?.byPart}
              onOpenInput=${openInput} onOpenMemory=${openMemory} />
          </li>
        `}
        ${(includedDigest || includedRecall) && html`
          <li className="kp-reply-evidence-stop" data-stop="memory">
            <${KeeperCapturedAutomaticMemory} snapshot=${{ ...snapshot, automaticMemoryDigest: includedDigest, automaticWorldRecall: includedRecall }}
              replyId=${replyId} onOpenSourceTurn=${onOpenSourceTurn}
              wireRows=${wire?.byPart} onOpenWireRow=${openWireRow}
              onOpenInput=${openInput} memoryRequest=${selection?.kind === 'memory' ? selection : undefined} />
          </li>
        `}
        <li className="kp-reply-evidence-stop" data-stop="inputs">
          <${RecordedModelInputs} snapshot=${snapshot} replyId=${replyId} onOpenSourceTurn=${onOpenSourceTurn}
            jump=${selection?.kind === 'input' ? selection : null} onOpenMemory=${openMemory} onOpenInput=${openInput}
            wireRows=${wire?.byPart} onOpenWireRow=${wire ? openWireRow : undefined} />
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
      return { kind: 'failed', message: '선택한 답변의 턴과 요청 기록이 일치하지 않습니다.' }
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
      return html`<p className="kp-reply-evidence-status" role="status">${journalReplyId === undefined ? '턴의 입력 기록을 확인하는 중…' : '이 답변의 요청 기록을 확인하는 중…'}</p>`
    case 'unbound':
      return html`
        <p className="kp-reply-evidence-status" role="status" data-testid="keeper-reply-evidence-unbound">
          이 턴에서 확인할 수 있는 생성 요청 기록이 없습니다.
        </p>
      `
    case 'unavailable':
      return html`<p className="kp-reply-evidence-status" role="status">${UNAVAILABLE_LABELS[evidence.reason]}</p>`
    case 'failed':
      return html`
        <p className="ap-error" role="alert">입력 기록을 읽지 못했습니다. ${evidence.message}</p>
        <button type="button" className="btn-ghost kp-reply-evidence-retry" onClick=${() => setRetry((n) => n + 1)}>다시 시도</button>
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
      className="kp-companion kp-reply-evidence"
      aria-labelledby=${`${id}-heading`}
      data-testid="keeper-reply-evidence"
      onKeyDown=${(event: ReactKeyboardEvent) => {
        if (isDismissEscape(event)) {
          event.preventDefault()
          onClose()
        }
      }}
    >
      <header className="kp-companion-head">
        <h2 ref=${heading} id=${`${id}-heading`} tabIndex=${-1}>답변의 근거</h2>
        <button type="button" className="btn-ghost" onClick=${onClose}>닫기</button>
      </header>
      <div className="kp-companion-body">
        <figure className="kp-reply-evidence-quote">
          <figcaption>
            <span>답변</span>
            ${replyTime && html`<${EvidenceTime} instant=${replyTime} />`}
          </figcaption>
          <blockquote>${replyPreview}</blockquote>
        </figure>
        ${target.kind === 'pending'
          ? html`<p className="kp-reply-evidence-status" role="status">저장된 답변을 확인하는 중…</p>`
          : html`<${RecordedReplyEvidence} keeperName=${keeperName} target=${target} onOpenSourceTurn=${onOpenSourceTurn} />`}
      </div>
    </aside>
  `
}
