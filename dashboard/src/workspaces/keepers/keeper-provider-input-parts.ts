import { html } from '../../lib/html'
import { useEffect, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import type { ProviderInputMessageOrigin, ProviderInputPart, ProviderInputSnapshot, ReplyProviderInputPart } from '../../api/dashboard-provider-input'
import { fetchKeeperProviderInputPartApi, fetchKeeperReplyEvidencePartApi } from './keeper-turn-evidence-api'
import { KeeperInputPartContent } from './keeper-input-part-content'

type PartText =
  | { readonly kind: 'loading' }
  | ({ readonly kind: 'text' } & ReplyProviderInputPart)
  | { readonly kind: 'failed'; readonly why: string }

export const RUNTIME_CONTEXT_LABELS: Record<Exclude<ProviderInputMessageOrigin, 'conversation'>, string> = {
  system_context: '시스템 컨텍스트',
  historical_system_context: '이전 시스템 컨텍스트',
  recovery_instruction: '복구 지시',
  tool_result_followup: '도구 실행 후속 지시',
  agent_instruction: '에이전트 지시',
  outside_context: '대화 외부 컨텍스트',
}

function PartReadStatus({ state, onRead }: { readonly state: PartText | undefined; readonly onRead: () => void }) {
  if (state?.kind === 'loading') return html`<p className="kpt-note" role="status">불러오는 중…</p>`
  if (state?.kind !== 'failed') return null
  return html`
    <div className="ap-error">
      <span role="alert">읽지 못했습니다: ${state.why}</span>
      <button className="btn-ghost" type="button" onClick=${onRead}>다시 시도</button>
    </div>
  `
}

function RawSystemContext({ state, onRead }: { readonly state: PartText | undefined; readonly onRead: () => void }) {
  const [open, setOpen] = useState(false)
  return html`
    <div className="kpt-input-readable">
      <details className="kpt-input-original" onToggle=${(event: SyntheticEvent) => {
        const isOpen = (event.currentTarget as HTMLDetailsElement).open
        setOpen(isOpen)
        if (isOpen) onRead()
      }}>
        <summary>전체 시스템 컨텍스트</summary>
        ${open && html`
          <${PartReadStatus} state=${state} onRead=${onRead} />
          ${state?.kind === 'text' && html`<pre className="mono kpt-pre">${state.text}</pre>`}
        `}
      </details>
    </div>
  `
}

export function providerInputPartLabel(part: ProviderInputPart): string {
  switch (part.kind) {
    case 'system_prompt':
      return '시스템 프롬프트'
    case 'tool_schema':
      return `도구 정의 · ${part.name}`
    case 'message':
      if (part.origin !== undefined && part.origin !== 'conversation') return RUNTIME_CONTEXT_LABELS[part.origin]
      switch (part.role) {
        case 'system': return '시스템 메시지'
        case 'developer': return '개발자 메시지'
        case 'user': return part.origin === 'conversation' ? '사용자 대화 입력' : '사용자 역할 메시지'
        case 'assistant': return '모델 메시지'
        case 'tool': return '도구 결과'
        default: return `메시지 · ${part.role}`
      }
  }
}

export type WireMessageRow = {
  readonly number: number
  readonly parts: readonly Extract<ProviderInputPart, { kind: 'message' }>[]
  /** Other rows emitted by the same archived Tool occurrence. */
  readonly split?: readonly number[]
}

export function recordedWireMessages({ parts, wireMessageRows }: ProviderInputSnapshot) {
  if (wireMessageRows === undefined) return undefined
  const messages = parts.filter((part) => part.kind === 'message')
  const byPart = new Map<number, WireMessageRow>()
  const splits = new Map<number, number[]>()
  const rows = wireMessageRows.map((indexes, rowIndex): WireMessageRow => {
    const row = { number: rowIndex + 1, parts: indexes.map((index) => messages[index]!) }
    for (const part of row.parts) {
      if (!byPart.has(part.index)) byPart.set(part.index, row)
      else {
        const more = splits.get(part.index) ?? []
        more.push(row.number)
        splits.set(part.index, more)
      }
    }
    return row
  })
  for (const [index, split] of splits) byPart.set(index, { ...byPart.get(index)!, split })
  return { rows, byPart, omitted: messages.length - byPart.size }
}

function WireMessagePlacement({ row, index, onOpenInput, onOpenRow }: {
  readonly row: WireMessageRow | null | undefined
  readonly index: number
  readonly onOpenInput: (index: number) => void
  readonly onOpenRow?: (rowNumber: number, partIndex: number) => void
}) {
  return html`
    <div className="kpt-wire-placement">
      <p>직렬화 위치</p>
      ${row === undefined ? html`<span>이 요청의 위치 기록 없음</span>`
        : row === null ? html`<span>요청 메시지에 포함되지 않음</span>`
        : html`
          <div className="kpt-wire-row">
            ${[row.number, ...(row.split ?? [])].map(number => onOpenRow ? html`
              <button type="button" className="kp-reply-evidence-position tnum" key=${number}
                onClick=${() => onOpenRow(number, index)}>요청 메시지 ${String(number).padStart(2, '0')}에서 보기</button>
            ` : html`<span className="kpt-wire-row-number tnum" key=${number}>요청 메시지 ${String(number).padStart(2, '0')}</span>`)}
            ${row.split ? html`<span>도구 결과가 여러 메시지로 나뉨</span>`
              : row.parts.length === 1 ? html`<span>이 입력만 포함</span>` : html`
              <span className="kpt-wire-row-sources">
                <span>다른 입력과 합쳐짐</span>
                ${row.parts.filter((part) => part.index !== index).map((part) => {
                  const label = `입력 ${String(part.index + 1).padStart(2, '0')}`
                  return html`
                    <button type="button" key=${part.index} className="kp-reply-evidence-position tnum"
                      aria-label=${`${label} · ${providerInputPartLabel(part)} 열기`}
                      onClick=${() => onOpenInput(part.index)}>${label}</button>
                  `
                })}
              </span>
            `}
          </div>
        `}
    </div>
  `
}

export function KeeperProviderInputParts({
  snapshot, showReplyEvidence = false, replyId, onOpenSourceTurn, onOpenMemory, onOpenInput,
  focusedIndex, wireRows, onOpenWireRow,
}: {
  readonly snapshot: ProviderInputSnapshot
  readonly showReplyEvidence?: boolean
  readonly replyId?: string
  readonly onOpenSourceTurn?: (turnRef: string) => void
  readonly onOpenMemory?: (index: number) => void
  readonly onOpenInput?: (index: number) => void
  readonly focusedIndex?: number
  readonly wireRows?: ReadonlyMap<number, WireMessageRow>
  readonly onOpenWireRow?: (rowNumber: number, partIndex: number) => void
}) {
  const inFlight = useRef(new Map<number, AbortController>())
  const focusedSummary = useRef<HTMLElement>(null)
  const [texts, setTexts] = useState<ReadonlyMap<number, PartText>>(new Map())
  const [openPartIndices, setOpenPartIndices] = useState<ReadonlySet<number>>(new Set())
  const capturedReply = showReplyEvidence && snapshot.replyRequest !== null
    ? { keeper: snapshot.keeper, turnRef: snapshot.turnRef, replyId, onOpenSourceTurn }
    : undefined
  const automaticMemory = capturedReply ? snapshot.automaticMemoryDigest : null
  const automaticWorld = capturedReply ? snapshot.automaticWorldRecall : null
  useEffect(() => () => {
    for (const controller of inFlight.current.values()) controller.abort()
  }, [])
  const focusedText = focusedIndex === undefined ? undefined : texts.get(focusedIndex)
  useLayoutEffect(() => {
    const summary = focusedSummary.current
    if (focusedText?.kind === 'text' && summary !== null && summary === document.activeElement) {
      summary.scrollIntoView?.({ block: 'start', behavior: 'instant' })
    }
  }, [focusedText])

  const loadPart = async (part: ProviderInputPart) => {
    if (inFlight.current.has(part.index) || texts.get(part.index)?.kind === 'text') return
    const controller = new AbortController()
    inFlight.current.set(part.index, controller)
    setTexts((current) => new Map(current).set(part.index, { kind: 'loading' }))
    const result = replyId !== undefined
      ? await fetchKeeperReplyEvidencePartApi(snapshot.keeper, replyId, snapshot.turnRef, part, controller.signal)
      : await (capturedReply && part.kind === 'message' && part.role === 'tool'
        ? fetchKeeperProviderInputPartApi(snapshot.keeper, snapshot.turnRef, part, controller.signal, true)
        : fetchKeeperProviderInputPartApi(snapshot.keeper, snapshot.turnRef, part, controller.signal))
    if (controller.signal.aborted) return
    inFlight.current.delete(part.index)
    setTexts((current) => new Map(current).set(part.index, result.ok
      ? { kind: 'text', ...(typeof result.value === 'string'
        ? { text: result.value, memorySearchToolUseId: null }
        : result.value) }
      : { kind: 'failed', why: result.error.message }))
  }

  return html`
    <ol className="kpt-provider-parts" role="list" aria-label="저장된 입력 순서">
      ${snapshot.parts.map((part) => {
        const state = texts.get(part.index)
        const includesAutomaticMemory = automaticMemory?.partIndex === part.index
        const includesAutomaticWorld = automaticWorld?.partIndex === part.index
        const messageOmitted = wireRows !== undefined && !wireRows.has(part.index)
        const openReply = openPartIndices.has(part.index) ? capturedReply : undefined
        const readPart = () => void loadPart(part)
        return html`
          <li key=${part.index}>
            <details
              data-testid="keeper-prompt-part"
              data-provider-part-index=${showReplyEvidence ? part.index : undefined}
              onToggle=${(event: SyntheticEvent) => {
                const open = (event.currentTarget as HTMLDetailsElement).open
                if (capturedReply) {
                  setOpenPartIndices((current) => {
                    if (current.has(part.index) === open) return current
                    const next = new Set(current)
                    if (open) next.add(part.index)
                    else next.delete(part.index)
                    return next
                  })
                }
                if (open && !includesAutomaticWorld) readPart()
              }}
            >
              <summary ref=${part.index === focusedIndex ? focusedSummary : undefined} className="kpt-provider-part-summary">
                <span className="tnum kpt-provider-part-index" aria-hidden="true">${String(part.index + 1).padStart(2, '0')}</span>
                <span className="kpt-provider-part-label">
                  ${includesAutomaticWorld ? '공유 기억이 포함된 시스템 컨텍스트'
                    : includesAutomaticMemory ? '자동 기억이 포함된 컨텍스트' : providerInputPartLabel(part)}
                  ${includesAutomaticWorld && html`
                    <span className="kpt-provider-part-memory tnum">${automaticWorld.facts.length}개</span>
                  `}
                  ${includesAutomaticMemory && html`
                    <span className="kpt-provider-part-memory tnum">${automaticMemory.facts.length}개 · 스냅샷 버전 ${automaticMemory.snapshotRevision}</span>
                  `}
                  ${!includesAutomaticMemory && !includesAutomaticWorld && part.kind === 'message'
                    && part.origin !== undefined && part.origin !== 'conversation' && html`
                      <span className="kpt-provider-part-memory">보관 역할 ${part.role}</span>
                    `}
                </span>
                <span className="tnum kpt-provider-part-size">${part.bytes.toLocaleString('en-US')} B</span>
              </summary>
              ${openReply && replyId !== undefined && onOpenInput && part.kind === 'message' && html`
                <${WireMessagePlacement} row=${wireRows === undefined ? undefined : wireRows.get(part.index) ?? null}
                  index=${part.index} onOpenInput=${onOpenInput} onOpenRow=${onOpenWireRow} />
              `}
              ${openReply && !messageOmitted && (includesAutomaticWorld || includesAutomaticMemory) && onOpenMemory && html`
                <button type="button" className="kp-reply-evidence-position" onClick=${() => onOpenMemory(part.index)}>
                  <span aria-hidden="true">↖</span>
                  ${includesAutomaticWorld ? '답변 당시 공유 기억 보기' : '자동 기억 형성 보기'}
                </button>
              `}
              ${includesAutomaticWorld ? openReply && html`
                <${RawSystemContext} state=${state} onRead=${readPart} />
              ` : html`
                <${PartReadStatus} state=${state} onRead=${readPart} />
                ${state?.kind === 'text' && html`
                  <${KeeperInputPartContent} part=${part} text=${state.text} capturedReply=${openReply}
                    memorySearchToolUseId=${openReply && state.memorySearchToolUseId} />
                `}
              `}
            </details>
          </li>
        `
      })}
    </ol>
  `
}
