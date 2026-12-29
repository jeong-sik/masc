import { useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { tellWriteResult } from '../write-feedback'
import { useBoardWriteFeedback } from './board-entry-write'

type Receipt =
  | { readonly kind: 'saved'; readonly message: string; readonly warning?: boolean }
  | { readonly kind: 'refused'; readonly detail: string }
  | { readonly kind: 'unknown' }

/** Each form belongs to one post in one session. A late receipt may refresh
 * the list, but it cannot close a different form or discard its contents. */
export function useBoardAuthorWrite(action: string, onDone: () => void) {
  const { onChange, tellFailure, confirmedThread, readAgain } = useBoardWriteFeedback()
  const [failure, setFailure] = useState<string | null>(null)
  const form = useRef<HTMLFormElement>(null)
  const busy = useRef(false)
  const clearFailure = () => setFailure(null)
  const begin = () => {
    const submitted = form.current
    if (!submitted || busy.current || !confirmedThread) return null
    busy.current = true
    const epoch = currentSessionEpoch()
    clearFailure()
    return (receipt: Receipt) => {
      busy.current = false
      if (!isEpochCurrent(epoch)) return
      if (receipt.kind === 'saved') {
        if (form.current === submitted) {
          tellWriteResult(epoch, receipt.message, receipt.warning ? 'warning' : 'success')
          onDone()
        }
      } else {
        const reason = receipt.kind === 'refused'
          ? receipt.detail
          : '저장 결과를 확인하지 못했습니다. 글을 다시 읽고 확인하세요.'
        if (form.current === submitted) setFailure(reason)
        else tellFailure(action, reason)
      }
      if (receipt.kind === 'unknown') readAgain()
      else onChange()
    }
  }
  const notice = failure && html`
    <div className="kn-notice kn-notice--err">
      <span role="alert">${failure}</span>
      <button type="button" className="btn-ghost" onClick=${readAgain}>글 다시 읽기</button>
    </div>
  `
  return { begin, form, clearFailure, notice, confirmedThread }
}
