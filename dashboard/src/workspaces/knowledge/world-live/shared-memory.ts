import { useId, useLayoutEffect, useMemo, useRef, useState, type Dispatch, type RefObject, type SetStateAction } from 'react'
import { copyToClipboard } from '../../../components/common/copyable-code'
import { PeriodSwitch } from '../../../components/common/period-switch'
import { authSession, canManageWorkspaceContent } from '../../../core/auth'
import { observerStreamLost } from '../../../core/observer'
import { TIME_WINDOWS } from '../../../core/time-window'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import {
  MEMORY_ANALYSIS_PATH, MEMORY_CONFLICTS_PATH, MEMORY_HISTORY_PATH, MEMORY_JOB_PATH,
  MEMORY_RELATIONS_PATH, ROUTE, WORLD_LIVE_PATH,
} from '../../../routes/paths'
import { pushShellToast } from '../../../shell/shell-state'
import { CuratorConflicts } from '../curator-conflicts'
import type { ReaderSection } from '../world-memory-location'
import { lastReadLabel, useMemoryDistrict } from './current-memory'
import { Guide } from './guide'
import { CollectionOptions, CollectionSummary, RecordQueue, Replacements, Selected, timestamp, useReadingPosition } from './inspector'
import { choose } from './map'
import { findFocus, laterChange, sameSelection, WHOLE_MEMORY, type Selection } from './narration'
import { draftAfterSelection, memoryRange, type Draft } from './question-target'
import { useReadingResults, type ReadingPosition } from './reading-results'
import { unread, type District, type Scene } from './scene'
import type { LiveWorldProps } from './use-scene'
import { ProposalSources } from './world-proposal'
import './live-world.css'
import './shared-memory.css'

async function copyRecordLink(href: string) {
  const url = new URL(window.location.pathname, window.location.origin)
  url.hash = href
  if (await copyToClipboard(url.href)) pushShellToast('기록 링크를 복사했습니다.', 'success')
  else pushShellToast('기록 링크를 복사하지 못했습니다.', 'error')
}

const sections = [
  ['current', '현재 기억', ROUTE.knowledgeMemory],
  ['history', '변경 이력', MEMORY_HISTORY_PATH],
  ['conflicts', '충돌 검토', MEMORY_CONFLICTS_PATH],
] as const

const notes = {
  current: '지금 공유하는 문장입니다. 기록을 고르면 제안한 Keeper와 연결된 문장을 볼 수 있습니다.',
  history: '선택한 기간에 바뀐 문장과 관계입니다. 목록에서 기록을 고르면 당시 내용을 볼 수 있습니다.',
  conflicts: '원장에 충돌로 연결된 문장입니다. 확인 표시는 선택한 문장에만 남습니다. 정리 모델의 분류는 아래에서 대조하세요.',
} satisfies Record<ReaderSection, string>

// A memory question is always scoped. No other live feeds need to mount.
function forReading(memory: District): Scene {
  const off = unread('unavailable')
  return { memory, board: off, candle: off, task: off, goal: off, turn: off }
}

// Size the status against the full error message in the reader's font.
// Only the live text belongs to the accessibility tree.
const longestStatus = lastReadLabel({ at: 0, failed: true })

function Status({ lastRead, state }: Pick<LiveWorldProps, 'lastRead'> & Pick<District, 'state'>) {
  const lost = observerStreamLost.value
  const label = lost ? '연결 끊김' : lastRead ? lastReadLabel(lastRead)
    : state === 'ready' ? '조회 완료' : state === 'loading' ? '읽는 중' : state === 'stale' ? '다시 확인 중' : '조회 실패'
  return html`<span className="wl-live" data-connected=${!lost && !lastRead && state === 'ready'}
      data-reserve=${longestStatus}><span>${label}</span></span>
    <span className="sr-only" role="status">${lost ? '관측 연결이 끊겼습니다.'
      : state === 'unavailable' || lastRead?.failed ? '기억을 다시 읽지 못했습니다.' : ''}</span>`
}

type Reader = LiveWorldProps & { section: ReaderSection }

