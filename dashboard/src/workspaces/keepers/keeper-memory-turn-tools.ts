import { useCallback, useState } from 'react'
import { html } from '../../lib/html'
import { parseUniqueJson } from '../../lib/json-unique'
import type { RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import { ok } from '../../lib/result'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { readKeeperTurnToolCalls } from './keeper-tool-calls-read'
import { recordedQuestion } from './keeper-world-page'
import type { KeeperToolCallEntry, KeeperToolCallsData } from './types'

const outcomeLabels: Record<RecordedToolOutcome, string> = {
  succeeded: '성공', failed: '실패', deferred: '보류', unsettled: '결과 미정', malformed: '결과 미확인',
}
const seconds = new Intl.NumberFormat('ko-KR', { style: 'unit', unit: 'second', maximumFractionDigits: 2 })
const millis = new Intl.NumberFormat('ko-KR', { style: 'unit', unit: 'millisecond', maximumFractionDigits: 1 })

interface Activity {
  label: string
  request?: string
  detail?: string
  target?: string
  premises?: readonly string[]
}

// The tool log can hold a shortened match array ending in an omission marker.
// Neither that array nor a stored-output preview gives the number picked.
function questionDetail(entry: KeeperToolCallEntry, question: string): string | undefined {
  if (entry.outcome !== 'succeeded') return undefined
  if (entry.truncated_to != null) return '결과 일부만 기록되어 선택 수를 알 수 없습니다.'
  if (typeof entry.output !== 'string') return '결과가 따로 저장되어 선택 수를 확인하지 않았습니다.'
  let raw: unknown
  try {
    raw = parseUniqueJson(entry.output)
  } catch {
    return '선택 수 미확인'
  }
  const page = recordedQuestion(raw)
  if (page === null || page.question !== question) return '선택 수 미확인'
  const { facts, leftSinceCount, readCount } = page
  return `읽음 ${readCount.toLocaleString('ko-KR')}건 · 선택 ${facts.length + leftSinceCount}건 · 재확인 중 제외 ${leftSinceCount}건 · 반환 ${facts.length}건`
}

function activity(entry: KeeperToolCallEntry): Activity | null {
  const input: Record<string, unknown> = isRecord(entry.input) && !('_truncated' in entry.input) ? entry.input : {}
  switch (entry.tool) {
    case 'keeper_workspace_memory_read': {
      if (Object.keys(input).length === 1) {
        if (isNonBlank(input.question)) return {
          label: '공유 기억 질문', request: input.question, detail: questionDetail(entry, input.question),
        }
        if (isNonBlank(input.query)) return { label: '공유 기억 검색', request: input.query }
        if (isNonBlank(input.id)) return { label: '공유 기억 ID 조회', request: input.id }
      }
      return { label: '공유 기억 조회' }
    }
    case 'keeper_memory_search':
      return { label: '기억 검색', request: isNonBlank(input.query) ? input.query : undefined }
    case 'keeper_memory_retract':
      return { label: '기억 철회', target: isNonBlank(input.memory_id) ? input.memory_id : undefined }
    case 'keeper_memory_write': {
      const target = isNonBlank(input.supersedes) ? input.supersedes : undefined
      const premises = Array.isArray(input.premise_ids) && input.premise_ids.every(isNonBlank)
        ? input.premise_ids : undefined
      return { label: target ? '기억 교체' : '기억 작성', target, premises }
    }
    default: return null
  }
}

// Keep the recorded operation and its status, never the raw outputs or
// unrelated tool inputs. A partial window can show an action but cannot
// establish that no other action occurred.
function project(data: KeeperToolCallsData, keeper: string, turnRef: string) {
  const calls = data.entries.filter(row => row.record_kind === 'tool_call')
  const seen = new Set<string>()
  const repeated = new Set<string>()
  for (const row of calls) {
    if (!row.execution_id) continue
    if (seen.has(row.execution_id)) repeated.add(row.execution_id)
    seen.add(row.execution_id)
  }
  let partial = !data.window || data.window.truncated || !!data.window.clockReversed
    || (data.health !== 'ok' && data.health !== 'stale' && data.health !== 'empty')
  const rows = calls.flatMap(row => {
    if (row.keeper !== keeper || row.turn_ref !== turnRef || !isNonBlank(row.execution_id)
      || repeated.has(row.execution_id)) {
      partial = true
      return []
    }
    const record = activity(row)
    if (!record) return []
    return [{ ...record, id: row.execution_id, outcome: row.outcome, elapsed: row.duration_ms }]
  })
  return { rows, partial }
}

interface Props {
  keeper: string
  turnRef: string
  memoryId?: string
}

function Actions({ keeper, turnRef, memoryId }: Props) {
  const read = useKeeperRead(useCallback(async (signal: AbortSignal) => {
    const response = await readKeeperTurnToolCalls(keeper, turnRef, signal)
    return response.ok ? ok(project(response.value, keeper, turnRef)) : response
  }, [keeper, turnRef]), false, true, { retainOnError: false })
  const result = read.received ? read.data : null
  if (!result) return html`<${KeeperReadNotice} label="기억 도구 기록" read=${read} />`
  return html`<div className="km-tool-activity">
    ${result.partial && html`<p role="status">호출 기록에 빠진 부분이 있을 수 있습니다.</p>`}
    ${!result.rows.length ? html`<p>읽어 온 기록에서 기억 도구 호출을 확인하지 못했습니다.</p>` : html`
      <p className="kp-roster-sub">이 턴의 도구 호출 기록입니다. 반환한 결과가 답변에 쓰였는지는 알 수 없습니다.</p>
      <ul aria-label="기억 도구 실행 기록">
        ${result.rows.map(row => html`<li key=${row.id}>
          <div className="km-actions">
            <strong>${row.label}</strong>
            <span data-outcome=${row.outcome}>${outcomeLabels[row.outcome]}</span>
            ${row.elapsed !== null && html`<span className="tnum">${row.elapsed >= 1000 ? seconds.format(row.elapsed / 1000) : millis.format(row.elapsed)}</span>`}
          </div>
          ${row.request && html`<p>${row.request}</p>`}
          ${row.detail && html`<p className="kp-roster-sub">${row.detail}</p>`}
          ${memoryId && row.target === memoryId && html`<p>선택한 기억의 ID를 대상으로 지정했습니다.</p>`}
          ${memoryId && row.premises?.includes(memoryId) && html`<p>선택한 기억의 ID를 근거로 지정했습니다.</p>`}
        </li>`)}
      </ul>
    `}
  </div>`
}

export function MemoryTurnTools(props: Props) {
  const [open, setOpen] = useState(false)
  return html`
    <button type="button" className="btn-ghost" aria-expanded=${open} onClick=${() => setOpen(!open)}>
      ${open ? '기억 도구 기록 접기' : '기억 도구 기록 보기'}
    </button>
    ${open && html`<${Actions} ...${props} />`}
  `
}
