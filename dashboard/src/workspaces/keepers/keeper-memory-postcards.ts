import { html } from '../../lib/html'
import { useCallback, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { randomUuid } from '../../lib/uuid'
import { memoryPostcardsPath, readMemoryPostcards, writeMemoryPostcard, type PostcardAction } from './keeper-memory-postcards-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'

// An interrupted request may still have produced a version. Retry that UUID,
// even after the panel closes. Only the IDs survive closing the panel.
const unansweredDraws = new Map<string, string>()
sessionEpoch.subscribe(() => unansweredDraws.clear())

function PostcardImage({ src, label }: { readonly src: string; readonly label: string }) {
  const [failed, setFailed] = useState(false)
  if (failed) return html`
    <div className="kp-lifecycle-bar">
      <span role="alert">엽서 그림을 불러오지 못했습니다.</span>
      <button type="button" className="btn-ghost" onClick=${() => setFailed(false)}>그림 다시 열기</button>
    </div>
  `
  return html`<img className="kp-postcard-image" src=${src} alt=${label} referrerPolicy="no-referrer"
    onError=${() => setFailed(true)} />`
}

export function KeeperMemoryPostcards({ keeper, fact, onClose, onAccessLost }: {
  readonly keeper: string
  readonly fact: { readonly memory_id: string; readonly claim: string }
  readonly onClose: () => void
  readonly onAccessLost: () => void
}) {
  const openedEpoch = useRef(currentSessionEpoch())
  const path = memoryPostcardsPath(keeper, fact.memory_id)
  const read = useKeeperRead(useCallback(async (signal: AbortSignal) => {
    const result = await readMemoryPostcards(path, signal)
    if (!signal.aborted && !result.ok
      && (result.error.kind === 'forbidden' || result.error.kind === 'unauthorized' || result.error.kind === 'not_found')) {
      onAccessLost()
    }
    return result
  }, [path, onAccessLost]))
  const [previewId, setPreviewId] = useState<string | null>(null)
  const [busy, setBusy] = useState<PostcardAction | null>(null)
  const [error, setError] = useState<string | null>(null)
  const active = useRef<AbortController | null>(null)
  const panel = useRef<HTMLElement>(null)
  useLayoutEffect(() => {
    panel.current?.focus()
    return () => active.current?.abort()
  }, [])

  const inventory = read.data
  const versions = inventory?.versions ?? []
  const saved = inventory?.selected_version_id ?? null
  const shown = previewId ?? saved ?? versions.at(-1)?.version_id ?? null
  const index = versions.findIndex(v => v.version_id === shown)
  const pendingId = unansweredDraws.get(path)
  const retryId = versions.some(v => v.version_id === pendingId) ? undefined : pendingId

  async function write(action: PostcardAction) {
    if (active.current || !read.received || !isEpochCurrent(openedEpoch.current)) return
    const id = action === 'draw' ? retryId ?? randomUuid() : shown
    if (id === null) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    active.current = controller
    if (action === 'draw') unansweredDraws.set(path, id)
    setBusy(action)
    setError(null)
    try {
      const result = await writeMemoryPostcard(path, action, id, controller.signal)
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      if (result.ok) {
        if (action === 'draw' && unansweredDraws.get(path) === id) unansweredDraws.delete(path)
        read.accept(result.value)
        setPreviewId(id)
        return
      }
      const { kind, code, message } = result.error
      const reason = code ?? message
      if (action === 'draw' && kind === 'forbidden' && reason === 'generation_not_permitted') {
        if (unansweredDraws.get(path) === id) unansweredDraws.delete(path)
        setError('이 Keeper의 엽서를 그릴 권한이 없습니다.')
        return
      }
      if (action === 'select' && kind === 'not_found' && reason === 'version_not_found') {
        setPreviewId(null)
        setError('이 판본을 찾을 수 없습니다.')
        void read.refresh()
        return
      }
      if (kind === 'unauthorized' || kind === 'forbidden' || kind === 'not_found') {
        unansweredDraws.delete(path)
        onAccessLost()
        return
      }
      switch (reason) {
        case 'generator_unavailable':
          setError('이미지를 만드는 모델을 쓸 수 없습니다. 모델 화면의 「이미지 만들기」를 확인한 뒤 다시 시도하세요.')
          break
        case 'personal_generator_unavailable':
          setError('이 Keeper에 연결된 개인 계정에서 이미지를 생성할 수 없습니다. 이 Keeper의 모델이 이미지를 만들 수 있는지 확인하세요.')
          break
        case 'provider_account_busy':
          setError('연결된 이미지 생성 계정이 사용 중입니다. 잠시 뒤 같은 요청을 다시 시도하세요.')
          break
        case 'equipment_unavailable':
          setError('Keeper의 장비를 읽을 수 없습니다. 장비를 확인한 뒤 다시 시도하세요.')
          break
        case 'generation_failed':
          setError('이미지를 만드는 모델에서 엽서 이미지를 받지 못했습니다. 다시 시도하세요.')
          break
        case 'invalid_generated_image':
        case 'generation_outcome_unknown':
          if (action === 'draw' && unansweredDraws.get(path) === id) unansweredDraws.delete(path)
          setError('이 요청의 엽서를 확인할 수 없습니다. 다시 그리기를 누르면 새 요청을 보냅니다.')
          break
        case 'generation_in_progress':
          setError('이 판본을 그리고 있습니다. 잠시 뒤 같은 요청을 다시 확인하세요.')
          break
        default:
          setError(message)
      }
    } finally {
      active.current = null
      if (!controller.signal.aborted && isEpochCurrent(epoch)) setBusy(null)
    }
  }

  return html`
    <section ref=${panel} tabIndex="-1" className="kp-card" aria-label="기억 엽서">
      <div className="kp-card-head">
        <h3>기억 엽서</h3>
        <button type="button" className="btn-ghost btn-compact" onClick=${onClose}>엽서 닫기</button>
      </div>
      <blockquote className="kp-postcard-claim kp-wrap-text">${fact.claim}</blockquote>
      <${KeeperReadNotice} label="엽서" read=${read} />
      ${read.received && inventory && html`
        ${shown && html`
          <figure className="kp-postcard-figure">
            <${PostcardImage} key=${shown} src=${resolveWorkspaceUrl(`${path}/${shown}/image`)}
              label=${`${keeper}의 기억 엽서 · 판본 ${index + 1}`} />
            <figcaption className="kp-lifecycle-bar">
              <label>판본
                <select className="kp-input" disabled=${busy !== null} value=${shown}
                  onInput=${(event: SyntheticEvent) => {
                    setPreviewId((event.currentTarget as HTMLSelectElement).value)
                    setError(null)
                  }}>
                  ${versions.map(({ version_id }, i) => html`
                    <option key=${version_id} value=${version_id}>
                      ${i + 1}${saved === version_id ? ' · 보관 중' : ''}
                    </option>
                  `)}
                </select>
              </label>
              ${shown !== saved && html`<button type="button" className="btn-primary" disabled=${busy !== null}
                onClick=${() => void write('select')}>${busy === 'select' ? '보관 중…' : '이 판본 보관'}</button>`}
            </figcaption>
          </figure>
        `}
        <div className="kp-postcard-draw">
          <p>그리기를 누르면 이 기억의 문장이 이미지를 만드는 모델에 전달됩니다.</p>
          <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${() => void write('draw')}>
            ${busy === 'draw' ? '엽서 그리는 중…' : retryId ? '같은 요청 다시 시도' : shown ? '다시 그리기' : '엽서 그리기'}
          </button>
        </div>
      `}
      ${error && html`<p className="ap-error" role="alert">${error}</p>`}
    </section>
  `
}
