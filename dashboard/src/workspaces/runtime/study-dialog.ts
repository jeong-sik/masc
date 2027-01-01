import { useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import { ChevronDown, ChevronUp, Maximize, Minimize, PanelRight, X } from 'lucide-react'
import { addonAsks, addonAskKey, readLaneAddonAsks } from './addon-asks-read'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { resourceCache, RETAINED_VALUE_NOTE } from '../../core/resource-cache'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { accessLost } from '../../core/transport'
import { DialogOverlay } from '../../components/common/dialog'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { addonSettingsPath, entityPath, ROUTE } from '../../routes/paths'
import { isMobileViewport } from '../../shell/shell-state'
import { AskQuestionEditor } from '../work/ask-question-editor'
import type { AskAnswerDraft } from '../work/ask-answer'
import { AddonAskCard } from './addon-asks'
import { StudyGuide, StudyLandscape } from './study-guide'
import { StudyNotes } from './study-notes'
import { StudyFeedback } from './study-feedback'
import { loadStudy, studyCacheKey, waitingForStudyWorker, type StudySnapshot, type StudyTarget } from './study-results'
import { checkClosedRound, closeStudy, currentQuestion, goToQuestion, openQuestion, progressOf, putAnswer, sendRound, studySteps, studyWindow } from './study-session'
import type { LaneAddonAskRow } from './types'

function Round({ ask, initial }: { ask: LaneAddonAskRow; initial?: 'notes' }) {
  const { draft, index, sending, error } = progressOf(ask)
  const heading = useRef<HTMLHeadingElement>(null)
  const navigation = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    navigation.current?.querySelector('[aria-checked="true"]')?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  }, [index])
  const current = currentQuestion(ask)
  const read = addonAsks.value
  const settled = read.kind === 'value' && !read.stale
  // A note about another installation also refreshes this list. Disabling
  // a focused text field mid-refresh would interrupt IME composition.
  const editingLocked = sending || (settled && !current) || !canManageWorkspaceContent(authSession.value)
  const disabled = editingLocked || !current
  const answer = (id: string, value: Partial<AskAnswerDraft>) => putAnswer(ask, id, value)
  const submit = () => void sendRound(ask)
  const move = (next: number) => {
    goToQuestion(ask, next)
    heading.current?.focus()
  }
  const question = ask.questions[index]
  const steps = studySteps(ask, draft)
  const missing = steps.flatMap((step, i) => step.mark ? [] : [i])
  const filled = steps.length - missing.length
  const next = missing.find(i => i > index) ?? missing[0]
  const options = steps.map(({ question, mark }, i) => ({
    value: question.questionId, disabled: sending,
    label: html`
      <span aria-hidden="true">${i + 1}${mark?.sign}</span>
      <span className="sr-only">${i + 1}번 문제${mark && ` · ${mark.label}`}</span>`,
  }))
  if (!question) return html`<p role="alert">질문을 읽지 못했습니다.</p>`
  return html`
    ${ask.study && error && html`<p className="study-error" role="alert">${error}</p>`}
    ${!current && !sending && (settled || read.kind === 'failed') && html`<div role="status" className="study-line">
      ${settled ? '더 이상 열려 있는 질문이 아닙니다.' : read.kind === 'failed' ? read.error.message : '질문 상태 확인 중…'}
      ${ask.study && (settled || (read.kind === 'failed' && !accessLost(read.error))) && html`<button type="button" className="btn-primary"
        onClick=${() => void checkClosedRound(ask)}>저장된 풀이 확인</button>`}
      <button type="button" className="btn-ghost" onClick=${() => void readLaneAddonAsks('manual')}>다시 읽기</button>
    </div>`}
    ${!ask.study ? html`<${AddonAskCard} ask=${ask}
      canAnswer=${!editingLocked || sending} />` : html`
      <div className="study-scroll study-question-body">
        <h3 className="study-line" tabIndex=${-1} ref=${heading} aria-live="polite">
          <span>${index + 1} / ${ask.questions.length} 문제</span><small>${filled}개 응답</small>
        </h3>
        <${StudyNotes} ask=${ask} questionId=${question.questionId} initial=${initial}>
          <div ref=${navigation}>
            <${SegmentedControl} className="study-steps" ariaLabel="문제 이동" value=${question.questionId} options=${options}
              onChange=${(id: string) => goToQuestion(ask, options.findIndex(option => option.value === id))} />
          </div>
        <//>
        ${current?.study && 'state' in current.study && (current.study.state === 'disabled' ? html`
          <p role="status">퀴즈가 꺼져 있어도 답을 제출할 수 있습니다. <a
            href=${`#${addonSettingsPath(ask.declaration_id)}`} onClick=${closeStudy}>연결과 설정</a>에서 다시 켜면 풀이가 도착합니다.</p>`
          : html`<p role="status">답은 지금 보낼 수 있습니다. 워커가 연결되면 풀이가 도착합니다.</p>`)}
        ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
        ${ask.keeper && html`<p>${ask.keeper.called
          ? `답하면 Keeper ${ask.keeper.name}에게도 전합니다.`
          : `Keeper ${ask.keeper.name} 대신 묻지만 답은 Add-on에만 갑니다.`}</p>`}
        <${AskQuestionEditor} questions=${[question]} draft=${draft} locked=${editingLocked}
          study=${{ guide: html`<${StudyGuide} pose=${steps[index]?.mark?.kind ?? 'ask'} />` }}
          choiceOrWords=${true} isOver=${settled && !current} onAnswer=${answer} />
      </div>
      <div className="study-line study-actions">
        <button type="button" className="btn-ghost" disabled=${sending || index === 0}
          onClick=${() => move(index - 1)}>이전</button>
        <button type="button" className="btn-ghost" onClick=${closeStudy}>나중에 계속</button>
        ${next === undefined
          ? html`<button type="button" className="btn-primary" disabled=${disabled} onClick=${submit}>
            ${sending ? '기록 확인 중…' : '제출하고 풀이 보기'}</button>`
          : html`<button type="button" className="btn-primary" disabled=${!steps[index]?.mark || sending}
            onClick=${() => move(next)}>${next < index ? '남은 문제' : '다음 문제'} →</button>`}
      </div>
    `}
  `
}

