import '../../components/common/rich-code-preview.css'
import './music-studio.css'
import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { currentSessionEpoch, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { ROUTE, entityPath } from '../../routes/paths'
import { currentRoute, navigate } from '../../routes/router'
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
import { readLaneAddons } from './addon-address'
import { lastMusicProject, recallMusicDraft, rememberMusicDraft } from './music-drafts'
import { studioNotePreview, type NoteTiming } from './music-preview'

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

/**
 * The Music Studio of one Add-on installation, at
 * `#/runtime/addons/<installation_id>/studio`. The companion serves the studio
 * module; this view loads it into the host node and hands it the active Music
 * lane. The view follows the lane's lifecycle itself, so a restarted lane
 * remounts the studio while it is open.
 */
export function MusicStudio({ installationId }: { installationId: string }) {
  const available = useMusicInstallation(true)
  const host = useRef<HTMLDivElement>(null)
  const [error, setError] = useState('')
  const project = currentRoute.value.query.project
  const epoch = sessionEpoch.value
  const capability = activeMusicCapability()
  const latestCapability = musicCapability()
  const notice = latestCapability ? companionNotice(latestCapability.companion) : null
  const revision = capability?.revision
  const incarnation = capability?.lane.incarnation
  const instance = capability?.lane.instance_id
  // The top bar's Add-on menu lists the Add-on read and sends none of its own.
  // A studio opened straight from its address fills that read, so the menu
  // shows this installation as on the Add-ons tab.
  useEffect(() => {
    void readLaneAddons('mount')
  }, [epoch])
  useEffect(() => {
    const node = host.current
    if (available !== 'active' || !revision || !node) return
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
      .then(([module, engine, { command, keeperAccess, recordDiagnostic }]) => {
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
          previewMidi: (channel: number, program: number, pitch: number, velocity: number, timing?: NoteTiming) =>
            studioNotePreview(engine, channel, program, pitch, velocity, timing),
          command,
          keeperAccess,
          recordDiagnostic,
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
          createSynth: () => new engine.synth.AlphaSynth(new WebAudioSynthOutput(), 320),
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
  }, [available, project, epoch, revision, instance, incarnation])
  // The companion's studio.css sizes the host through `.wk-music > div:last-child`,
  // so the wrapper keeps that class name wherever the studio is mounted.
  return html`<div class="wk-music rt-music-studio">
    ${available === 'loading' && html`<p role="status">Music 설치 확인 중…</p>`}
    ${(available === 'absent' || available === 'inactive' || available === 'unavailable') &&
    html`<p>
      ${available === 'absent'
        ? 'Music Studio companion을 설치한 뒤 Runtime → Add-ons에서 Music Studio Lane을 연결하세요.'
        : available === 'inactive'
          ? `Music Studio 동반 프로그램(${latestCapability?.state === 'inactive' ? latestCapability.revision.slice(0, 12) : '설치됨'})은 준비되었으나 일치하는 Music Studio Lane이 실행 중이지 않습니다. Runtime → Add-ons에서 연결 상태와 리비전을 확인하세요.`
        : 'Music 애드온을 확인할 수 없습니다.'}
      ${available === 'inactive' && html`
        <button type="button" class="btn-ghost btn-compact" onClick=${() => navigate(entityPath(ROUTE.runtimeAddons, installationId))}>
          Add-on 설치 보기
        </button>
      `}
      <button type="button" class="btn-ghost btn-compact" onClick=${() => void refreshMusicInstallation(currentSessionEpoch())}>
        다시 확인
      </button>
    </p>`}
    ${notice && html`<p role="status" data-testid="music-companion-revision">${notice}</p>`}
    ${error &&
    html`<p role="alert">
      ${error}
      <button type="button" class="btn-ghost btn-compact" onClick=${() => void refreshMusicInstallation(currentSessionEpoch())}>
        설치 다시 확인
      </button>
    </p>`}
    <div ref=${host}></div>
  </div>`
}
