import { useCallback, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { currentPermissionRevision, type ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { parseUniqueJson } from '../../lib/json-unique'
import { err, ok, type Result } from '../../lib/result'
import { isNonBlank } from '../../lib/type-guards'
import { memoryQuestionSummary, type MemoryQuestionRequest } from './keeper-memory-question'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import {
  TOOL_RESULT_MAX_PAGES_PER_BURST, TOOL_RESULT_PAGE_BYTES,
  applyToolResultPage, fetchToolResultContinuation, unavailableText,
} from './tool-result-state'

interface Props {
  readonly keeper: string
  readonly executionId: string
  readonly input: MemoryQuestionRequest
}

const incomplete = '이 실행의 원본 전체를 확인할 수 없습니다.'
const unconfirmed = '실행 원본에서 같은 질문의 판정과 근거 수를 확인할 수 없습니다.'
type Original = { readonly state: 'pending' } | { readonly state: 'notice'; readonly text: string }
const notice = (text: string) => ok<Original>({ state: 'notice', text })

// A ledger preview cannot prove a judgment. Read the recorded execution only
// on demand. Never follow a reference to an unredacted artifact, cache the
// body in the component, or send the query or question in the URL.
async function summary({ keeper, executionId, input }: Props, signal: AbortSignal): Promise<Result<Original, ApiError>> {
  const epoch = currentSessionEpoch()
  const permission = currentPermissionRevision()
  const current = () => !signal.aborted && isEpochCurrent(epoch) && currentPermissionRevision() === permission
  const response = await fetchKeeperToolResultApi(keeper, executionId, TOOL_RESULT_PAGE_BYTES,
    signal, { cache: 'no-store' })
  if (!response.ok) return response
  if (!current()) return notice(incomplete)
  const first = response.value
  if (first.state === 'pending') return ok(first)
  if (first.state === 'unavailable') return notice(unavailableText[first.reason])
  if (first.isError || !isNonBlank(first.sourceId) || first.encoding !== 'utf-8') return notice(incomplete)
  let interruption: Result<Original, ApiError> | undefined
  let consistent = true
  const answer = await fetchToolResultContinuation({
    keeperName: keeper, executionId, signal, maxPages: TOOL_RESULT_MAX_PAGES_PER_BURST,
    initialState: applyToolResultPage(undefined, first),
    isCurrent: () => current() && consistent,
    read: async (name, id, bytes, abort, options) => {
      const part = await fetchKeeperToolResultApi(name, id, bytes, abort, { ...options, cache: 'no-store' })
      if (!part.ok) interruption = err(part.error)
      else if (part.value.state === 'pending') interruption = ok(part.value)
      else if (part.value.state === 'unavailable') interruption = notice(unavailableText[part.value.reason])
      return part
    },
    onUpdate: page => {
      if (page.status !== 'loaded' || page.isError || page.encoding !== first.encoding
        || page.totalBytes !== first.totalBytes || page.sourceId !== first.sourceId
        || page.loadMoreError || page.loadMoreConflict) consistent = false
    },
  })
  if (!current()) return notice(incomplete)
  if (interruption) return interruption
  if (!consistent || !answer.eof || answer.nextOffset !== first.totalBytes || !answer.rawContent
    || new TextEncoder().encode(answer.rawContent).length !== first.totalBytes) return notice(incomplete)
  try {
    return notice(memoryQuestionSummary(input, parseUniqueJson(answer.rawContent)) ?? unconfirmed)
  } catch {
    return notice(unconfirmed)
  }
}

function OriginalSummary({ keeper, executionId, input }: Props) {
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    summary({ keeper, executionId, input }, signal), [keeper, executionId, input]),
  false, true, { retainOnError: false })
  // A retry replaces the pending message. No previous judgment is on screen.
  if (!read.received) return html`<${KeeperReadNotice} label="실행 원본" read=${{ ...read, data: null }} />`
  if (read.data?.state === 'pending') return html`
    <p className="kp-roster-sub" role="status">실행 원본이 아직 준비되지 않았습니다.</p>
    <button type="button" className="btn-ghost" onClick=${() => void read.refresh()}>원본 다시 확인</button>
  `
  return html`<p className="kp-roster-sub" role="status">${read.data?.text}</p>`
}

export function MemoryQuestionOriginal(props: Props) {
  const [open, setOpen] = useState(false)
  return html`
    <button type="button" className="btn-ghost" aria-expanded=${open} onClick=${() => setOpen(!open)}>
      ${open ? '원본 판정 접기' : '실행 원본에서 판정 확인'}
    </button>
    ${open && html`<${OriginalSummary} ...${props} />`}
  `
}