export function SharedMemory(props: Reader) {
  const { section, sequence, lastRead, onRefresh } = props
  const [toolsOpen, showTools] = useState(false)
  const toolsId = useId()
  const hintId = useId()
  const memory = useMemoryDistrict(props)
  const scene = useMemo(() => forReading(memory), [memory])
  const [draft, compose] = useState<Draft | null>(null)
  const singleOpen = useRef(false)
  const [previousList, rememberList] = useState<ReaderSection>('history')
  const origin = sections.find(([id]) => id === previousList) ?? sections[1]
  const [positions] = useState(() => new Map<ReaderSection, ReadingPosition>())
  const [picks, remember] = useState<Partial<Record<ReaderSection, Selection>>>({})
  const district = useMemo(() => section !== 'conflicts' ? memory : {
    ...memory, records: memory.records.filter(row =>
      row.place === 'memory' && row.peers?.some(link => link.kind === 'contradicts')),
  }, [memory, section])
  const first = district.records[0]
  const pin = sequence === undefined ? picks[section] : undefined
  const pick: Selection = pin ?? (first ? choose(first) : { place: 'memory', key: null })
  useLayoutEffect(() => {
    if (sequence === undefined) rememberList(section)
    if (sequence === undefined && !pin && first) remember(all => ({ ...all, [section]: choose(first) }))
  }, [section, sequence, first, pin])
  function change(next: Selection) {
    compose(draftAfterSelection(scene, next, draft))
    remember(all => ({ ...all, [section]: next }))
  }
  return html`<section className="wl-world wr-root" aria-label="공유 기억" data-tools=${toolsOpen}>
    <header className="wr-head wl-flex">
      <div className="wl-actions">
        <h1>${resolveCopy(NAV_SUBTAB_COPY.memory)}</h1>
        <${Status} lastRead=${lastRead} state=${memory.state} />
      </div>
      <button type="button" className="wr-reload btn-ghost btn-sm" onClick=${onRefresh}>다시 읽기</button>
      <button type="button" className="wr-tools-toggle btn-ghost btn-sm"
        aria-expanded=${toolsOpen} aria-controls=${sequence === undefined ? `${toolsId} ${hintId}` : toolsId}
        onClick=${() => showTools(open => !open)}>
        ${sequence === undefined ? '안내·도구' : '기억 도구'} <span aria-hidden="true">${toolsOpen ? '▴' : '▾'}</span>
      </button>
      <nav id=${toolsId} className="wl-actions" aria-label="기억 도구">
        <a href=${'#' + WORLD_LIVE_PATH}>세계 보기</a>
        <a href=${'#' + MEMORY_RELATIONS_PATH}>관계 지도</a>
        <a href=${'#' + MEMORY_ANALYSIS_PATH}>변화·참여 순위</a>
        <a href=${'#' + MEMORY_JOB_PATH}>정리 작업</a>
      </nav>
    </header>
    <div className="wr-bar wl-flex">
      <nav aria-label="기억 보기">
        ${sections.map(([id, name, path]) => html`<a key=${id} href=${'#' + path}
          aria-current=${section === id ? 'page' : undefined}>${name}</a>`)}
      </nav>
      ${section === 'history' && sequence === undefined && html`<div className="wl-actions">
        <${PeriodSwitch} choices=${TIME_WINDOWS} of="바뀐 기억" />
      </div>`}
    </div>
    <p id=${hintId} className=${sequence === undefined ? 'wl-hint wr-help' : 'wl-hint'}>${sequence === undefined ? notes[section]
      : `r${sequence} · 조회 기간과 관계없이 이 변경 한 건만 확인합니다.`}</p>
    <${Pages} key=${sequence ?? section} ...${props} district=${district} scene=${scene} pick=${pick} change=${change}
      draft=${draft} compose=${compose} positions=${positions} singleOpen=${singleOpen} origin=${origin} />
    ${section === 'conflicts' && html`<div className="wl-conflicts"><${CuratorConflicts} /></div>`}
  </section>`
}

interface PagesProps extends LiveWorldProps {
  readonly section: ReaderSection
  readonly origin: typeof sections[number]
  readonly singleOpen: RefObject<boolean>
  readonly positions: Map<ReaderSection, ReadingPosition>
  readonly district: District
  readonly scene: Scene
  readonly pick: Selection
  readonly change: (next: Selection) => void
  readonly draft: Draft | null
  readonly compose: Dispatch<SetStateAction<Draft | null>>
}

