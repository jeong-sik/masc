/**
 * A screen of masc as somebody has it before them, for the first draft of a design.
 *
 * No page may hold the dashboard in a frame, not even the dashboard (server_account_console.ml). So the person goes to the
 * screen, and a bar over it takes what they see when they say so.
 */

import type { ChangeEvent } from 'react'
import takePage from '../../../../addons/design-studio/skills/design-studio/scripts/take-page.js?function'
import './design-take.css'
import { currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { createIsland, type Island } from '../../lib/island'
import { err, ok, type Result } from '../../lib/result'
import { designBoardPath } from '../../routes/paths'
import {
  currentRoute, isDesignBoard, navigate, resolveRoute, routeAddress, ROUTE_MANIFEST, WORKSPACE_NAV,
} from '../../routes/router'
import { menuPath, screenName } from '../../routes/screen-name'
import type { Board } from './design-board'
import { tooLarge, type Thing } from './design-bring-files'

/** The screens as the menu has them. The board is for an admin, who can open every one of them. */
export function ScreenPicker({ onPick }: { onPick: (path: string) => void }) {
  return html`
    <select className="db-key db-soft db-screens" aria-label="masc 화면" value=""
      onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => onPick(currentTarget.value)}>
      <option value="">masc 화면 고르기</option>
      ${WORKSPACE_NAV.map(({ id, labelCopy }) => html`
        <optgroup key=${id} label=${resolveCopy(labelCopy)}>
          ${ROUTE_MANIFEST.filter(({ workspace }) => workspace === id).map(({ path }) => html`
            <option key=${path} value=${path}>${screenName(resolveRoute(path))}</option>`)}
        </optgroup>`)}
    </select>`
}

/** What stands there is copied before this returns. Its styles are read after that. */
async function screenNow(name: string): Promise<Result<Thing, string>> {
  const { workspace, subroute, entityTab } = currentRoute.peek()
  const called = [...new Set([workspace, subroute, entityTab])].filter(Boolean).join('-')
  // A script lays out many of the screens for the width of the window, so it is drawn at that one.
  const frames = [String(window.innerWidth)]
  try {
    const file = await new Promise<Blob>((give, fail) => { takePage(give).catch(fail) })
    const refusal = tooLarge(name, file.size, '보이는 목록을 줄이면 작아집니다.')
    if (refusal !== null) return err(refusal)
    return ok({ sent: { from: 'page', text: await file.text(), called, brief: name, frames }, without: [] })
  } catch (error) {
    console.error('[design-board] A screen could not be taken:', error)
    return err(`${name} · 화면을 저장하지 못했습니다. 다시 가져와 주세요.`)
  }
}

/** Goes to a screen. `begin` gets what is taken there, or wherever the person walks on to. */
export function goAndTake(
  { installationId }: Board, path: string, begin: (name: string, taken: Promise<Result<Thing, string>>) => void,
): void {
  navigate(path)
  const goBack = () => { navigate(designBoardPath(installationId)) }
  const epoch = currentSessionEpoch()
  /** `null` once the person is back at a board, or somebody else has signed in. */
  let bar: Island | null = createIsland(document.body)
  const close = () => {
    for (const stop of watching) stop()
    bar?.remove()
    bar = null
  }
  // It is no part of a screen: it goes along with the person, so it follows the address of the moment.
  const watching = [
    currentRoute.subscribe(route => { if (isDesignBoard(route)) close() }),
    sessionEpoch.subscribe(now => { if (now !== epoch) close() }),
  ]
  const take = async () => {
    const name = resolveCopy(menuPath(routeAddress(currentRoute.peek())))
    // The bar is no part of the screen.
    bar?.remove()
    const taken = screenNow(name)
    bar = createIsland(document.body)
    bar.render(html`<div className="db-take"><strong role="status">시안으로 옮기고 있습니다</strong></div>`)
    begin(name, taken)
    await taken
    if (bar !== null) goBack()
  }
  bar.render(html`
    <div className="db-take" role="region" aria-label="화면 가져오기">
      <p>화면의 이름과 글이 접힌 곳까지 그대로 시안에 들어갑니다.</p>
      <button type="button" className="db-key db-soft" onClick=${goBack}>돌아가기</button>
      <button type="button" className="db-key" onClick=${take}>이 화면 가져오기</button>
    </div>`)
}
