import '../../components/common/rich-code-preview.css'
import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { currentSessionEpoch, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { currentRoute } from '../../routes/router'
import {
  activeMusicCapability,
  bindMusicStudio,
  musicBytesToBase64,
  refreshMusicInstallation,
  useMusicInstallation,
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
import { lastMusicProject, recallMusicDraft, rememberMusicDraft } from './music-drafts'
import { studioNotePreview, type NoteTiming } from './music-preview'

export function MusicTab() {
  const available = useMusicInstallation()
  const host = useRef<HTMLDivElement>(null)
  const [error, setError] = useState('')
  const project = currentRoute.value.query.project
  const epoch = sessionEpoch.value
  const capability = activeMusicCapability()
  const revision = capability?.revision
  const incarnation = capability?.lane.incarnation
  const instance = capability?.lane.instance_id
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
  return html`<div class="wk-music wk-scroll-body">
    ${available === 'loading' && html`<p role="status">Music 설치 확인 중…</p>`}
    ${(available === 'absent' || available === 'inactive' || available === 'unavailable') &&
    html`<p>
      ${available === 'absent'
        ? 'Music Studio companion을 설치한 뒤 Runtime → Add-ons에서 Music Studio Lane을 연결하세요.'
        : available === 'inactive' ? 'Music Studio Lane이 실행 중일 때 열 수 있습니다. Runtime → Add-ons에서 연결 상태를 확인하세요.'
        : 'Music 애드온을 확인할 수 없습니다.'}
      <button type="button" onClick=${() => void refreshMusicInstallation(currentSessionEpoch())}>
        다시 확인
      </button>
    </p>`}
    ${error &&
    html`<p role="alert">
      ${error}
      <button type="button" onClick=${() => void refreshMusicInstallation(currentSessionEpoch())}>
        설치 다시 확인
      </button>
    </p>`}
    <div ref=${host}></div>
  </div>`
}
