import { Suspense, useEffect, useRef, type ReactNode } from 'react'
import { addonAsks, addonAskKey, readLaneAddonAsks, watchAddonAsks } from '../workspaces/runtime/addon-asks-read'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../core/auth'
import { html } from '../lib/html'
import { createPreloadableLazy } from '../lib/lazy-component'
import { StudyGuide } from '../workspaces/runtime/study-guide'
import { studyScope } from '../workspaces/runtime/study-notes'
import { ShellPart } from './shell-part'
import { inboxItemPath, ROUTE } from '../routes/paths'
import { boardOfAsk } from '../workspaces/design-board/design-ask'
import { closeStudy, deferQuestion, deferredAsks, lastStudy, openFeedback, openQuestion, progressOf, studyButton, studyWindow } from '../workspaces/runtime/study-session'
import '../workspaces/runtime/study.css'

const Dialog = createPreloadableLazy(async () => (await import('../workspaces/runtime/study-dialog')).StudyDialog).Component

/** A notice never takes focus or switches the active workspace. Opening
 *  the dialog is a separate, deliberate click, even on a small screen. */
function StudyNotice() {
  const read = addonAsks.value
  const open = read.kind === 'value' ? read.data.asks : []
  const waiting = open.filter((row) => !deferredAsks.value.has(addonAskKey(row)))
  const ask = waiting.find((row) => row.study) ?? waiting[0]
  const board = ask && boardOfAsk(ask)
  const scope = ask?.study && studyScope(ask)
  const last = lastStudy.value
  const fresh = read.kind === 'value' && !read.stale
  const panel = studyWindow.value
  const here = ask?.study && panel?.kind === 'question' && addonAskKey(panel.ask) === addonAskKey(ask)
  const deferred = !ask && open.find(row => row.study)
  const launcher = useRef<HTMLButtonElement>(null)
  const openedHere = useRef(false)
  const fromNotice = (show: () => void) => () => {
    openedHere.current = true
    show()
  }
  // The invitation can be hidden before the lazy panel captures its opener.
  // On close, leave an editor or another dialog that has focus alone.
  useEffect(() => {
    if (panel || !openedHere.current) return
    openedHere.current = false
    if (document.activeElement === document.body) launcher.current?.focus()
  }, [panel])
  return html`
    ${ask ? html`
      <div className="study-bar" hidden=${here}>
        <span className="study-intro" role="status">
          <b>${ask.study && html`<${StudyGuide} key=${addonAskKey(ask)} pose="invite" />`}${ask.title}</b>
          ${scope ? html`
            <button type="button" className="study-scope-preview" title=${`시험 범위 · ${scope}`}
              aria-label=${`시험 범위와 노트 보기 · ${scope}`} disabled=${!fresh || progressOf(ask).sending}
              onClick=${fromNotice(() => openQuestion(ask, 'notes'))}>
              <span>${ask.questions.length}문제 · ${scope}</span>
            </button>` : html`<span>${ask.questions.length}${ask.study ? '문제' : '개 질문'} · ${ask.questions[0]?.header}</span>`}
        </span>
        ${open.length > 1 && html`<a href=${`#${inboxItemPath('addon_ask', addonAskKey(ask))}`}>전체 ${open.length}</a>`}
        <button type="button" className="btn-ghost" onClick=${() => deferQuestion(ask)}>나중에</button>
        ${board && fresh ? html`
          <a className="btn-primary" href=${`#${board.path}`}>${board.label}</a>
        ` : html`
          <button ref=${launcher} type="button" className="btn-primary" disabled=${!fresh || progressOf(ask).sending}
            onClick=${fromNotice(() => openQuestion(ask))}>
            ${fresh ? studyButton(ask) : '질문 확인 중…'}
          </button>
        `}
      </div>
    ` : last && html`
      <div className="study-bar" hidden=${panel?.kind === 'feedback' && panel.target === last}>
        <span className="study-intro">${last.title} · 답을 기록했습니다</span>
        <button type="button" className="btn-ghost" onClick=${() => { lastStudy.value = null }}>닫기</button>
        <button ref=${launcher} type="button" className="btn-primary" onClick=${fromNotice(() => openFeedback(last))}>풀이와 점수</button>
      </div>
    `}
    ${!panel && !last && deferred && html`
      <button className="btn-ghost study-resume" type="button" disabled=${!fresh || progressOf(deferred).sending}
        onClick=${fromNotice(() => openQuestion(deferred))}>미룬 퀴즈 열기</button>`}
  `
}

export function StudyHost({ children }: { children?: ReactNode }) {
  const epoch = sessionEpoch.value
  const operator = canManageWorkspaceContent(authSession.value)
  useEffect(() => {
    if (!operator) return
    const stop = watchAddonAsks()
    void readLaneAddonAsks('mount')
    return stop
  }, [epoch, operator])
  return html`
    ${operator && html`<${StudyNotice} />`}
    <div className="study-space">
      ${children}
      ${operator && studyWindow.value && html`
        <${ShellPart} name="Add-on 질문과 풀이" onFail=${closeStudy}>
          <${Suspense} fallback=${html`<a className="study-bar" href=${`#${ROUTE.workInbox}`}>질문 읽는 중… 질문 목록 열기</a>`}>
            <${Dialog} />
          <//>
        <//>
      `}
    </div>
  `
}
