import { html } from 'htm/preact'
import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import type { KeeperScene } from '../../lib/keeper-portrait'
import { Schema } from '../../lib/wire-schema'

const Revision = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const decodeScene = Schema.decodeUnknownSync(Schema.Union(
  Schema.Struct({ state: Schema.Literal('empty') }),
  Schema.Struct({ state: Schema.Literal('missing', 'in_progress', 'outcome_unknown', 'ready'), revision: Revision }),
), { onExcessProperty: 'error' })

type View =
  | { kind: 'loading' | 'empty' | 'drawing' | 'unknown' }
  | { kind: 'ready'; revision: string }
  | { kind: 'error'; message: string }

function failure(error: ApiError): View {
  const reason = error.code ?? error.message
  if (error.kind === 'unauthorized' || error.kind === 'forbidden') {
    return { kind: 'error', message: '이 Keeper의 기억 장면을 볼 권한이 없습니다.' }
  }
  switch (reason) {
    case 'generator_unavailable':
    case 'personal_generator_unavailable':
      return { kind: 'error', message: '이 Keeper가 사용할 수 있는 이미지 생성 모델이 없습니다.' }
    case 'provider_account_busy':
      return { kind: 'error', message: '이미지 생성 계정이 사용 중입니다.' }
    case 'invalid_generated_image':
      return { kind: 'error', message: '이미지 생성 모델의 응답에서 그림을 읽을 수 없습니다.' }
    default:
      return { kind: 'error', message: error.message }
  }
}

export function KeeperMemoryScene({ keeper, scene, label, readKey }: {
  readonly keeper: string
  readonly scene: KeeperScene
  readonly label: string
  readonly readKey: string
}) {
  const path = `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-scenes/${scene}`
  const [view, setView] = useState<View>({ kind: 'loading' })
  const failedImage = useRef<string | null>(null)
  const recheck = useRef<() => void>(() => {})
  const retry = useRef<() => void>(() => {})

  useLayoutEffect(() => {
    const lifetime = new AbortController()
    const epoch = currentSessionEpoch()
    let pendingRead: AbortController | null = null
    let pendingDraw: AbortController | null = null
    let checkTimer: ReturnType<typeof setTimeout> | undefined
    let currentRevision: string | null = null
    let attempt: { revision: string; state: 'posted' | 'uncertain' } | null = null
    const current = () => !lifetime.signal.aborted && isEpochCurrent(epoch)
    function later() {
      clearTimeout(checkTimer)
      checkTimer = setTimeout(() => { void refresh() }, 3000)
    }
    async function draw(revision: string) {
      attempt = { revision, state: 'posted' }
      const controller = new AbortController()
      pendingDraw = controller
      setView({ kind: 'drawing' })
      const result = await apiMutate('POST', path, { revision }, {
        cache: 'no-store', signal: controller.signal, decode: decodeScene,
      })
      if (!current() || controller.signal.aborted || currentRevision !== revision) return
      pendingDraw = null
      if (result.ok && result.value.state === 'ready' && result.value.revision === revision) {
        void refresh()
      } else if (result.ok) {
        setView({ kind: 'error', message: '요청한 기억 장면의 판본을 확인할 수 없습니다.' })
      } else {
        const reason = result.error.code ?? result.error.message
        if (reason === 'scene_changed') {
          setView({ kind: 'error', message: '그리는 동안 기억이 바뀌었습니다.' })
          void refresh()
        }
        else if (reason === 'generation_in_progress') later()
        else if (reason === 'generation_outcome_unknown') setView({ kind: 'unknown' })
        else if (result.error.kind === 'network' || result.error.kind === 'timeout') {
          // The server may have accepted the draw before the response was lost.
          attempt = { revision, state: 'uncertain' }
          void refresh()
        } else setView(failure(result.error))
      }
    }
    async function refresh() {
      if (!current()) return
      pendingRead?.abort()
      clearTimeout(checkTimer)
      const controller = new AbortController()
      pendingRead = controller
      const result = await apiGet(path, { cache: 'no-store', signal: controller.signal, decode: decodeScene })
      if (!current() || controller.signal.aborted) return
      pendingRead = null
      if (!result.ok) {
        pendingDraw?.abort()
        pendingDraw = null
        setView(failure(result.error))
        return
      }
      const metadata = result.value
      const revision = metadata.state === 'empty' ? null : metadata.revision
      if (revision !== currentRevision) {
        pendingDraw?.abort()
        pendingDraw = null
        currentRevision = revision
        failedImage.current = null
        attempt = null
      }
      switch (metadata.state) {
        case 'empty': setView({ kind: 'empty' }); break
        case 'ready':
          pendingDraw?.abort()
          pendingDraw = null
          if (attempt?.state === 'uncertain') attempt = { ...attempt, state: 'posted' }
          if (failedImage.current !== metadata.revision) setView({ kind: 'ready', revision: metadata.revision })
          break
        case 'missing':
          if (attempt?.revision !== metadata.revision) void draw(metadata.revision)
          else if (attempt.state === 'uncertain') setView({ kind: 'unknown' })
          break
        case 'in_progress':
          setView({ kind: 'drawing' })
          later()
          break
        case 'outcome_unknown': setView({ kind: 'unknown' }); break
      }
    }
    retry.current = () => {
      failedImage.current = null
      if (attempt?.state !== 'uncertain') attempt = null
      setView({ kind: 'loading' })
      void refresh()
    }
    const changed = subscribeObserverFrames(frame => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('memory') || topics.includes('candle') || topics.includes('runtime_config')
        || topics.includes('runtime_resolved') || topics.includes('keeper_roster_changed')) void refresh()
    })
    const reconnect = subscribeObserverReconnect(refresh)
    const resync = subscribeObserverResync(refresh)
    window.addEventListener('focus', refresh)
    recheck.current = refresh
    return () => {
      lifetime.abort()
      pendingRead?.abort()
      pendingDraw?.abort()
      clearTimeout(checkTimer)
      changed(); reconnect(); resync()
      window.removeEventListener('focus', refresh)
    }
  }, [path])

  useLayoutEffect(() => { recheck.current() }, [path, readKey])

  switch (view.kind) {
    case 'ready': {
      const url = resolveWorkspaceUrl(`${path}/${view.revision}/image`)
      return html`
        <img key=${url} class="kp-portrait-preview" src=${url} alt=${`${keeper} · ${label}`}
          referrerpolicy="no-referrer"
          onError=${() => {
            failedImage.current = view.revision
            setView({ kind: 'error', message: '현재 기억의 그림을 불러올 수 없습니다.' })
            recheck.current()
          }} />
        <a class="kp-scene-download" href=${url} download=${`${keeper}-${scene}`}>장면 저장</a>`
    }
    case 'loading': return html`<p role="status">현재 기억을 확인하는 중…</p>`
    case 'drawing': return html`<p role="status">Keeper의 기억으로 ${label} 장면을 그리는 중…</p>`
    case 'empty': return html`<p role="status">장면에 담을 기억이 아직 없습니다.</p>`
    case 'unknown':
    case 'error':
      return html`<div class="kp-lifecycle-bar"><span role="alert">${view.kind === 'error'
        ? view.message : '이미 요청한 그림의 생성 결과를 아직 확인할 수 없습니다.'}</span>
        <button class="btn-ghost" type="button" onClick=${() => retry.current()}>다시 확인</button></div>`
  }
}