function Results({ target, pinned }: { target: StudyTarget; pinned: boolean }) {
  const key = studyCacheKey(target)
  const observation = resourceCache.observeKeepingLastValue<StudySnapshot>(key)
  const read = observation.value
  const includeHistory = useRef(target.askId === null)
  const reload = () => void loadStudy(target, 'manual', includeHistory.current)
  const showHistory = () => {
    includeHistory.current = true
    if (read.kind === 'value' && read.data.extent === 'round') reload()
  }
  useEffect(() => {
    const epoch = currentSessionEpoch()
    const refresh = () => {
      if (!isEpochCurrent(epoch)) return
      resourceCache.invalidateKey(key)
      void loadStudy(target, 'sse', includeHistory.current)
    }
    let mounted = true
    let checking = false
    const stop = subscribeObserverFrames(({ data }) => {
      if (!isRecord(data) || data.type !== 'workspace_dataset_changed') return
      const latest = observation.peek()
      if (data.dataset === 'lane_addon_declarations') return refresh()
      if (data.dataset !== 'lane_addons') return
      const address = latest.kind === 'value' ? latest.data.address : target.address
      if (data.instance_id === address?.instance_id || waitingForStudyWorker(latest)) return refresh()
      // A replacement can start while we are still looking up its predecessor.
      // Join the active read. An unrelated worker never reloads a healthy view.
      if (!checking && resourceCache.isFetching(key)) {
        checking = true
        void loadStudy(target, 'sse', includeHistory.current).then(result => {
          checking = false
          if (mounted && waitingForStudyWorker(result)) refresh()
        })
      }
    })
    const reconnected = subscribeObserverReconnect(refresh)
    const resynced = subscribeObserverResync(refresh)
    reload()
    return () => {
      mounted = false
      stop()
      reconnected()
      resynced()
      // A closed dialog keeps only the address, never a copy of the history.
      resourceCache.clearKey(key)
    }
  }, [key, target, observation])
  const open = addonAsks.value
  const another = open.kind === 'value' && !open.stale
    ? open.data.asks.find((row) => row.declaration_id === target.declarationId && row.ask_id !== target.askId && row.study)
    : undefined
  return html`
    ${read.kind === 'value' && read.refreshError && html`
      <p className="study-error" role="alert">${RETAINED_VALUE_NOTE} · ${read.refreshError.message}</p>`}
    ${read.kind === 'value'
      ? html`<${StudyFeedback} data=${read.data.results} askId=${target.askId} onLeave=${() => { if (!pinned) closeStudy() }}
        waits=${read.stale || read.refreshError ? null : read.data.waits}
        onHistory=${showHistory} history=${read.data.extent === 'all' ? 'ready' : read.refreshError ? 'failed' : 'loading'} />`
      : read.kind === 'loading' ? html`<p role="status">학습 기록을 읽는 중…</p>`
        : read.kind === 'absent' && target.askId !== null
          ? html`<p role="status">답을 기록했습니다. 워커가 연결되면 풀이를 불러옵니다. 꺼 둔 퀴즈라면 연결과 설정에서 다시 켜세요.</p>`
        : html`<p className="study-error" role="alert">${read.kind === 'failed' ? read.error.message : '학습 기록을 확인하지 못했습니다.'}</p>`}
    <div className="study-line study-actions">
      <button type="button" className="btn-ghost" onClick=${reload}>${read.kind === 'value' && read.stale && !read.refreshError ? '갱신 중…' : '다시 읽기'}</button>
      ${waitingForStudyWorker(read)
        ? html`<a href=${`#${addonSettingsPath(target.declarationId)}`} onClick=${closeStudy}>연결과 설정</a>`
        : html`<a href=${`#${entityPath(ROUTE.lanesAddons, target.declarationId)}`} onClick=${closeStudy}>출제 설정</a>`}
      ${another && html`<button type="button" className="btn-primary" onClick=${() => openQuestion(another)}>다음 묶음 풀기</button>`}
    </div>
  `
}

