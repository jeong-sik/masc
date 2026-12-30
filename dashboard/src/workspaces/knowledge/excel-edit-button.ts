import { Fragment, useEffect, useState, type ComponentType } from 'react'
import { html } from '../../lib/html'
import type { AttachmentRef } from '../../api/attachments'
import { fetchOfficeEditorState, type OfficeEditorState } from '../../api/office-editor'
import { pushShellToast } from '../../shell/shell-state'
import type { ExcelEditorModalProps } from './excel-editor-modal'
import type { PublishEditedCopy } from './hwp-editor-modal'

/**
 * 「엑셀 편집」 on an `.xlsx` card, for a member who can write. Nothing shows
 * where no editor is set up, so a workspace without one stays as it was.
 */
export function ExcelEditButton({ attachment, publishEdited, fetchImpl }: {
  readonly attachment: AttachmentRef
  readonly publishEdited?: PublishEditedCopy
  readonly fetchImpl?: typeof fetch
}) {
  const [editor, setEditor] = useState<OfficeEditorState>({ kind: 'not_set_up' })
  const [Modal, setModal] = useState<ComponentType<ExcelEditorModalProps> | null>(null)
  const [open, setOpen] = useState(false)

  useEffect(() => {
    const controller = new AbortController()
    void fetchOfficeEditorState({ signal: controller.signal, fetchImpl }).then((answer) => {
      if (controller.signal.aborted) return
      if (answer.ok) setEditor(answer.value)
      else setEditor({ kind: 'misconfigured', detail: answer.error.message })
    })
    return () => controller.abort()
  }, [fetchImpl])

  if (editor.kind === 'not_set_up') return null
  const start = async () => {
    try {
      const loaded = await import('./excel-editor-modal')
      setModal(() => loaded.ExcelEditorModal)
      setOpen(true)
    } catch (cause) {
      pushShellToast(cause instanceof Error ? cause.message : '엑셀 편집 창을 불러오지 못했습니다.', 'error')
    }
  }
  const blocked = editor.kind === 'misconfigured' ? `엑셀 편집을 쓸 수 없습니다: ${editor.detail}` : undefined
  return html`
    <${Fragment}>
      <button
        type="button"
        className="dpv-btn"
        data-testid="dpv-edit-excel-btn"
        disabled=${blocked !== undefined}
        title=${blocked}
        onClick=${() => void start()}
      >
        엑셀 편집
      </button>
      ${open && Modal && html`
        <${Modal}
          attachment=${attachment}
          publishEdited=${publishEdited}
          fetchImpl=${fetchImpl}
          onClose=${() => setOpen(false)}
        />
      `}
    <//>
  `
}
