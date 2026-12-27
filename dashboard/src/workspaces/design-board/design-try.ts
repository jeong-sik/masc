/**
 * A draft to try out. In the place of its picture there is the page itself, in a window like the screen that its frame
 * stands for. There it scrolls, shows what a pointer does to it, takes what is typed, opens what opens, and moves.
 *
 * The locks of design-near.ts hold here, too: no script and no new window in the sandbox, the policy of the page itself, and
 * what the engine has taken out of it. What is pressed here can be a link, or the button of a form, and `keepHere` sees to
 * both. A browser tells of an empty field, and closes a dialog, only where the sandbox allows forms, and so this one does.
 * Still no form goes out: the policy of the page forbids that (`form-action`), and so does the one of the dashboard, which
 * holds in here as well.
 */

import { useMemo, useRef, useState, type ReactNode } from 'react'
import './design-try.css'
import { readDashboardStyleNonce, withStyleNonce } from '../../lib/artifact-html-foundation'
import { html } from '../../lib/html'
import type { Shot } from './design-answers'
import { bringToLife } from './design-live'
import type { DraftPage, Shelf } from './design-pictures'
import type { Stand } from './design-stand'
import type { Screen } from './design-still'

/** Opens the pages of the drafts in the place of their pictures, and brings those back. `waits` while a word is being written on a picture. */
export function TryKey({ stand, waits }: { stand: Stand; waits: boolean }) {
  if (!stand.canTry) return null
  return stand.tried === null
    ? html`
      <button
        type="button" className="db-try" aria-label="써 보기" disabled=${waits} onClick=${stand.toggleTry}
        title=${waits ? '쓰던 말을 남기거나 접으면 열 수 있습니다' : '진짜 페이지를 열어 눌러 보고 적어 봅니다'}
      >써<br />보기</button>`
    : html`
      <button
        type="button" className="db-try" data-lit="true" aria-label="그림으로" onClick=${stand.toggleTry}
        title="핀을 꽂는 그림으로 돌아갑니다"
      >그림<br />으로</button>`
}

function PageToTry({ text, name, screen, scale, from, isOpen, onCame }: {
  text: string; name: string; screen: Screen; scale: number; from: number
  isOpen: boolean; onCame: (came: 'open' | 'broken') => void
}) {
  const frame = useRef<HTMLIFrameElement>(null)
  // A page in an iframe is under the policy of the dashboard, too, which knows the styles that it lets in by a mark.
  const marked = useMemo(() => withStyleNonce(text, readDashboardStyleNonce()), [text])
  const load = async () => {
    const view = frame.current?.contentWindow
    if (!view) return
    try {
      await bringToLife(view, screen, from)
    } catch (error) {
      if (frame.current === null) return
      console.error(`[design-board] ${name} could not be opened to be tried out:`, error)
      onCame('broken')
      return
    }
    if (frame.current !== null) onCame('open')
  }
  return html`
    <iframe
      ref=${frame} title=${`${name} 써 보기`} sandbox="allow-same-origin allow-forms" srcDoc=${marked} onLoad=${load}
      data-open=${isOpen || undefined}
      style=${{
        width: screen.width, height: screen.height, colorScheme: screen.dark ? 'dark' : 'light',
        transform: `scale(${scale})`,
      }}
    />`
}

function WhyPicture({ children }: { children: ReactNode }) {
  return html`<div className="db-try-why" role="status">${children}</div>`
}

/** One draft on the stage while the drafts are tried out. `children` is its picture, which is there until the page is, and where there is none. */
export function Tried({ shelf, shot, page, name, screen, scale, from, stands, children }: {
  shelf: Shelf; shot: Shot; page: DraftPage | undefined; name: string
  /** What its window is. */
  screen: Screen
  scale: number
  /** The row of the page that the window begins with. */
  from: number
  /** Whether it stands before the person. A page that never did is not opened. */
  stands: boolean
  children: ReactNode
}) {
  const [came, setCame] = useState<'not yet' | 'open' | 'broken'>('not yet')
  // When another draft comes to the front, this one stays open with all that was typed there.
  const [isAsked, setAsked] = useState(stands)
  if (stands && !isAsked) setAsked(true)

  if (page === undefined) {
    return html`${children}<${WhyPicture}>이 그림을 그린 페이지가 이제 없어서 그림만 보입니다.<//>`
  }
  const file = shelf.picture(page.sha).value
  const top = Math.min(from, Math.max(0, shot.height - screen.height))
  return html`
    <div className="db-tried">
      ${came !== 'open' && html`
        <div className="db-tried-picture" style=${{ top: -top * scale, height: shot.height * scale }}>${children}</div>`}
      ${isAsked && came !== 'broken' && file.kind === 'here' && file.text !== undefined && html`
        <${PageToTry}
          text=${file.text} name=${name} screen=${screen} scale=${scale} from=${from} isOpen=${came === 'open'} onCame=${setCame}
        />`}
      ${came === 'broken' && html`<${WhyPicture}>이 브라우저에서 페이지를 열지 못해 그림만 보입니다.<//>`}
      ${file.kind === 'coming' && html`<${WhyPicture}>페이지를 가져오고 있습니다.<//>`}
      ${file.kind === 'failed' && html`
        <${WhyPicture}>
          <span>페이지를 가져오지 못했습니다. ${file.say}</span>
          <button type="button" className="db-key db-soft" onClick=${shelf.retry}>다시 가져오기</button>
        <//>`}
    </div>`
}
