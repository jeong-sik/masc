import { html } from '../../lib/html'
import { useEffect, useState } from 'react'
import type { AttachmentRef } from '../../api/attachments'
import { resolveWorkspaceUrl } from '../../core/auth'
import { tCommon } from '../../lib/copy'
import { pushShellToast } from '../../shell/shell-state'
import { copyToClipboard } from '../common/copyable-code'
import { formatAttachmentBytes, formatAttachmentOrigin } from './validation'

export function documentAttachmentMeta(attachment: AttachmentRef): string {
  return [attachment.mime_type, formatAttachmentBytes(attachment.bytes), formatAttachmentOrigin(attachment.origin)]
    .filter(Boolean).join(' · ')
}

export function DocumentAttachmentCopyButtons({ attachment, buttonClass }: {
  readonly attachment: AttachmentRef
  readonly buttonClass: string
}) {
  const [copied, setCopied] = useState<{ kind: 'id' | 'url' } | null>(null)
  useEffect(() => {
    if (!copied) return
    const timer = setTimeout(() => setCopied(null), 1500)
    return () => clearTimeout(timer)
  }, [copied])

  async function copy(kind: 'id' | 'url') {
    const text = kind === 'id' ? attachment.attachment_id : resolveWorkspaceUrl(attachment.url)
    if (await copyToClipboard(text)) {
      setCopied({ kind })
    } else {
      pushShellToast(tCommon('clipboardUnsupported'), 'warning')
    }
  }

  return html`
    <button type="button" className=${buttonClass} aria-live="polite" onClick=${() => void copy('id')}>
      ${copied?.kind === 'id' ? 'ID 복사됨' : 'ID 복사'}
    </button>
    <button type="button" className=${buttonClass} aria-live="polite" onClick=${() => void copy('url')}>
      ${copied?.kind === 'url' ? 'URL 복사됨' : 'URL 복사'}
    </button>
  `
}
