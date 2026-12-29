import { useCallback, useLayoutEffect, useReducer, useRef, useState, type ChangeEvent } from 'react'
import { authSession, canManageWorkspaceContent } from '../../../core/auth'
import { observerConnected, observerStreamLost, viewProvenance } from '../../../core/observer'
import { html } from '../../../lib/html'
import { PICTURE_IDS, PICTURE_NAMES, pictureId, type PictureId } from '../../../lib/picture-names'
import { pictureChoice, reducedMotion, userPrefs } from '../../../lib/user-prefs'
import { useDisplayedPicture } from '../../../lib/workspace-picture'
import { ROUTE } from '../../../routes/paths'
import { CuratorConflicts } from '../curator-conflicts'
import { Guide, type Citation } from './guide'
import { memoryRange, retarget, type Draft } from './question-target'
import { Inspector } from './inspector'
import { choose, legendFor, openPlace, VOICES, WorldMap } from './map'
import type { Selection } from './narration'
import { readingScene } from './scene'
import { useScene, type LiveWorldProps } from './use-scene'
import './live-world.css'

function sameSelection(a: Selection | null, b: Selection | null) {
  if (!a || !b) return a === b
  if (a.place !== b.place || a.key !== b.key || a.compareTo !== b.compareTo) return false
  if (a.collection || b.collection) return a.collection === b.collection
  return a.key !== null || a.follow === b.follow
}

export function LiveWorld(props: LiveWorldProps) {
  const { scope: memoryScope, setScope: setMemoryScope } = props
  const { scene, refresh } = useScene(props, memoryScope)
  const [pick, setPick] = useState<Selection | null>(null)
  const [draft, compose] = useState<Draft | null>(null)
  // Following becomes a pin when typing starts. A deliberate selection in
  // the archive changes the paper independently from an unfinished question.
  const shown = pick?.place === 'memory' && (pick.collection || !pick.follow) ? pick : draft?.target?.pick ?? pick
  // Start a new guide on a deliberate selection. Binding the first row
  // after a read or clearing a draft must not replace the focused input.
  const [selection, nextSelection] = useReducer((id: number) => id + 1, 0)
  function select(next: Selection | null) {
    // In follow mode a question pins the displayed record. Reselecting
    // that row is harmless, but asking to follow again is a real change.
    if (sameSelection(shown, next)) {
      if (!sameSelection(pick, next)) setPick(next)
      return
    }
    const switchRange = pick?.place === 'memory' && next?.place === 'memory' && (pick.collection || next.collection)
    const browsing = next?.place === 'memory' && next.key !== null && draft?.target?.pick.place === 'memory'
    compose(switchRange && draft && next ? retarget(scene, next, draft)
      : browsing && !draft?.answered ? draft : null)
    nextSelection()
    setPick(next)
  }
  const map = useRef<HTMLDivElement>(null)
  const guide = useRef<HTMLElement>(null)
  const conflicts = useRef<HTMLDivElement>(null)
  const search = useRef<HTMLInputElement>(null)
  const reading = pick?.place === 'memory'
  // The archive can open before the first response, or switch to a scope
  // that has not answered yet. Never replace a bound draft on arrival.
  const first = scene.memory.records[0]
  useLayoutEffect(() => {
    if (first && pick?.place === 'memory' && !pick.collection && !pick.key && !pick.follow) {
      setPick(choose(first))
    }
  }, [first, pick])
  const requestedSearch = useRef(false)
  useLayoutEffect(() => {
    if (!reading || !requestedSearch.current) return
    requestedSearch.current = false
    search.current?.focus({ preventScroll: true })
    // On a phone the two panes stack. Reveal both on deliberate entry
    // without scrolling the page again when records arrive.
    search.current?.closest('.wl-browser')?.scrollIntoView?.({ block: 'nearest' })
  }, [reading])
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
  const { lastRead } = props
  const view = { scene: readingScene(scene), picture, pick: shown, select }
  function jumpTo(element: HTMLElement | null) {
    element?.focus({ preventScroll: true })
    element?.scrollIntoView?.({ block: 'start' })
  }
  return html`<section className="wl-world" data-illustration=${artwork ?? undefined}
    data-motion=${connected && !reducedMotion.value && !reading} data-memory=${reading} aria-label="세계 보기">
    <header className="wl-flex">
      <div className="wl-actions">
        <a href=${`#${ROUTE.knowledgeMemory}`}>← 월드 메모리</a>
        <h1>세계 보기</h1>
        <span className="wl-live" data-connected=${connected && !lastRead}>
          ${lost ? '연결 끊김 · 마지막 관측' : lastRead
            ? `마지막 조회 ${new Date(lastRead.at).toLocaleTimeString('ko-KR', { hour12: false })} · ${lastRead.failed ? '갱신 실패' : '갱신 중'}`
            : connected ? '실시간' : '최근 조회'}
        </span>
        <span className="sr-only" role="status">${lost ? '관측 연결이 끊겼습니다.'
          : lastRead?.failed ? '기억을 다시 읽지 못했습니다.' : ''}</span>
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
        ${!reading && html`<button type="button" className="btn-primary btn-sm" onClick=${() => {
          requestedSearch.current = true
          select(openPlace(scene, 'memory'))
        }}>기억 찾기</button>`}
        ${canAsk && html`<button type="button" className="wl-jump btn-ghost btn-sm"
          onClick=${() => jumpTo(guide.current)}>해설로 이동 ↓</button>`}
      </div>
    </header>
    <div ref=${map}><${WorldMap} ...${view} citation=${citation} /></div>
    <div className="wl-reading">
      <${Inspector} key=${pick?.place ?? 'all'} ...${view} searchRef=${search}
        showConflicts=${() => jumpTo(conflicts.current)} />
      ${reading && html`<div tabIndex=${-1} ref=${conflicts} className="wl-conflicts"><${CuratorConflicts} /></div>`}
      ${canAsk ? html`<${Guide} key=${JSON.stringify([picture, selection, pick?.collection ? memoryRange(scene)
        : !pick || pick.place === 'memory' ? memoryScope : null])}
          scene=${scene} pick=${reading ? shown : pick} returnTo=${select} anchor=${guide} limits=${props.limits} lastRead=${lastRead}
          draft=${draft} compose=${compose}
          theme=${`${title} · ${legendFor(picture)}`} speaker=${VOICES[picture]} connected=${connected} lost=${lost} point=${point} />`
        : html`<aside><h2>${VOICES[picture]}</h2>
            <p>장소와 Keeper를 누르면 기록과 원문을 볼 수 있습니다. 모델 해설은 쓰기 권한이 있는 관리자에게 열립니다.</p>
          </aside>`}
    </div>
  </section>`
}