export function StudyDialog() {
  const panel = studyWindow.value
  const [pinned, setPinned] = useState(false)
  const [focused, setFocused] = useState(false)
  const [expanded, setExpanded] = useState(false)
  const mobile = isMobileViewport.value
  const label = useId()
  const titleRef = useRef<HTMLHeadingElement>(null)
  const previous = useRef(panel)
  useLayoutEffect(() => {
    // An answer can be recorded after the operator resumed writing elsewhere.
    const active = document.activeElement
    if (panel && previous.current !== panel &&
        (active === document.body || titleRef.current?.closest('[role="dialog"]')?.contains(active))) {
      titleRef.current?.focus()
    }
    previous.current = panel
  }, [panel])
  if (!panel || !canManageWorkspaceContent(authSession.value)) return null
  const title = panel.kind === 'question' ? panel.ask.title : panel.target.title
  const study = panel.kind === 'feedback' || !!panel.ask.study
  const layout = !study ? 'modal' : mobile ? 'sheet' : focused ? 'focus' : pinned ? 'sidebar' : 'drawer'
  const modal = layout !== 'drawer' && layout !== 'sidebar'
  const pinLabel = pinned ? '고정 해제' : '사이드바에 고정'
  const focusLabel = focused ? '작업 화면으로 돌아가기' : '집중 모드'
  const sheetLabel = expanded ? '퀴즈 줄이기' : '퀴즈 크게 보기'
  return html`
    <${DialogOverlay} labelledBy=${label} initialFocusRef=${titleRef} modal=${modal}
      overlayClass=${`study-overlay study-${layout}${layout === 'sheet' && expanded ? ' study-expanded' : ''}`}
      panelClass="study-panel ap-card" onClose=${closeStudy}>
      <header className="study-line">
        <h2 id=${label} ref=${titleRef} tabIndex=${-1} className="ap-card-title">${title}${panel.kind === 'feedback' ? ' · 풀이' : ''}</h2>
        ${study && html`<${StudyLandscape} />`}
        ${study && html`<div className="study-placement">
          ${mobile ? html`
            <button type="button" className="btn-ghost" aria-label=${sheetLabel} title=${sheetLabel}
              aria-expanded=${expanded} onClick=${() => setExpanded(!expanded)}>
              <${expanded ? ChevronDown : ChevronUp} aria-hidden="true" size=${18} />
            </button>
          ` : html`
            ${!focused && html`<button type="button" className="btn-ghost" aria-label=${pinLabel} title=${pinLabel}
              aria-pressed=${pinned} onClick=${() => setPinned(!pinned)}>
              <${PanelRight} aria-hidden="true" size=${16} />${pinned ? '고정 해제' : '고정'}
            </button>`}
            <button type="button" className="btn-ghost" aria-label=${focusLabel} title=${focusLabel}
              aria-pressed=${focused} onClick=${() => setFocused(!focused)}>
              <${focused ? Minimize : Maximize} aria-hidden="true" size=${16} />${focused ? '돌아가기' : '집중'}
            </button>
          `}
        </div>`}
        <button type="button" className="btn-ghost" aria-label="닫기" title="닫기" onClick=${closeStudy}>
          ${study ? html`<${X} size=${18} aria-hidden="true" />` : '닫기'}
        </button>
      </header>
      ${panel.kind === 'question'
        ? html`<${Round} key=${addonAskKey(panel.ask)} ask=${panel.ask} initial=${panel.initial} />`
        : html`<div className="study-scroll" role="region" aria-label="풀이와 복습" tabIndex=${0}
            key=${JSON.stringify([panel.target.declarationId, panel.target.askId])}>
            <${Results} target=${panel.target} pinned=${layout === 'sidebar'} />
          </div>`}
    <//>
  `
}
