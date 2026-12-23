import '../../components/common/rich-code-preview.css'
import './music-studio.css'
import { html } from '../../lib/html'
import { useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { ROUTE, entityPath, musicStudioLink } from '../../routes/paths'
import { navigate, type ResolvedRoute } from '../../routes/router'
import {
  activeMusicCapability,
  bindMusicStudio,
  musicBytesToBase64,
  musicCapability,
  refreshMusicInstallation,
  useMusicInstallation,
  type CompanionRevision,
} from '../../api/music'
import { sanitizeHtml } from '../../lib/dompurify'
import {
  loadAlphaTab,
  loadSoundFontBytes,
  measureScoreRenderWidth,
  parseSmfBytes,
  renderScoreToSvgChunks,
  resolveAlphaTabThemePalette,
  WebAudioSynthOutput,
  type ScoreProfileChoice,
} from '../../components/common/alphatab-score'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { installationAddressOf, readLaneAddons } from './addon-address'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from './types'
import { lastMusicProject, recallMusicDraft, rememberMusicDraft } from './music-drafts'
import { studioNotePreview, type NoteSound, type NoteTiming } from './music-preview'
import { studioSynth } from './music-player'
import { swapSong } from './music-song-swap'

/** Where the running Music lane's studio lives, as seen from one address. */
type Placement =
  | { readonly kind: 'here' }
  | { readonly kind: 'checking' }
  | { readonly kind: 'elsewhere'; readonly address: string }
  | { readonly kind: 'nowhere' }
  | { readonly kind: 'unread'; readonly reason: string }

function placementOf(addons: Observed<LaneAddonsPayload>, instanceId: string, installationId: string): Placement {
  switch (addons.kind) {
    case 'loading':
      return { kind: 'checking' }
    case 'value': {
      const address = installationAddressOf(addons.data, instanceId)
      if (address === installationId) return { kind: 'here' }
      // A stale list can predate the lane's current worker. It is read again
      // before the address is called wrong.
      if (addons.stale) return { kind: 'checking' }
      return address === undefined ? { kind: 'nowhere' } : { kind: 'elsewhere', address }
    }
    case 'failed':
      return { kind: 'unread', reason: `Add-on 목록을 읽지 못했습니다: ${addons.error.message}` }
    case 'absent':
    case 'unreported':
      return { kind: 'unread', reason: addons.reason ?? '서버가 Add-on 목록을 알려 주지 않았습니다.' }
  }
}

function placementMessage(placement: Exclude<Placement, { readonly kind: 'here' }>): string {
  switch (placement.kind) {
    case 'checking':
      return 'Music Studio Lane 을 가진 Add-on 설치 확인 중…'
    case 'elsewhere':
      return `실행 중인 Music Studio Lane 은 다른 Add-on 설치(${placement.address})에 있습니다.`
    case 'nowhere':
      return '실행 중인 Music Studio Lane 을 가진 Add-on 설치를 찾지 못했습니다. Lanes → Add-ons 에서 확인하세요.'
    case 'unread':
      return placement.reason
  }
}

/**
 * What the studio says when the companion on the server's PATH is not the one
 * the server was built from (#57537). Studio still opens. A companion missing
 * from PATH already has the install message, so it gets no second one.
 */
export function companionNotice(companion: CompanionRevision): string | null {
  const built = (expected: string) => `서버가 기대하는 리비전은 ${expected.slice(0, 12)}입니다.`
  switch (companion.state) {
    case 'matches':
      return null
    case 'differs':
      return `설치된 Music 동반 프로그램은 ${companion.actual.slice(0, 12)}이고, ${built(companion.expected)} `
        + 'Studio는 설치된 쪽 코드로 열립니다. 서버와 같은 버전에서 scripts/install-alphatex.sh 를 다시 실행하세요.'
    case 'unknown':
      switch (companion.reason.kind) {
        case 'not_on_path':
          return null
        case 'unresolved':
          return `Music 동반 프로그램의 리비전을 읽지 못했습니다(${companion.reason.detail}). ${built(companion.expected)}`
        case 'not_revisioned':
          return `Music 동반 프로그램 폴더에 리비전 이름이 없습니다(${companion.reason.detail}). ${built(companion.expected)}`
      }
  }
}

export interface MusicStudioProps {
  /** The address the workspace is drawn for. */
  readonly route: ResolvedRoute
  readonly installationId: string
}

/**
 * The Music Studio of one Add-on installation, at
 * `#/lanes/addons/<installation_id>/studio`. The companion serves the studio
 * module; this view loads it into the host node and hands it the active Music
 * lane. The view follows the lane's lifecycle itself, so a restarted lane
 * remounts the studio while it is open.
 *
 * The studio mounts only at the address of the installation that holds the
 * running lane. Another address, such as a bookmark kept after the lane moved,
 * says where the studio is instead, so the Add-on menu never marks one
 * installation while the studio edits another's lane.
 */
export function MusicStudio({ route, installationId }: MusicStudioProps) {
  const available = useMusicInstallation(true)
  const host = useRef<HTMLDivElement>(null)
  const [error, setError] = useState('')
  const project = route.query.project
  const epoch = sessionEpoch.value
  const capability = activeMusicCapability()
  const latestCapability = musicCapability()
  const notice = latestCapability ? companionNotice(latestCapability.companion) : null
  const revision = capability?.revision
  const incarnation = capability?.lane.incarnation
  const instance = capability?.lane.instance_id
  const addons = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  // The worker the last list read was sent for. A list read before the lane's
  // current worker was known does not name it, so it places nothing.
  const [listedFor, setListedFor] = useState<string | undefined>(undefined)
  const placement: Placement | undefined = instance === undefined
    ? undefined
    : listedFor === instance ? placementOf(addons, instance, installationId) : { kind: 'checking' }
  const placed = placement?.kind === 'here'
  const checking = placement?.kind === 'checking'
  // The Add-on list places the studio, and the top bar's Add-on menu lists
  // the same read. It is read once the Music lane is known and again whenever
  // the lane runs under a new worker.
  const known = available !== 'loading'
  useEffect(() => {
    if (!known) return
    setListedFor(instance)
    void readLaneAddons('manual')
  }, [epoch, known, instance])
  // A list that is still unsettled is read again whenever it changes: an
  // answer that lands after an invalidation is kept stale, and nothing else
  // reads it. A read already in flight is joined, not repeated.
  useEffect(() => {
    if (checking) void readLaneAddons('mount')
  }, [checking, addons])
  useEffect(() => {
    const node = host.current
    if (available !== 'active' || !placed || !revision || !node) return
    const abort = new AbortController()
    let cleanup: (() => void) | undefined
    const style = document.createElement('link')
    style.rel = 'stylesheet'
    style.href = resolveWorkspaceUrl(`/api/v1/music/assets/${revision}/studio.css`)
    document.head.append(style)
    const asset = new URL(resolveWorkspaceUrl(`/api/v1/music/assets/${revision}/studio.mjs`), location.origin)
    if (asset.origin !== location.origin) {
      style.remove()
      setError('선택한 작업공간의 Dashboard에서 Music을 여세요.')
      return
    }
    const url = asset.href
    setError('')
    void Promise.all([import(/* @vite-ignore */ url), loadAlphaTab(), bindMusicStudio(abort.signal)])
      .then(([module, engine, { command, keeperAccess, recordDiagnostic, follow }]) => {
        if (abort.signal.aborted || currentSessionEpoch() !== epoch) return
        cleanup = module.mountStudio(node, {
          project,
          signal: abort.signal,
          encode: musicBytesToBase64,
          lastProject: lastMusicProject(),
          recall: (id: string) => (epoch === currentSessionEpoch() ? recallMusicDraft(id) : undefined),
          remember: (id: string, snapshot: unknown, unsaved: boolean) => {
            if (epoch === currentSessionEpoch()) rememberMusicDraft(id, snapshot, unsaved)
          },
          previewMidi: (channel: number, sound: NoteSound, pitch: number, velocity: number, timing?: NoteTiming) =>
            studioNotePreview(engine, channel, sound, pitch, velocity, timing),
          command,
          keeperAccess,
          recordDiagnostic,
          follow,
          playingState: engine.synth.PlayerState.Playing,
          score: (bytes: Uint8Array) => engine.importer.ScoreLoader.loadScoreFromBytes(bytes),
          drawScore: (
            target: HTMLElement,
            score: ReturnType<typeof engine.importer.ScoreLoader.loadScoreFromBytes>,
            track: number,
            profile: ScoreProfileChoice,
          ) => {
            const bars = new Map<number, { x: number; y: number; w: number; h: number }>()
            const svg = renderScoreToSvgChunks(
              engine,
              score,
              measureScoreRenderWidth(target),
              profile,
              resolveAlphaTabThemePalette(target),
              track,
              (index, box) => bars.set(index, box),
            )
            target.innerHTML = sanitizeHtml(svg.join(''))
            return bars
          },
          createSynth: () => studioSynth(engine, new WebAudioSynthOutput(), 320),
          swapSong: (synth: InstanceType<typeof engine.synth.AlphaSynth>, song: InstanceType<typeof engine.midi.MidiFile>) =>
            swapSong(engine, synth, song),
          loadSoundFont: loadSoundFontBytes,
          readSmf: (bytes: Uint8Array) => parseSmfBytes(engine, bytes).midiFile,
        })
      })
      .catch((reason) => {
        if (!abort.signal.aborted) setError(reason instanceof Error ? reason.message : String(reason))
      })
    return () => {
      abort.abort()
      cleanup?.()
      style.remove()
    }
  }, [available, placed, project, epoch, revision, instance, incarnation])
  // The companion's studio.css sizes the host through `.wk-music > div:last-child`,
  // so the wrapper keeps that class name wherever the studio is mounted.
  return html`<div className="wk-music rt-music-studio">
    ${available === 'loading' && html`<p role="status">Music 설치 확인 중…</p>`}
    ${(available === 'absent' || available === 'inactive' || available === 'unavailable') &&
    html`<p>
      ${available === 'absent'
        ? 'Music Studio companion을 설치한 뒤 Lanes → Add-ons에서 Music Studio Lane을 연결하세요.'
        : available === 'inactive'
          ? `Music Studio 동반 프로그램(${latestCapability?.state === 'inactive' ? latestCapability.revision.slice(0, 12) : '설치됨'})은 준비되었으나 일치하는 Music Studio Lane이 실행 중이지 않습니다. Lanes → Add-ons에서 연결 상태와 리비전을 확인하세요.`
        : 'Music Add-on 을 확인할 수 없습니다.'}
      ${available === 'inactive' && html`
        <button type="button" className="btn-ghost btn-compact" onClick=${() => navigate(entityPath(ROUTE.lanesAddons, installationId))}>
          Add-on 설치 보기
        </button>
      `}
      <button type="button" className="btn-ghost btn-compact" onClick=${() => void refreshMusicInstallation(currentSessionEpoch())}>
        다시 확인
      </button>
    </p>`}
    ${notice && html`<p role="status" data-testid="music-companion-revision">${notice}</p>`}
    ${available === 'active' && placement !== undefined && placement.kind !== 'here' && html`
      <p role=${placement.kind === 'checking' ? 'status' : 'alert'}>
        ${placementMessage(placement)}
        ${placement.kind === 'elsewhere' && html`
          <button type="button" className="btn-ghost btn-compact" onClick=${() => navigate(musicStudioLink(placement.address, project))}>
            그 설치의 Music Studio 열기
          </button>
        `}
        <button type="button" className="btn-ghost btn-compact" onClick=${() => void readLaneAddons('manual')}>
          다시 확인
        </button>
      </p>
    `}
    ${error &&
    html`<p role="alert">
      ${error}
      <button type="button" className="btn-ghost btn-compact" onClick=${() => void refreshMusicInstallation(currentSessionEpoch())}>
        설치 다시 확인
      </button>
    </p>`}
    <div ref=${host}></div>
  </div>`
}
