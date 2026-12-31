import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import {
  downloadAttachment,
  type AttachmentRef,
} from '../../api/attachments'
import { resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import {
  extractAttachmentIdFromPath,
  isWorkspaceMediaPath,
  withDefaultAttachmentThumbnail,
} from '../../lib/keeper-media'
import {
  acquireWorkspaceMediaObjectUrl,
  invalidateWorkspaceMediaObjectUrl,
  peekWorkspaceMediaObjectUrl,
  type WorkspaceMediaObjectUrlLease,
} from '../../lib/workspace-media-cache'
import { useCopyFeedback } from '../common/use-copy-feedback'
import {
  hotspotMark,
  MediaLightbox,
  type GalleryNavigation,
  type ImageHotspot,
  type MediaLightboxContent,
} from '../common/media-lightbox'
import { formatAttachmentBytes, formatAttachmentOrigin } from '../attachments/validation'
import { previewTrigger } from '../primitives/chat-preview-modal'

const DEFAULT_THUMBNAIL_MAX_PX = 640

export interface WorkspaceChatImageProps {
  readonly path: string
  readonly gallery?: GalleryNavigation & { readonly open: boolean }
  readonly caption?: string
  readonly workspaceEpoch: number
  readonly attachment?: AttachmentRef
  /** Override `?max_px=N` thumbnail sizing for `/api/v1/attachments/*` URLs. Pass `null` for full-res. */
  readonly thumbnailMaxPx?: number | null
  readonly compact?: boolean
  readonly hotspots?: readonly ImageHotspot[]
  /** Keep the picture's own shape from before it loads, mark the hotspots on it
   *  and write only the caption under it. */
  readonly framed?: boolean
}

interface LoadedImageState {
  readonly path: string
  readonly epoch: number
  readonly src: string | null
  readonly contentType: string | null
}

export function WorkspaceChatImage({
  path,
  gallery,
  caption,
  workspaceEpoch,
  attachment,
  thumbnailMaxPx,
  compact = false,
  hotspots,
  framed = false,
}: WorkspaceChatImageProps) {
  const ref = useRef<HTMLElement>(null)
  const epoch = sessionEpoch.value
  const currentWorkspace = workspaceEpoch === epoch

  const maxPx = thumbnailMaxPx === undefined ? DEFAULT_THUMBNAIL_MAX_PX : thumbnailMaxPx
  const thumbPath = maxPx !== null && maxPx > 0 ? withDefaultAttachmentThumbnail(path, maxPx) : path

  const thumbLeaseRef = useRef<WorkspaceMediaObjectUrlLease | null>(null)
  const fullLeaseRef = useRef<WorkspaceMediaObjectUrlLease | null>(null)

  const [visible, setVisible] = useState(typeof IntersectionObserver === 'undefined')
  const [attempt, setAttempt] = useState(0)
  const [loaded, setLoaded] = useState<LoadedImageState | null>(() => {
    if (!currentWorkspace) return null
    const hot = peekWorkspaceMediaObjectUrl(thumbPath, epoch)
    if (!hot) return null
    thumbLeaseRef.current = hot
    return { path: thumbPath, epoch, src: hot.url, contentType: hot.mime }
  })
  const [fullAttempt, setFullAttempt] = useState(0)
  const [fullState, setFullState] = useState<
    | { readonly kind: 'idle' }
    | { readonly kind: 'loading' }
    | { readonly kind: 'ready'; readonly path: string; readonly epoch: number; readonly src: string }
    | { readonly kind: 'error'; readonly path: string; readonly epoch: number }
  >({ kind: 'idle' })
  const [localZoom, setLocalZoom] = useState(false)
  const zoomed = gallery ? gallery.open : localZoom
  const setZoomed = (open: boolean) => {
    if (gallery) gallery.select(open ? gallery.index : -1)
    else setLocalZoom(open)
  }
  const [naturalDims, setNaturalDims] = useState<{ readonly width: number; readonly height: number } | null>(null)
  const [downloading, setDownloading] = useState(false)
  const [downloadError, setDownloadError] = useState<string | null>(null)
  const { feedback: copyFeedback, copy: triggerCopy } = useCopyFeedback<'id' | 'url'>()
  const copiedKey = copyFeedback?.ok ? copyFeedback.key : null
  const mountedRef = useRef(true)
  const downloadRef = useRef<AbortController | null>(null)

  const releaseThumbLease = useCallback(() => {
    const prev = thumbLeaseRef.current
    thumbLeaseRef.current = null
    prev?.release()
  }, [])

  const releaseFullLease = useCallback(() => {
    const prev = fullLeaseRef.current
    fullLeaseRef.current = null
    prev?.release()
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      releaseThumbLease()
      releaseFullLease()
    }
  }, [releaseThumbLease, releaseFullLease])

  useEffect(() => {
    setDownloading(false)
    setDownloadError(null)
    return () => {
      // The person asked for this file: let it finish saving. Dropping the ref
      // only stops the late answer from touching the next document's state.
      downloadRef.current = null
    }
  }, [attachment?.attachment_id, attachment?.id, path, epoch, currentWorkspace])

  useEffect(() => {
    const figure = ref.current
    if (!currentWorkspace || !figure || typeof IntersectionObserver === 'undefined') return
    const observer = new IntersectionObserver(([entry]) => {
      if (entry?.isIntersecting) {
        setVisible(true)
        observer.disconnect()
      }
    }, {
      rootMargin: '160px',
    })
    observer.observe(figure)
    return () => observer.disconnect()
  }, [currentWorkspace])

  useEffect(() => {
    if ((!visible && !zoomed) || !currentWorkspace || sessionEpoch.peek() !== epoch || !isWorkspaceMediaPath(path)) return
    // Reuse an already-held lease for the exact same thumbPath + epoch when not retrying.
    if (
      attempt === 0
      && thumbLeaseRef.current
      && thumbLeaseRef.current.path === thumbPath
      && thumbLeaseRef.current.epoch === epoch
    ) {
      return
    }
    const controller = new AbortController()
    void acquireWorkspaceMediaObjectUrl(thumbPath, {
      epoch,
      signal: controller.signal,
    }).then((res) => {
      if (controller.signal.aborted || sessionEpoch.peek() !== epoch) {
        if (res.ok) res.value.release()
        return
      }
      if (!res.ok) {
        if (res.error.kind === 'aborted') return
        releaseThumbLease()
        setLoaded({ path: thumbPath, epoch, src: null, contentType: null })
        return
      }
      releaseThumbLease()
      thumbLeaseRef.current = res.value
      setLoaded({ path: thumbPath, epoch, src: res.value.url, contentType: res.value.mime })
    })
    return () => controller.abort()
  }, [attempt, currentWorkspace, epoch, path, releaseThumbLease, thumbPath, visible, zoomed])

  // Upgrade lightbox image to full resolution via shared LRU cache when a downscaled thumbnail was loaded.
  useEffect(() => {
    if (!zoomed || !currentWorkspace || thumbPath === path) {
      releaseFullLease()
      setFullState(prev => prev.kind === 'idle' ? prev : { kind: 'idle' })
      return
    }
    if (fullLeaseRef.current && fullLeaseRef.current.path === path && fullLeaseRef.current.epoch === epoch) {
      return
    }
    releaseFullLease()
    const hotFull = peekWorkspaceMediaObjectUrl(path, epoch)
    if (hotFull) {
      fullLeaseRef.current = hotFull
      setFullState({ kind: 'ready', path, epoch, src: hotFull.url })
      return
    }
    const controller = new AbortController()
    setFullState({ kind: 'loading' })
    void acquireWorkspaceMediaObjectUrl(path, {
      epoch,
      signal: controller.signal,
    }).then((res) => {
      if (controller.signal.aborted || sessionEpoch.peek() !== epoch) {
        if (res.ok) res.value.release()
        return
      }
      if (!res.ok) {
        if (res.error.kind !== 'aborted') setFullState({ kind: 'error', path, epoch })
        return
      }
      releaseFullLease()
      fullLeaseRef.current = res.value
      setFullState({ kind: 'ready', path, epoch, src: res.value.url })
    })
    return () => controller.abort()
  }, [zoomed, currentWorkspace, thumbPath, epoch, path, fullAttempt, releaseFullLease])

  if (!currentWorkspace) return null
  const current = loaded?.path === thumbPath && loaded.epoch === epoch ? loaded : null
  const original = thumbPath !== path && (fullState.kind === 'ready' || fullState.kind === 'error')
    && fullState.path === path && fullState.epoch === epoch ? fullState : null
  const lightboxSrc = original?.kind === 'ready' ? original.src : current?.src
  const thumbnail = thumbPath === path || original?.kind === 'ready'
    ? undefined
    : original?.kind === 'error' ? { retry: () => setFullAttempt(n => n + 1) } : 'loading'

  const attachmentId = attachment?.attachment_id ?? attachment?.id ?? extractAttachmentIdFromPath(path) ?? path
  const displayName = caption || attachment?.caption || attachment?.filename || '첨부 이미지'
  const width = attachment?.width ?? naturalDims?.width ?? null
  const height = attachment?.height ?? naturalDims?.height ?? null
  const dimsLabel = width && height ? `${width}×${height}` : null
  const mimeLabel = attachment?.mime_type ?? current?.contentType ?? null
  const sizeLabel = attachment ? formatAttachmentBytes(attachment.bytes) : null
  const originLabel = formatAttachmentOrigin(attachment?.origin)
  const metaParts = [dimsLabel, mimeLabel, sizeLabel, originLabel].filter((p): p is string => Boolean(p))
  const captionParts = framed ? [] : metaParts
  const shape = framed && width && height ? { '--img-w': width, '--img-h': height } : undefined

  const handleDownload = async () => {
    if (downloadRef.current !== null) return
    const controller = new AbortController()
    downloadRef.current = controller
    setDownloading(true)
    setDownloadError(null)
    try {
      const res = await downloadAttachment({
        url: path,
        id: attachmentId,
        mime_type: mimeLabel ?? 'image/png',
        filename: attachment?.filename ?? null,
      }, { signal: controller.signal })
      if (!mountedRef.current || controller.signal.aborted || downloadRef.current !== controller) return
      if (!res.ok && res.error.kind !== 'aborted') {
        setDownloadError(res.error.message)
      }
    } catch (err) {
      if (!mountedRef.current || controller.signal.aborted || downloadRef.current !== controller) return
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        setDownloadError(err instanceof Error ? err.message : '파일을 다운로드하지 못했습니다.')
      }
    } finally {
      if (downloadRef.current === controller) {
        downloadRef.current = null
        if (mountedRef.current && !controller.signal.aborted) {
          setDownloading(false)
        }
      }
    }
  }

  const handleCopy = (kind: 'id' | 'url') => {
    const value = kind === 'id' ? attachmentId : resolveWorkspaceUrl(path)
    void triggerCopy(kind, value)
  }

  const discardBrokenOriginal = () => {
    const lease = fullLeaseRef.current
    if (!lease || lease.path !== path || lease.epoch !== epoch || lease.url !== lightboxSrc
      || sessionEpoch.peek() !== epoch) return
    // A valid HTTP image response can still fail in the browser decoder.
    invalidateWorkspaceMediaObjectUrl(path, epoch, lease.url)
    releaseFullLease()
    setFullState({ kind: 'error', path, epoch })
  }

  const lightboxContent: MediaLightboxContent = lightboxSrc
    ? {
        kind: 'image', imageKey: `${epoch}:${path}`, src: lightboxSrc, alt: displayName, hotspots, thumbnail,
        onDecodeError: original?.kind === 'ready' ? discardBrokenOriginal : undefined,
      }
    : current?.src === null && (thumbPath === path || original?.kind === 'error')
      ? { kind: 'error' } : { kind: 'loading' }

  return html`
    <figure
      className=${`img-out${compact ? ' img-out--compact' : ''}${framed ? ' img-out--framed' : ''}`}
      ref=${ref} style=${shape} data-attachment-id=${attachmentId}
    >
      ${current?.src ? html`
        <button
          type="button"
          className="chat-block-media-frame img-frame img-frame--zoom"
          aria-label=${`${displayName} 크게 보기`}
          ...${previewTrigger(() => {
            setDownloadError(null)
            setZoomed(true)
          })}
        >
          <img
            src=${current.src}
            alt=${displayName}
            className=${`img-frame-media ${framed ? 'img-frame-media--framed' : compact ? 'img-frame-media--compact' : 'img-frame-media--default'}`}
            onLoad=${(e: SyntheticEvent) => {
              const img = e.currentTarget as HTMLImageElement
              if (img.naturalWidth > 0 && img.naturalHeight > 0) {
                setNaturalDims({ width: img.naturalWidth, height: img.naturalHeight })
              }
            }}
            onError=${() => {
              if (zoomed && !gallery) setZoomed(false)
              releaseThumbLease()
              invalidateWorkspaceMediaObjectUrl(thumbPath, epoch, current.src ?? undefined)
              setLoaded({ path: thumbPath, epoch, src: null, contentType: null })
            }}
          />
          ${framed && hotspots?.map((spot, order) => {
            const mark = hotspotMark(spot, order)
            return html`<span key=${spot.id} className=${mark.className} style=${mark.style} aria-hidden="true">${mark.face}</span>`
          })}
        </button>
      ` : html`
        <div className="chat-block-media-ph img-ph">
          <span role="status" className=${framed && !current ? 'sr-only' : undefined}>
            ${current ? '이미지를 불러올 수 없습니다' : displayName}
          </span>
          ${current && html`
            <button type="button" className="btn-ghost" aria-label="이미지 다시 시도" onClick=${() => {
              releaseThumbLease()
              setLoaded(null)
              setAttempt(previous => previous + 1)
            }}>다시 시도</button>
          `}
        </div>
      `}
      ${(caption || captionParts.length > 0) && html`
        <figcaption className="att-figcaption">
          ${caption && html`<span>${caption}</span>`}
          ${captionParts.length > 0 && html`<span className="mono att-meta-inline">${captionParts.join(' · ')}</span>`}
        </figcaption>
      `}
      ${zoomed && html`
        <${MediaLightbox}
          gallery=${gallery}
          title=${displayName}
          content=${lightboxContent}
          errorBanner=${downloadError}
          onClose=${() => setZoomed(false)}
          actions=${html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-disabled=${downloading}
              onClick=${() => void handleDownload()}
            >
              ${downloading ? '다운로드 중…' : '다운로드'}
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              onClick=${() => void handleCopy('id')}
            >
              ${copiedKey === 'id' ? 'ID 복사됨' : 'ID 복사'}
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              onClick=${() => void handleCopy('url')}
            >
              ${copiedKey === 'url' ? 'URL 복사됨' : 'URL 복사'}
            </button>
          `}
          footer=${html`
            <span className="mono" data-testid="lightbox-meta-id">${attachmentId}</span>
            ${(metaParts.length > 0 || path !== attachmentId) && html`
              <span className="mono" data-testid="lightbox-meta-details">
                ${metaParts.join(' · ') || path}
              </span>
            `}
          `}
        />
      `}
    </figure>
  `
}
