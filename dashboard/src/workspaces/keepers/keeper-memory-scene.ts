import { html } from 'htm/preact'
import { useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import type { KeeperScene } from '../../lib/keeper-portrait'
import { Schema } from '../../lib/wire-schema'

const Revision = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const Moment = Schema.NonNegativeInt.pipe(Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER))
const Frame = Schema.Struct({
  state: Schema.Literal('missing', 'in_progress', 'outcome_unknown', 'ready'),
  revision: Revision,
  source_revision: Revision,
  moment: Moment,
  refresh_after_ms: Schema.NonNegativeInt,
})
type Frame = Schema.Schema.Type<typeof Frame>
type Painting = Pick<Frame, 'revision' | 'moment' | 'source_revision'>
const decodeScene = Schema.decodeUnknownSync(Schema.Union(
  Schema.Struct({ state: Schema.Literal('empty') }),
  Frame,
), { onExcessProperty: 'error' })

type View =
  | { kind: 'loading' | 'empty' | 'drawing' | 'unknown' }
  | { kind: 'ready'; painting: Painting }
  | { kind: 'unavailable' | 'error'; message: string }

function failure(error: ApiError): View {
  const reason = error.code ?? error.message
  if (error.kind === 'unauthorized' || error.kind === 'forbidden') {
    return { kind: 'error', message: '이 Keeper의 기억 장면을 볼 권한이 없습니다.' }
  }
  switch (reason) {
    case 'generator_unavailable':
    case 'personal_generator_unavailable':
      return { kind: 'unavailable', message: '이 Keeper가 사용할 수 있는 이미지 생성 모델이 없습니다.' }
    case 'generator_temporarily_unavailable':
      return { kind: 'error', message: '이미지 생성 모델이 잠시 요청을 받을 수 없습니다.' }
    case 'provider_account_busy':
      return { kind: 'error', message: '이미지 생성 계정이 사용 중입니다.' }
    case 'invalid_generated_image':
      return { kind: 'error', message: '이미지 생성 모델의 응답에서 그림을 읽을 수 없습니다.' }
    default:
      return { kind: 'error', message: error.message }
  }
}

function pinned(path: string, moment: number) {
  return path + '?moment=' + moment
}

