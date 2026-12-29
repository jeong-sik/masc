import { useCallback, useRef, useState, type ChangeEvent } from 'react'
import { authSession, canManageWorkspaceContent } from '../../../core/auth'
import { observerConnected, observerStreamLost, viewProvenance } from '../../../core/observer'
import { html } from '../../../lib/html'
import { PICTURE_IDS, PICTURE_NAMES, pictureId, type PictureId } from '../../../lib/picture-names'
import { pictureChoice, reducedMotion, userPrefs } from '../../../lib/user-prefs'
import { useDisplayedPicture } from '../../../lib/workspace-picture'
import { ROUTE } from '../../../routes/paths'
import { CuratorConflicts } from '../curator-conflicts'
import { Guide, memoryRange, retarget, type Citation, type Draft } from './guide'
import { Inspector } from './inspector'
import { legendFor, VOICES, WorldMap } from './map'
import type { Selection } from './narration'
import type { MemoryScope } from './scene'
import { useScene, type LiveWorldProps } from './use-scene'
import './live-world.css'

export function LiveWorld(props: LiveWorldProps) {
  const [memoryScope, setMemoryScope] = useState<MemoryScope>('changes')
  const { scene, refresh } = useScene(props, memoryScope)
  const [pick, setPick] = useState<Selection | null>(null)
  const [draft, compose] = useState<Draft | null>(null)
  function select(next: Selection | null) {
    const switchRange = pick?.place === 'memory' && next?.place === 'memory' && (pick.collection || next.collection)
    compose(switchRange && draft && next ? retarget(scene, next, draft.words) : null)
    setPick(next)
  }
  const map = useRef<HTMLDivElement>(null)
  const guide = useRef<HTMLElement>(null)
  const [citation, setCitation] = useState<Citation | null>(null)
  const point = useCallback((value: Citation | null, reveal = false) => {
    setCitation(value)
    if (reveal) map.current?.scrollIntoView?.({ block: 'nearest' })
  }, [])
  const [override, setOverride] = useState<PictureId | null>(null)
  const picture = override ?? pictureId(userPrefs.value.lanesLook) ?? pictureChoice().selected ?? 'city'
  const { artwork } = pictureChoice(picture)
  useDisplayedPicture(artwork)
  const canAsk = canManageWorkspaceContent(authSession.value)
  const connected = observerConnected.value && viewProvenance.value === 'LIVE SSE'
  const lost = observerStreamLost.value
  const title = PICTURE_NAMES[picture].ko
  const view = { scene, picture, pick: draft?.target?.pick ?? pick, select }
  return html`<section className="wl-world" data-illustration=${artwork ?? undefined}
    data-motion=${connected && !reducedMotion.value} aria-label="세계 보기">
    <header className="wl-flex">
      <div className="wl-actions">
        <a href=${`#${ROUTE.knowledgeMemory}`}>← 월드 메모리</a>
        <h1>${title}</h1>
        <span className="wl-live" data-connected=${connected} role="status">
          ${connected ? '실시간' : lost ? '연결 끊김 · 마지막 관측' : '최근 조회'}
        </span>
      </div>
      <div className="wl-actions">
        <select aria-label="세계 테마" value=${picture}
          onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
            compose(null)
            setOverride(pictureId(event.currentTarget.value))
          }}>
          ${PICTURE_IDS.map(id => html`<option key=${id} value=${id}>${PICTURE_NAMES[id].ko}</option>`)}
        </select>
        <select aria-label="기억 범위" value=${memoryScope}
          onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
            const scope = event.currentTarget.value
            if (scope !== 'changes' && scope !== 'current') return
            setMemoryScope(scope)
            // Keep an unfinished question bound until the reader explicitly
            // chooses a replacement. Changing scope must never start a call.
            if (pick?.place === 'memory' && !pick.collection) setPick({ place: 'memory', key: null })
          }}>
          <option value="changes">기간 내 변경</option>
          <option value="current">현재 공유 기억</option>
        </select>
        <button type="button" className="btn-ghost btn-sm" onClick=${refresh}>다시 읽기</button>
        ${canAsk && html`<button type="button" className="wl-jump btn-ghost btn-sm" onClick=${() => {
          guide.current?.focus({ preventScroll: true })
          guide.current?.scrollIntoView({ block: 'start' })
        }}>해설로 이동 ↓</button>`}
      </div>
    </header>
    <div ref=${map}><${WorldMap} ...${view} citation=${citation} /></div>
    <div className="wl-reading">
      <${Inspector} key=${pick?.place ?? 'all'} ...${view} />
      ${canAsk ? html`<${Guide} key=${JSON.stringify([picture, pick, pick?.collection ? memoryRange(scene)
        : !pick || pick.place === 'memory' ? memoryScope : null])}
          scene=${scene} pick=${pick} anchor=${guide} limits=${props.limits}
          draft=${draft} compose=${compose}
          theme=${`${title} · ${legendFor(picture)}`} speaker=${VOICES[picture]} connected=${connected} lost=${lost} point=${point} />`
        : html`<aside><h2>${VOICES[picture]}</h2>
            <p>장소와 Keeper를 누르면 기록과 원문을 볼 수 있습니다. 모델 해설은 쓰기 권한이 있는 관리자에게 열립니다.</p>
          </aside>`}
    </div>
    ${view.pick?.place === 'memory' && html`<${CuratorConflicts} />`}
  </section>`
}
