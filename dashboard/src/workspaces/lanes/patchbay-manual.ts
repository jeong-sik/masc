/** The book never receives a draft, a transport or the identity of a Keeper. */
import { Suspense, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { useFocusScope } from '../../lib/use-focus-scope'
import {
  bringsOwnerMentions, carriesConnector, isGoalSource, judgesToolCalls, parseInJack, parseOutJack,
  type PatchbayCable,
} from '../../patchbay/patchbay-model'
import { patchbayPath, type PatchbayPractice } from '../../routes/paths'
import { ShellIcon } from '../../shell/icons'
import type { Topic } from './handbook/chapters'
import { useDialogWhileMounted } from './patchbay-dialog'
import './patchbay-theme.css'
import './patchbay-header.css'
import './patchbay-menus.css'
import './patchbay-preset-sheet.css'
import './patchbay-shelves.css'
import './patchbay-looks.css'

const book = createPreloadableLazy(async () => (await import('./handbook/reader')).Handbook)

interface ReadingContext {
  readonly cable: PatchbayCable | null
  readonly practice: PatchbayPractice | null
  readonly tracing?: boolean
  readonly guiding?: boolean
  readonly approvalOnly?: boolean
}

function pageFor({ cable, practice, tracing, guiding, approvalOnly }: ReadingContext): Topic {
  switch (practice) {
    case 'course-1':
    case 'example':
      return 'start'
    case 'course-2': return 'tools'
    case 'it-studio': return 'studio'
    case null: break
  }
  if (tracing) return 'trace'
  if (guiding) return 'rack'
  if (cable === null) return approvalOnly ? 'approval' : 'start'
  if (judgesToolCalls(cable)) return 'judges'
  if (carriesConnector(cable) || bringsOwnerMentions(cable)) return 'channel'
  const source = parseOutJack(cable.fromJack)?.owner
  const target = parseInJack(cable.toJack)?.target
  if (source?.kind === 'panel' || target?.kind === 'panel') return 'panel'
  if (source?.kind === 'tool') return 'tools'
  if (source?.kind === 'addon' || source?.kind === 'schedule' || target?.kind === 'addon'
    || (source?.kind === 'domain' && source.source === 'board')) return 'events'
  if (source && isGoalSource(source)) return 'recipes'
  if (source?.kind === 'utility' || target?.kind === 'utility') return 'studio'
  return 'delivery'
}

function ReadBook({ first, onNavigate }: {
  readonly first: string
  readonly onNavigate?: (path: string) => void
}) {
  return html`
    <${ErrorBoundary} label="패치베이 매뉴얼" severity="recoverable">
      <${Suspense} fallback=${html`<p role="status">매뉴얼을 여는 중입니다.</p>`}>
        <${book.Component} first=${first} onNavigate=${onNavigate} />
      <//>
    <//>
  `
}

/** The standalone address opens a reference beside the work, without mounting an editor. */
export function PatchbayManualPage({ chapter, onNavigate }: {
  readonly chapter: string | undefined
  readonly onNavigate: (path: string) => void
}) {
  return html`
    <section className="pb-root" aria-label="패치베이 사용 매뉴얼">
      <div className="pb-header-line">
        <h2 className="pb-sheet-title">패치베이 사용 매뉴얼</h2>
        <a className="pb-btn" href=${`#${patchbayPath()}`}>배선 랙 열기</a>
      </div>
      <${ReadBook} first=${chapter ?? 'start'} onNavigate=${onNavigate} />
    </section>
  `
}

export function PatchbayManualButton(context: ReadingContext) {
  const [first, open] = useState<Topic | null>(null)
  const trigger = useRef<HTMLButtonElement>(null)
  return html`
    <button className="pb-btn" type="button" aria-haspopup="dialog" ref=${trigger}
      data-testid="pb-open-manual" onClick=${() => open(pageFor(context))}>
      <${ShellIcon} name="knowledge" size=${15} /> 사용 매뉴얼
    </button>
    ${first !== null && html`
      <${ManualDialog} first=${first} close=${() => open(null)} focusAfter=${() => trigger.current} />
    `}
  `
}

function ManualDialog({ first, close: unmount, focusAfter }: {
  readonly first: Topic
  readonly close: () => void
  readonly focusAfter: () => HTMLElement | null
}) {
  const dialog = useDialogWhileMounted(focusAfter)
  const panel = useRef<HTMLDivElement>(null)
  useFocusScope({ containerRef: panel, active: true, initialFocus: 'container', restoreFocus: false })
  // A pointer click can leave the rack's input focused in WebKit. Close the native
  // modal first so its opener is no longer inert, even when that input had focus.
  const close = () => {
    dialog.current?.close()
    focusAfter()?.focus({ preventScroll: true })
    unmount()
  }
  // An Escape that puts down the book must not also drop a cable or discard a form on the rack.
  const keyboard = (event: KeyboardEvent<HTMLDialogElement>) => {
    if (event.key !== 'Escape') return
    event.stopPropagation()
    if (!isDismissEscape(event)) return
    event.preventDefault()
    if (!event.repeat) close()
  }
  return html`
    <dialog className="pb-sheet-backdrop" role="dialog" aria-modal="true" aria-label="패치베이 사용 매뉴얼" ref=${dialog}
      onKeyDown=${keyboard} onCancel=${(event: SyntheticEvent) => { event.preventDefault(); close() }}>
      <div className="pb-role-sheet pb-manual-sheet" tabIndex=${-1} ref=${panel}>
        <div className="pb-header-line">
          <h2 className="pb-sheet-title">패치베이 사용 매뉴얼</h2>
          <button type="button" className="pb-btn" onClick=${close}>닫기</button>
        </div>
        <${ReadBook} first=${first} />
      </div>
    </dialog>
  `
}