// The compositor moves light over the original painting. A frame starts at a
// wall-clock phase, so switching scenes does not replay a fixed opening pose.
function ScenePainting({ path, painting, keeper, scene, label, onLoad, onError }: {
  readonly path: string; readonly painting: Painting; readonly scene: KeeperScene
  readonly keeper: string; readonly label: string
  readonly onLoad: (revision: string) => void; readonly onError: (revision: string) => void
}) {
  const url = resolveWorkspaceUrl(pinned(path + '/' + painting.revision + '/image', painting.moment))
  const phases = useMemo(() => {
    const elapsed = Date.now() / 1000
    const phase = Number.parseInt(painting.revision.slice(0, 8), 16) / 2 ** 32
    return {
      '--scene-light-delay': -((elapsed + 11 * phase) % 11) + 's',
      '--scene-air-delay': -((elapsed + 19 * phase) % 19) + 's',
      '--scene-light-x': (18 + (painting.moment % 63)) + '%',
    }
  }, [painting.moment, painting.revision])
  return html`
    <div class="kp-memory-painting" data-scene=${scene} style=${phases}>
      <img class="kp-portrait-preview" src=${url} alt=${`${keeper} · ${label}`} referrerpolicy="no-referrer"
        onLoad=${() => onLoad(painting.revision)} onError=${() => onError(painting.revision)} />
    </div>
    <a class="kp-scene-download" href=${url} download=${`${keeper}-${scene}`}>장면 저장</a>`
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
  const imageSettled = useRef<(revision: string, loaded: boolean) => void>(() => {})
  const recheck = useRef<() => void>(() => {})
  const retry = useRef<() => void>(() => {})

  useLayoutEffect(() => {
    const lifetime = new AbortController()
    const epoch = currentSessionEpoch()
    let waitingForPainting = false
    let loadedRevision: string | null = null
    let pendingRead: AbortController | null = null
    let pendingDraw: AbortController | null = null
    let checkTimer: ReturnType<typeof setTimeout> | undefined
    let moment: number | null = null
    let rolloverTimer: ReturnType<typeof setTimeout> | undefined
    let rolloverAt = Infinity
    let currentRevision: string | null = null
    let painting: Painting | null = null
    let attempt: { revision: string; state: 'posted' | 'uncertain' } | null = null
    // The last error, unknown or empty view a settled result showed. Hiding the
    // tab replaces it with loading; a same-edition miss on return shows it again.
    let settledView: View | null = null
    let recoveringRetiredMoment = false
    let reanchoringAtBoundary = false
    const current = () => !lifetime.signal.aborted && isEpochCurrent(epoch)
    function paintingSettled() {
      waitingForPainting = false
      if (performance.now() >= rolloverAt) scheduleRollover()
    }
    function showPainting(frame: Frame) {
      painting = frame
      settledView = null
      if (attempt?.state === 'uncertain') attempt = { ...attempt, state: 'posted' }
      recoveringRetiredMoment = false
      waitingForPainting = loadedRevision !== frame.revision
      setView({ kind: 'ready', painting })
      if (!waitingForPainting) paintingSettled()
    }
    function clearPainting(view: View) {
      if (view.kind === 'empty' || view.kind === 'unavailable') {
        pendingRead?.abort()
        pendingRead = null
        clearTimeout(checkTimer)
        clearTimeout(rolloverTimer)
        rolloverAt = Infinity
        moment = currentRevision = attempt = null
        recoveringRetiredMoment = reanchoringAtBoundary = false
      }
      painting = null
      loadedRevision = null
      settledView = view.kind === 'loading' ? null : view
      paintingSettled()
      setView(view)
    }
    function displayDrawing() {
      waitingForPainting = true
      settledView = null
      if (painting?.revision === failedImage.current) painting = null
      setView(painting ? { kind: 'ready', painting } : { kind: 'drawing' })
    }
    function later() {
      clearTimeout(checkTimer)
      checkTimer = setTimeout(() => { void refresh() }, 3000)
    }
    function scheduleRollover() {
      clearTimeout(rolloverTimer)
      if (Number.isFinite(rolloverAt) && !document.hidden) {
        rolloverTimer = setTimeout(() => {
          // Let a slow painter finish its pinned moment before starting another.
          if (!waitingForPainting && pendingDraw === null) void refresh(true)
        }, Math.max(0, rolloverAt - performance.now()))
      }
    }
    function recoverRetiredMoment() {
      if (recoveringRetiredMoment) {
        clearPainting({ kind: 'error', message: '새 장면의 시점을 확인할 수 없습니다.' })
        return
      }
      recoveringRetiredMoment = true
      clearPainting({ kind: 'loading' })
      void refresh(true)
    }
    async function draw(frame: Frame) {
      attempt = { revision: frame.revision, state: 'posted' }
      const controller = new AbortController()
      pendingDraw = controller
      displayDrawing()
      const result = await apiMutate('POST', pinned(path, frame.moment), { revision: frame.revision }, {
        cache: 'no-store', signal: controller.signal, decode: decodeScene,
      })
      if (!current() || controller.signal.aborted || currentRevision !== frame.revision) return
      pendingDraw = null
      if (!result.ok && (result.error.kind === 'network' || result.error.kind === 'timeout')) {
        // The server may have accepted this draw. Recheck the pinned moment.
        attempt = { revision: frame.revision, state: 'uncertain' }
        void refresh()
        return
      }
      // A hidden tab keeps the attempt: the pinned read on return settles the
      // outcome, and a same-edition miss then waits for the viewer's Retry.
      if (document.hidden) return
      if (result.ok && result.value.state === 'ready' && result.value.revision === frame.revision
        && result.value.moment === frame.moment && result.value.source_revision === frame.source_revision) {
        showPainting(result.value)
      } else if (result.ok) {
        clearPainting({ kind: 'error', message: '요청한 기억 장면의 판본을 확인할 수 없습니다.' })
      } else {
        const reason = result.error.code ?? result.error.message
        if (reason === 'scene_moment_retired') recoverRetiredMoment()
        else if (reason === 'scene_changed') {
          clearPainting({ kind: 'loading' })
          void refresh()
        } else if (reason === 'generation_in_progress') later()
        else if (reason === 'generation_outcome_unknown') clearPainting({ kind: 'unknown' })
        else clearPainting(failure(result.error))
      }
    }
    async function refresh(newMoment = false) {
      if (!current() || document.hidden) return
      pendingRead?.abort()
      clearTimeout(checkTimer)
      // Observer events that race the capture must not restore the old pin.
      if (newMoment) {
        clearTimeout(rolloverTimer)
        rolloverAt = Infinity
        moment = null
        currentRevision = null
        pendingDraw?.abort()
        pendingDraw = null
      }
      const pin = moment
      const controller = new AbortController()
      pendingRead = controller
      const result = await apiGet(pin === null ? path : pinned(path, pin),
        { cache: 'no-store', signal: controller.signal, decode: decodeScene })
      if (!current() || controller.signal.aborted || document.hidden) return
      pendingRead = null
      if (!result.ok) {
        pendingDraw?.abort()
        pendingDraw = null
        clearPainting(failure(result.error))
        if (pin !== null && (result.error.code ?? result.error.message) === 'scene_moment_retired') recoverRetiredMoment()
        return
      }
      const metadata = result.value
      if (metadata.state === 'empty') {
        pendingDraw?.abort()
        pendingDraw = null
        clearPainting({ kind: 'empty' })
        return
      }
      if (pin === null && metadata.refresh_after_ms === 0) {
        // The quarter can change while the server reads the current memories.
        if (!reanchoringAtBoundary) {
          reanchoringAtBoundary = true
          void refresh(true)
        } else {
          clearPainting({ kind: 'error', message: '새 장면의 시점을 확인할 수 없습니다.' })
        }
        return
      }
      if (pin !== null && pin !== metadata.moment) {
        clearPainting({ kind: 'error', message: '요청한 시점의 장면을 확인할 수 없습니다.' })
        return
      }
      if (pin === null) {
        reanchoringAtBoundary = false
        moment = metadata.moment
        rolloverAt = performance.now() + metadata.refresh_after_ms
        scheduleRollover()
      }
      if (painting?.source_revision !== metadata.source_revision) painting = null
      if (metadata.revision !== currentRevision) {
        pendingDraw?.abort()
        pendingDraw = null
        currentRevision = metadata.revision
        failedImage.current = null
        attempt = null
      }
      switch (metadata.state) {
        case 'ready':
          pendingDraw?.abort()
          pendingDraw = null
          if (failedImage.current !== metadata.revision) {
            showPainting(metadata)
          }
          break
        case 'missing':
          if (attempt?.revision !== metadata.revision) void draw(metadata)
          else if (attempt.state === 'uncertain') clearPainting({ kind: 'unknown' })
          else if (!pendingDraw && waitingForPainting) {
            clearPainting({ kind: 'error', message: '현재 시점의 그림을 확인할 수 없습니다.' })
          } else if (!pendingDraw && settledView !== null) setView(settledView)
          break
        case 'in_progress': displayDrawing(); later(); break
        case 'outcome_unknown': clearPainting({ kind: 'unknown' }); break
      }
    }
    const revalidate = () => { void refresh() }
    function visibility() {
      if (document.hidden) {
        loadedRevision = null
        clearTimeout(checkTimer)
        clearTimeout(rolloverTimer)
        pendingRead?.abort()
        setView({ kind: 'loading' })
      } else if (performance.now() >= rolloverAt && !pendingDraw && attempt?.state !== 'uncertain') {
        void refresh(true)
      } else {
        scheduleRollover()
        revalidate()
      }
    }
    retry.current = () => {
      failedImage.current = null
      if (attempt?.state !== 'uncertain') attempt = null
      if (recoveringRetiredMoment) moment = null
      recoveringRetiredMoment = false
      reanchoringAtBoundary = false
      setView({ kind: 'loading' })
      void refresh()
    }
    const changed = subscribeObserverFrames(frame => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('memory') || topics.includes('candle') || topics.includes('runtime_config')
        || topics.includes('runtime_resolved') || topics.includes('keeper_roster_changed')) void refresh()
    })
    const reconnect = subscribeObserverReconnect(revalidate)
    const resync = subscribeObserverResync(revalidate)
    window.addEventListener('focus', revalidate)
    document.addEventListener('visibilitychange', visibility)
    imageSettled.current = (revision, loaded) => {
      if (!current() || painting?.revision !== revision) return
      if (loaded) {
        loadedRevision = revision
        if (currentRevision === revision) paintingSettled()
      } else {
        failedImage.current = revision
        clearPainting({ kind: 'error', message: '현재 기억의 그림을 불러올 수 없습니다.' })
        revalidate()
      }
    }
    recheck.current = revalidate
    return () => {
      lifetime.abort()
      pendingRead?.abort()
      pendingDraw?.abort()
      clearTimeout(checkTimer)
      changed(); reconnect(); resync()
      window.removeEventListener('focus', revalidate)
      document.removeEventListener('visibilitychange', visibility)
      clearTimeout(rolloverTimer)
    }
  }, [path])

  useLayoutEffect(() => { recheck.current() }, [path, readKey])

  switch (view.kind) {
    case 'ready':
      return html`<${ScenePainting} key=${view.painting.source_revision} path=${path} scene=${scene}
        painting=${view.painting} keeper=${keeper} label=${label}
        onLoad=${(r: string) => imageSettled.current(r, true)}
        onError=${(r: string) => imageSettled.current(r, false)} />`
    case 'loading': return html`<p role="status">현재 기억을 확인하는 중…</p>`
    case 'drawing': return html`<p role="status">Keeper의 기억으로 ${label} 장면을 그리는 중…</p>`
    case 'empty': return html`<p role="status">장면에 담을 기억이 아직 없습니다.</p>`
    case 'unavailable':
    case 'unknown':
    case 'error':
      return html`<div class="kp-lifecycle-bar"><span role="alert">${'message' in view
        ? view.message : '이미 요청한 그림의 생성 결과를 아직 확인할 수 없습니다.'}</span>
        <button class="btn-ghost" type="button" onClick=${() => retry.current()}>다시 확인</button></div>`
  }
}
