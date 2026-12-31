import { useEffect, useRef, useState } from 'react'
import type { TasksTabVerificationEvidenceQuery } from '../../__generated__/TasksTabVerificationEvidenceQuery.graphql'
import { triggerBlobDownload } from '../../api/attachments'
import { MediaLightbox } from '../../components/common/media-lightbox'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { apiReadOnce, isMoot } from '../../core/transport'
import { html } from '../../lib/html'
import { asRecord } from '../../lib/json-coerce'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'

type EvidenceAccess = TasksTabVerificationEvidenceQuery['response']['verificationEvidence']['access']

interface EvidenceFile {
  /** Its place in the submission: the server names one item by it. */
  readonly index: number
  readonly reference: string
  /** The type of a picture shown here. Any other file is downloaded. */
  readonly picture: 'image/png' | 'image/jpeg' | null
}

function pictureType(format: string): EvidenceFile['picture'] {
  switch (format) {
    case 'png': return 'image/png'
    case 'jpg':
    case 'jpeg': return 'image/jpeg'
    default: return null
  }
}

/** The files that the evidence list names without their contents. */
function evidenceFiles(access: EvidenceAccess): readonly EvidenceFile[] {
  if (access.__typename !== 'VerificationEvidenceAvailable') return []
  return access.items.flatMap((item, index): readonly EvidenceFile[] => {
    switch (item.__typename) {
      case 'VerificationEvidenceBinary':
        // Without a filed copy the server has no bytes to send.
        return item.body == null ? [] : [{ index, reference: item.reference, picture: pictureType(item.format) }]
      case 'VerificationEvidenceStoredBody':
        return [{ index, reference: item.reference, picture: null }]
      default:
        return []
    }
  })
}

function decodeFile(raw: unknown) {
  const file = asRecord(asRecord(raw)?.result)
  if (typeof file?.name !== 'string' || typeof file.body_base64 !== 'string') {
    throw new Error('서버가 보낸 파일을 읽을 수 없습니다.')
  }
  return { name: file.name, bytes: Uint8Array.from(atob(file.body_base64), (char) => char.charCodeAt(0)) }
}

/** Opens one submitted file at a time, as the server kept it. */
export function VerificationEvidenceFiles({ taskId, verificationId, access }: {
  readonly taskId: string
  readonly verificationId: string
  readonly access: EvidenceAccess
}) {
  const [opening, setOpening] = useState<number | null>(null)
  const [failure, setFailure] = useState<string | null>(null)
  const [picture, setPicture] = useState<{ readonly name: string; readonly src: string } | null>(null)
  const pictureRequest = useRef<AbortController | null>(null)
  const shown = useRef(true)

  useEffect(() => {
    shown.current = true
    return () => {
      shown.current = false
      pictureRequest.current?.abort()
    }
  }, [])
  useEffect(() => () => { if (picture) URL.revokeObjectURL(picture.src) }, [picture])

  const open = async (file: EvidenceFile) => {
    if (opening !== null) return
    const controller = new AbortController()
    // A picture has nowhere to appear once this view is gone. A download was
    // asked for by the person, so it is saved wherever they go next.
    if (file.picture !== null) pictureRequest.current = controller
    setOpening(file.index)
    setFailure(null)
    const query = new URLSearchParams({ task_id: taskId, verification_id: verificationId, item_index: String(file.index) })
    const res = await apiReadOnce(
      { method: 'GET', path: `/api/v1/verification/evidence?${query}`, cache: 'no-store' },
      { decode: decodeFile, signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
    )
    if (controller.signal.aborted) return
    setOpening(null)
    if (!res.ok) {
      const message = `${file.reference} 조회 실패: ${res.error.message}`
      if (shown.current) setFailure(message)
      else if (!isMoot(res.error)) pushShellToast(message, 'error')
      return
    }
    const { name, bytes } = res.value
    if (file.picture === null) {
      triggerBlobDownload(new Blob([bytes], { type: 'application/octet-stream' }), name)
    } else {
      setPicture({ name, src: URL.createObjectURL(new Blob([bytes], { type: file.picture })) })
    }
  }

  const files = evidenceFiles(access)
  if (files.length === 0) return null
  return html`
    <section className="wk-section">
      <h3 className="wk-section-title">제출한 파일</h3>
      ${files.map((file) => {
        const action = opening === file.index ? '받는 중…' : file.picture === null ? '다운로드' : '이미지 보기'
        return html`
          <div key=${file.index} className="wk-row-top">
            <span className="mono wk-sub-id" title=${file.reference}>${file.reference}</span>
            <button type="button" className="btn-ghost" aria-label=${`${file.reference} ${action}`}
              aria-disabled=${opening !== null} onKeyDown=${preventRepeatedEnter} onClick=${() => void open(file)}>
              ${action}
            </button>
          </div>
        `
      })}
      ${failure && html`<div className="wk-notice wk-notice--err" role="alert">${failure}</div>`}
    </section>
    ${picture && html`
      <${MediaLightbox} title=${picture.name} content=${{ kind: 'image', src: picture.src, alt: picture.name }}
        onClose=${() => setPicture(null)} />
    `}
  `
}