function Pages({
  section, sequence, district, scene, pick, change, limits, lastRead, draft, compose, positions, singleOpen, origin,
}: PagesProps) {
  const history = section === 'history'
  const exact = sequence !== undefined
  const searchRef = useRef<HTMLInputElement>(null)
  const back = useRef<HTMLButtonElement>(null)
  const pages = useRef<HTMLDivElement>(null)
  const [reading, showPaper] = useState(false)
  const [asking, ask] = useState(!!draft?.words.trim() && !draft?.answered)
  const requested = useRef<'paper' | 'list' | 'question' | 'resume' | null>(null)
  const focus = findFocus(scene, pick)
  const comparison = history && focus ? laterChange(scene, focus, pick.compareTo) : null
  const scroll = useReadingPosition(pick.key, district.state === 'ready')
  function select(next: Selection | null) {
    if (!next || next.place !== 'memory') return
    const same = sameSelection(next, pick)
    if (same && reading) return
    requested.current = 'paper'
    showPaper(true)
    if (same) return
    if (draft?.answered) ask(false)
    change(next)
  }
  const results = useReadingResults({ district, focus, history, pinned: !!pick.key, select, searchRef,
    initial: exact ? undefined : positions.get(section) })
  useLayoutEffect(() => {
    if (!exact) positions.set(section, { filter: results.filter, count: results.count, reviewFilter: results.reviewFilter })
  }, [positions, section, results.filter, results.count, results.reviewFilter, exact])
  const { found, index, older, newer, nextMatch, outsideReview } = results
  const next = older ?? nextMatch
  const canAsk = canManageWorkspaceContent(authSession.value)
  const allowCollection = canAsk && !exact && section !== 'conflicts'
  const collectionReady = district.state === 'ready' && !lastRead && !observerStreamLost.value
  function focusQuestion() {
    scroll.ref.current?.querySelector('textarea')?.focus()
  }
  function writeAboutAll() {
    // The empty queue has no row to open on a phone. Use the explicit
    // collection action, leaving the local filter out of the draft.
    if (asking && reading && sameSelection(pick, WHOLE_MEMORY)) return focusQuestion()
    select(WHOLE_MEMORY)
    requested.current = 'question'
    ask(true)
  }
  useLayoutEffect(() => {
    // A numbered link replaces Pages, including the link that had focus.
    if (exact) scroll.ref.current?.focus()
    else if (singleOpen.current) requested.current = 'resume'
    singleOpen.current = exact
  }, [exact, singleOpen, scroll.ref])
  useLayoutEffect(() => {
    const move = requested.current
    if (!move) return
    if (move === 'resume') {
      // A user who started another action while waiting owns the focus. An
      // element around these pages is no action: Safari does not focus a
      // clicked link, and gives the focus to the <main> that holds it.
      if (!document.activeElement?.contains(pages.current)) { requested.current = null; return }
      if (district.state === 'loading' || district.state === 'stale') return
    }
    requested.current = null
    if (move === 'list' || move === 'resume') results.focusRow()
    if (move === 'paper' && back.current?.getClientRects().length) {
      const paper = scroll.ref.current
      paper?.focus({ preventScroll: true })
      back.current.scrollIntoView?.({ block: 'nearest' })
    }
    if (move === 'question') focusQuestion()
  })
  const problem = district.state === 'unavailable' ? '기억을 읽지 못했습니다. 다시 읽기를 눌러 주세요.'
    : district.state !== 'ready' ? '기록을 확인하고 있습니다.'
      : exact ? `r${sequence} 기록을 확인할 수 없습니다. 보관 범위나 열람 권한이 달라졌을 수 있습니다.`
      : pick.key && !focus ? '선택한 기록은 지금 이 범위에서 확인할 수 없습니다.'
        : section === 'conflicts' ? '지금 확인할 수 있는 충돌 연결이 없습니다.'
          : history ? '이 기간에 확인할 수 있는 변경이 없습니다.' : '현재 표시할 기억이 없습니다.'
  return html`<div ref=${pages} className="wl-reading wr-pages">
    <section className="wl-archive" aria-label="기억 읽기">
      <div className="wl-browser" data-open=${exact || reading} data-single=${exact}>
        ${!exact && html`<${RecordQueue} district=${district} focus=${focus} memory=${true} history=${history}
          onAskAll=${allowCollection && collectionReady && district.records.length ? writeAboutAll : undefined}
          recovery=${history && html`<a className="wr-recovery" href=${'#' + ROUTE.knowledgeMemory}>현재 기억 보기 →</a>`}
          searchRef=${searchRef} results=${results} empty=${section === 'conflicts' ? '원장에 연결된 충돌이 없습니다.' : undefined} />`}
        <div className="wl-detail">
          <div className="wl-flex wl-options">
            ${exact ? html`<a href=${'#' + origin[2]}>← ${origin[1]}${origin[0] === 'conflicts' ? '로' : '으로'}</a>` : html`
            <button type="button" ref=${back} className="btn-ghost btn-sm wr-back"
              onClick=${() => { requested.current = 'list'; showPaper(false) }}>← 목록으로</button>
            <small>${outsideReview ? '필터 밖' : index < 0 ? '선택한 기록' : `${index + 1} / ${found.length}`}</small>
            <div className="wl-actions">
              <button type="button" className="btn-ghost btn-sm" disabled=${!newer}
                onClick=${() => newer && results.pick(newer)}>↑ 위 기록</button>
              <button type="button" className="btn-ghost btn-sm" disabled=${!next}
                onClick=${() => next && results.pick(next)}>${outsideReview ? '다음 결과' : '↓ 아래 기록'}</button>
            </div>
            `}
          </div>
          <div className="wl-paper" ...${scroll} tabIndex=${-1} role="region" aria-label="기억 본문">
            ${focus && index < 0 && !outsideReview && html`<div className="wl-outside wl-flex">
              <small>${results.term ? '검색 결과 밖의 선택' : '목록 밖의 연결된 기억'}</small>
              <button type="button" className="btn-ghost btn-sm" onClick=${() => {
                if (results.source) results.back()
                else if (back.current?.getClientRects().length) { requested.current = 'list'; showPaper(false) }
                else results.focusRow()
              }}>${results.source?.publicRef ? results.source.publicRef + ' ' : ''}${results.term ? '검색 결과로 돌아가기' : '목록으로 돌아가기'}</button>
            </div>`}
            ${pick.collection && district.state === 'ready'
              ? html`<${CollectionSummary} scene=${scene} pick=${pick} select=${select} />`
              : focus ? html`<${Selected} reader=${true} exact=${exact} scene=${scene} row=${focus} select=${results.related} />`
                : html`<p className="wl-empty">${problem}</p>
                    ${history && html`<a href=${'#' + ROUTE.knowledgeMemory}>현재 기억 보기 →</a>`}`}
            ${focus && html`<button type="button" className="btn-ghost btn-sm"
              disabled=${!!lastRead} onClick=${() => { void copyRecordLink(focus.changeHref ?? focus.href) }}>
              ${history ? '기록 링크 복사' : focus.changeHref ? '이 판 링크 복사' : '지도 링크 복사'}</button>`}
            ${history && focus && (comparison || pick.compareTo) && html`<div className="wr-compare">
              ${pick.compareTo && (comparison ? html`
                <small>후속 변경 · ${comparison.line} ${timestamp(comparison)}</small>
                <h3>${comparison.title}</h3>
                <${Replacements} scene=${scene} row=${comparison} select=${results.related} />`
                : html`<p>비교하던 후속 변경을 확인할 수 없습니다.</p>`)}
              <button type="button" className="btn-ghost btn-sm" onClick=${() =>
                select(pick.compareTo ? choose(focus) : { place: 'memory', key: focus.key, compareTo: comparison?.key })}>
                ${pick.compareTo ? '변경 하나만 보기' : '이후 변화 비교'}</button>
            </div>`}
            ${!history && !pick.collection && html`<${ProposalSources} row=${focus} />`}
            ${district.note && html`<p className="wl-warning">${district.note}</p>`}
            ${canAsk && html`<div className="wr-ask">
              <button type="button" className="btn-ghost btn-sm" aria-expanded=${asking}
                disabled=${!asking && !focus && !draft && !pick.collection}
                onClick=${() => {
                  if (!asking) requested.current = 'question'
                  ask(!asking)
                }}>${asking ? '질문 접기' : draft?.words && !draft.answered ? '쓰던 질문 열기' : 'AI에 질문'}</button>
              ${asking && html`<div>
                ${allowCollection && html`<${CollectionOptions} scene=${scene} pick=${pick}
                  select=${select} results=${results} canAsk=${canAsk} disabled=${!collectionReady} />`}
                <${Guide} key=${JSON.stringify([pick.key, pick.compareTo, pick.collection && memoryRange(scene), pick.collection && pick.matches])}
                  scene=${scene} pick=${pick} limits=${limits} lastRead=${lastRead}
                  draft=${draft} compose=${compose} returnTo=${select}
                  theme="공유 기억" speaker="기억 안내" connected=${false} lost=${observerStreamLost.value} />
              </div>`}
            </div>`}
          </div>
        </div>
      </div>
    </section>
  </div>`
}
