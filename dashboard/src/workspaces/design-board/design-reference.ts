/** A reference stays in the operator's tab. Only an explicit Keeper message can attach it. */

import { signal, type Signal } from '@preact/signals-react'
import { useEffect, useRef, useState, type ChangeEvent, type ClipboardEvent, type DragEvent } from 'react'
import { isHttpUrl } from '../../api/link-previews'
import {
  ALLOWED_IMAGE_TYPES, createLocalPreviewUrl, extractTransferFiles, readImageDimensions, resolveAttachmentMimeType,
  revokeLocalPreviewUrl, validateAttachmentFile,
} from '../../components/attachments/validation'
import { html } from '../../lib/html'
import { parseUrl } from '../../lib/parse-url'
import type { Board } from './design-board'

export interface ReferenceImage {
  readonly file: File
  readonly width: number
  readonly height: number
}

export type Reference =
  | { readonly image: ReferenceImage; readonly link: URL | null }
  | { readonly image: null; readonly link: URL }

// Board identity already follows the signed-in session, workspace and installation.
const references = new WeakMap<Board, Map<string, Signal<Reference | null>>>()

export function referenceOf(board: Board, design: string): Signal<Reference | null> {
  const onBoard = references.get(board) ?? new Map<string, Signal<Reference | null>>()
  references.set(board, onBoard)
  const saved = onBoard.get(design) ?? signal<Reference | null>(null)
  onBoard.set(design, saved)
  return saved
}

export function ReferencePicture({ image, thumbnail = false }: { image: ReferenceImage; thumbnail?: boolean }) {
  const element = useRef<HTMLImageElement>(null)
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    const url = createLocalPreviewUrl(image.file, resolveAttachmentMimeType(image.file))
    setFailed(url === null)
    if (element.current && url !== null) element.current.src = url
    return () => revokeLocalPreviewUrl(url)
  }, [image.file])
  return html`
    <img ref=${element} className=${thumbnail ? undefined : 'db-page'} draggable=${false}
      alt=${thumbnail ? '' : image.file.name} hidden=${failed} onError=${() => setFailed(true)} />
    ${failed && !thumbnail && html`<p role="alert">참고 이미지를 열지 못했습니다.</p>`}`
}

export function ReferenceEditor({ reference, onUse, note = '이미지와 링크는 이 탭에서만 유지됩니다. 수정 요청에 포함하면 Keeper에게 전합니다.' }: {
  reference: Reference | null; onUse: (reference: Reference | null) => void; note?: string
}) {
  const [text, setText] = useState(reference?.link?.href ?? '')
  const [file, setFile] = useState(reference?.image?.file ?? null)
  const [error, setError] = useState<string | null>(null)
  const [pending] = useState(() => signal<symbol | null>(null))
  const reading = pending.value !== null
  const area = useRef<HTMLDivElement>(null)
  useEffect(() => {
    // A screenshot pasted immediately after opening belongs to this editor.
    area.current?.focus({ preventScroll: true })
    return () => { pending.value = null }
  }, [pending])

  const choose = (files: readonly File[]) => {
    if (files.length === 0) return
    // A new selection supersedes the pending decode, even when the replacement is refused.
    pending.value = null
    if (files.length > 1) { setError('한 번에 한 장씩 가져와 주세요.'); return }
    const next = files[0]!
    if (!ALLOWED_IMAGE_TYPES.includes(resolveAttachmentMimeType(next)) || validateAttachmentFile(next) !== null) {
      setError('PNG, JPEG, WebP, GIF 이미지 한 장을 골라 주세요.')
      return
    }
    setError(null)
    setFile(next)
  }

  const apply = async () => {
    if (pending.peek() !== null) return
    const address = text.trim()
    const link = isHttpUrl(address) ? parseUrl(address) : null
    if (address && (!link || link.username || link.password)) {
      setError('로그인 정보가 없는 http 또는 https 주소를 입력해 주세요.')
      return
    }
    if (!file) {
      if (link) onUse({ image: null, link })
      return
    }
    area.current?.focus({ preventScroll: true })
    const attempt = Symbol()
    pending.value = attempt
    const size = await readImageDimensions(file).catch(() => null)
    if (pending.peek() !== attempt) return
    pending.value = null
    if (size === null) { setError('이미지를 읽지 못했습니다. 다른 파일을 골라 주세요.'); return }
    onUse({ image: { file, ...size }, link })
  }

  return html`
    <div ref=${area} tabIndex=${-1} className="db-hand db-reference" role="group" aria-label="참고 화면 가져오기"
      onDragOver=${(event: DragEvent) => event.preventDefault()}
      onDrop=${(event: DragEvent) => { event.preventDefault(); choose(extractTransferFiles(event.dataTransfer)) }}
      onPaste=${(event: ClipboardEvent) => {
        const files = extractTransferFiles(event.clipboardData)
        if (files.length > 0) { event.preventDefault(); choose(files) }
      }}>
      <div className="db-reference-row">
        <label className="db-key db-soft db-file">
          이미지 선택
          <input type="file" accept=${ALLOWED_IMAGE_TYPES.join(',')}
            onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
              choose(Array.from(currentTarget.files ?? []))
              currentTarget.value = ''
            }} />
        </label>
        ${file === null ? html`<span>화면을 끌어 놓거나 붙여넣으세요.</span>` : html`
          <span>${file.name}</span>
          <button type="button" className="db-key db-soft" disabled=${reading}
            onClick=${() => { setError(null); setFile(null) }}>이미지 빼기</button>`}
      </div>
      <input type="url" aria-label="원본 링크" placeholder="웹페이지 또는 디자인 공유 링크" value=${text}
        autoComplete="off" spellCheck=${false} autoCapitalize="off" disabled=${reading}
        onInput=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => { setError(null); setText(currentTarget.value) }} />
      <p>${note}</p>
      ${error && html`<p role="alert">${error}</p>`}
      <div className="db-reference-row">
        <button type="button" className="db-key" disabled=${reading || (!file && !text.trim())} onClick=${apply}>
          ${reading ? '읽는 중…' : '가져오기'}
        </button>
        ${reference && html`<button type="button" className="db-key db-soft" disabled=${reading}
          onClick=${() => onUse(null)}>참고 화면 빼기</button>`}
      </div>
    </div>`
}
