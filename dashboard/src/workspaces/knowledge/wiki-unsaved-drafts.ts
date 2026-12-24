/**
 * The Wiki pages being edited and the new page being written, for the
 * signed-in session.
 *
 * The Wiki screen is unmounted whenever the screen changes, and these drafts
 * lived only in that component, so a look at another screen dropped them
 * without a word. They wait here instead, and coming back opens the editor as
 * it was left. A reload or a closed tab loses them, so the browser asks before
 * either while one holds a change, as it does for the settings drafts.
 */

import { signal } from '@preact/signals-react'
import { sessionEpoch } from '../../core/auth'
import type { WikiPageData, WikiSource } from './types'

export interface CasConflictState {
  readonly serverPage: WikiPageData
  readonly localBody: string
  readonly localTitle: string
  readonly localSummary: string
  readonly message: string
}

export interface WikiDraftState {
  readonly slug: string
  readonly title: string
  readonly summary: string
  readonly source: WikiSource
  readonly tags: string
  readonly body: string
  readonly note: string
  readonly expectedSha: string | null
  readonly expectedRev: number | null
  readonly casConflict: CasConflictState | null
  /** False until something is typed: an editor only opened has nothing to lose. */
  readonly changed: boolean
}

export type WikiDrafts = ReadonlyMap<string, WikiDraftState>

const drafts = signal<WikiDrafts>(new Map())
const newPage = signal<WikiDraftState | null>(null)

sessionEpoch.subscribe(forgetWikiDrafts)

/** The drafts by page slug, the one changed last at the end. Read during render, it draws again when they change. */
export function wikiDrafts(): WikiDrafts {
  return drafts.value
}

export function newWikiPageDraft(): WikiDraftState | null {
  return newPage.value
}

/** Puts the draft of one page. `null` forgets it, and an unchanged result does nothing. */
export function updateWikiDraft(
  slug: string,
  update: (current: WikiDraftState | null) => WikiDraftState | null,
): void {
  const current = drafts.peek().get(slug) ?? null
  const draft = update(current)
  if (draft === current) return
  const next = new Map(drafts.peek())
  next.delete(slug)
  if (draft !== null) next.set(slug, draft)
  drafts.value = next
}

export function updateNewWikiPageDraft(
  update: (current: WikiDraftState | null) => WikiDraftState | null,
): void {
  newPage.value = update(newPage.peek())
}

export function forgetWikiDrafts(): void {
  drafts.value = new Map()
  newPage.value = null
}

function warnOnUnsavedWikiDrafts(event: BeforeUnloadEvent): void {
  if (!newPage.peek()?.changed && ![...drafts.peek().values()].some((draft) => draft.changed)) return
  event.preventDefault()
  event.returnValue = ''
}

window.addEventListener('beforeunload', warnOnUnsavedWikiDrafts)
