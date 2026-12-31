import { Fragment, useEffect, useState, type ComponentType } from 'react'
import { html } from '../../lib/html'
import type { AttachmentRef } from '../../api/attachments'
import { fetchOfficeEditorState, type OfficeEditorState } from '../../api/office-editor'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { isMoot } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import type { ExcelEditorModalProps } from './excel-editor-modal'
import type { PublishEditedCopy } from './hwp-editor-modal'

const READ_AGAIN_MS = 10_000

/**
 * 「엑셀 편집」 on an `.xlsx` card, for a member who can write. Nothing shows
 * where no editor is set up, so a workspace without one stays as it was. An
 * answer that did not come is no setting either: it is asked for again.
 */
export function ExcelEditButton({ attachment, publishEdited, fetchImpl }: {
  readonly attachment: AttachmentRef
  readonly publishEdited?: PublishEditedCopy
  readonly fetchImpl?: typeof fetch
}) {
  const epoch = sessionEpoch.value
  const [read, setRead] = useState<{ readonly epoch: number; readonly editor: OfficeEditorState } | null>(null)
  const [Modal, setModal] = useState<ComponentType<ExcelEditorModalProps> | null>(null)
  const [openEpoch, setOpenEpoch] = useState<number | null>(null)
  const [loading, setLoading] = useState(false)

  useEffect(() => {
    const controller = new AbortController()
    let timer = 0
    const ask = async () => {
      const answer = await fetchOfficeEditorState({ signal: controller.signal, fetchImpl })
      if (controller.signal.aborted) return
      if (answer.ok) setRead({ epoch, editor: answer.value })
      else if (!isMoot(answer.error) && answer.error.retryable) timer = window.setTimeout(() => void ask(), READ_AGAIN_MS)
    }
    void ask()
    return () => {
      controller.abort()
      window.clearTimeout(timer)
    }
  }, [epoch, fetchImpl])

  const editor = read?.epoch === epoch ? read.editor : null
  if (editor === null || editor.kind === 'not_set_up') return null
  const start = async () => {
    setLoading(true)
    try {
      const loaded = await import('./excel-editor-modal')
      if (!isEpochCurrent(epoch)) return
      setModal(() => loaded.ExcelEditorModal)
      setOpenEpoch(epoch)
    } catch (cause) {
      pushShellToast(cause instanceof Error ? cause.message : '엑셀 편집 창을 불러오지 못했습니다.', 'error')
    } finally {
      setLoading(false)
    }
  }
  const blocked = editor.kind === 'misconfigured' ? `엑셀 편집을 쓸 수 없습니다: ${editor.detail}` : undefined
  return html`
    <${Fragment}>
      <button
        type="button"
        className="dpv-btn"
        data-testid="dpv-edit-excel-btn"
        disabled=${blocked !== undefined || loading}
        title=${blocked}
        onClick=${() => void start()}
      >
        ${loading ? '편집기 불러오는 중…' : '엑셀 편집'}
      </button>
      ${openEpoch === epoch && Modal && html`
        <${Modal}
          key=${attachment.sha256}
          attachment=${attachment}
          publishEdited=${publishEdited}
          fetchImpl=${fetchImpl}
          onClose=${() => setOpenEpoch(null)}
        />
      `}
    <//>
  `
}
