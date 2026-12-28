import { useId, useState, type ChangeEvent } from 'react'
import { graphql } from 'react-relay'
import type { HarnessSubmissionQuery } from '../../__generated__/HarnessSubmissionQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { accessLost } from '../../core/transport'
import { html } from '../../lib/html'
import { useLatestRead } from '../../lib/use-request'

const query = graphql`
  query HarnessSubmissionQuery($key: String!) {
    harnessCorrections { submittedNote(notesHash: $key) }
  }
`

type Preview =
  | { kind: 'closed' }
  | { kind: 'failed' }
  | { kind: 'absent' }
  | { kind: 'open'; hash: string; text: string; shared: boolean }

export function useSubmissionNote() {
  const read = useLatestRead()
  const [preview, setPreview] = useState<Preview>({ kind: 'closed' })

  function clear() {
    read.drop()
    setPreview({ kind: 'closed' })
  }

  function load(hash: string, denied: () => void) {
    setPreview({ kind: 'closed' })
    void read.run(async (signal, wanted) => {
      const result = await fetchRelaySnapshot<HarnessSubmissionQuery>(
        query, { key: hash }, { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (!wanted()) return
      if (!result.ok) {
        if (accessLost(result.error)) denied()
        else setPreview({ kind: 'failed' })
        return
      }
      const text = result.value.harnessCorrections.submittedNote
      if (text === null) setPreview({ kind: 'absent' })
      else if (typeof text !== 'string' || !text.trim()) setPreview({ kind: 'failed' })
      else setPreview({ kind: 'open', hash, text, shared: false })
    })
  }

  function choose(shared: boolean) {
    setPreview(current => current.kind === 'open' ? { ...current, shared } : current)
  }

  function selected(hash: string): string | null {
    return preview.kind === 'open' && preview.hash === hash && preview.shared ? preview.text : null
  }

  return { preview, loading: read.loading, load, choose, clear, selected }
}

interface NoteProps {
  note: ReturnType<typeof useSubmissionNote>
  onOpen: () => void
  disabled: boolean
  previouslyShared: boolean
}

function actionLabel(preview: Preview, loading: boolean) {
  if (loading) return '취소'
  if (preview.kind === 'open') return preview.shared ? '선택 해제하고 접기' : '접기'
  return preview.kind === 'closed' ? '제출문 확인' : '제출문 다시 읽기'
}

export function SubmissionNote({ note, onOpen, disabled, previouslyShared }: NoteProps) {
  const { preview } = note
  const quoteId = useId()
  const hintId = useId()
  const expanded = preview.kind === 'open'
  return html`
    <div className="wk-field">
      <div className="wk-actions justify-between">
        ${note.loading && html`<span role="status">제출문을 읽고 있습니다.</span>`}
        ${expanded && html`<strong>제출문 일부</strong>`}
        <button type="button" className="btn-ghost" disabled=${disabled} aria-expanded=${expanded}
          onClick=${note.loading || expanded ? note.clear : onOpen}>${actionLabel(preview, note.loading)}</button>
      </div>
      ${preview.kind === 'absent' && html`<p className="wk-muted-sm" role="status">이 판정에는 읽을 수 있는 제출 노트가 없습니다.</p>`}
      ${preview.kind === 'failed' && html`<p role="alert">제출문을 읽지 못했습니다. 판정만 기록할 수 있습니다.</p>`}
      ${expanded && html`
        <blockquote id=${quoteId} className="whitespace-pre-wrap rounded-[var(--r-2)] border p-2" dir="auto">${preview.text}</blockquote>
        <label className="inline-flex items-center gap-2 py-2">
          <input type="checkbox" tabIndex=${0} checked=${preview.shared} disabled=${disabled}
            aria-describedby=${quoteId + ' ' + hintId}
            onChange=${(event: ChangeEvent<HTMLInputElement>) => note.choose(event.currentTarget.checked)} />
          이 글을 다음 심사 예시에 함께 보내기
        </label>
        <p id=${hintId} className="wk-muted-sm">모델과 판정이 다르면 위 글을 예시로 쓸 수 있습니다. 앞 200자에 개인 정보가 남아 있는지 확인하세요.</p>
      `}
      ${previouslyShared && !(preview.kind === 'open' && preview.shared) && html`
        <p className="wk-notice wk-notice--warn">이전 판정은 제출문을 공유했습니다. 지금 선택하지 않고 기록하면 다음 심사부터 글이 빠집니다.</p>
      `}
    </div>
  `
}
