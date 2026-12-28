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

import { batch, signal } from '@preact/signals-react'
import { graphql, readInlineData } from 'relay-runtime'
import type { WikiTabSaveMutation$data } from '../../__generated__/WikiTabSaveMutation.graphql'
import type {
  WikiUnsavedDrafts_page$data,
  WikiUnsavedDrafts_page$key,
} from '../../__generated__/WikiUnsavedDrafts_page.graphql'
import { holdUnsaved } from '../../core/unsaved'
import type { WikiSource } from './wiki-source'

const editedPage = graphql`
  fragment WikiUnsavedDrafts_page on WikiPage @inline {
    slug
    title
    summary
    source
    tags
    revision
    sha256
    detail {
      bodyMarkdown
    }
  }
`

/** What an edit of a page starts from. */
export type WikiEditedPage = WikiUnsavedDrafts_page$data

export function wikiEditedPage(page: WikiUnsavedDrafts_page$key): WikiEditedPage {
  return readInlineData(editedPage, page)
}

export interface WikiDraftState {
  readonly slug: string
  readonly title: string
  readonly summary: string
  readonly source: WikiSource
  readonly tags: string
  readonly body: string
  readonly note: string
  /** A new page keeps its original editor while its slug and revision change. */
  readonly creationIdentity?: object
  /** Edits share this object until a save commits. Reopening starts a new
   * base even if the page still has exactly the same revision and hash. */
  readonly base:
    | { readonly kind: 'new' }
    | { readonly kind: 'saved'; readonly revision: number; readonly sha256: string }
  /** The page that a refused save found where `base` was. */
  readonly casConflict: WikiEditedPage | null
  /** False until something is typed: an editor only opened has nothing to lose. */
  readonly changed: boolean
}

export function wikiDraftOf(page: WikiEditedPage): WikiDraftState {
  return {
    slug: page.slug,
    title: page.title,
    summary: page.summary,
    source: page.source,
    tags: page.tags.join(', '),
    body: page.detail.bodyMarkdown,
    note: '',
    base: { kind: 'saved', revision: page.revision, sha256: page.sha256 },
    casConflict: null,
    changed: false,
  }
}

export type WikiDrafts = ReadonlyMap<string, WikiDraftState>

const drafts = signal<WikiDrafts>(new Map())
const newPage = signal<WikiDraftState | null>(null)

holdUnsaved({
  isHeld: () => newPage.peek()?.changed === true || [...drafts.peek().values()].some((draft) => draft.changed),
  forget: forgetWikiDrafts,
})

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

/** Commit metadata belongs to the write. A later page read may already
 * include someone else's changes, which this editor has never seen. */
export function acceptWikiSave(
  submitted: WikiDraftState,
  { action, revision, sha256 }: Extract<WikiTabSaveMutation$data['saveWikiPage'], { __typename: 'SaveWikiPageSuccess' }>,
): void {
  const slug = submitted.slug.trim()
  // The editor of a page that was removed has a new base too, and stays under its slug.
  const inNewPage = newPage.peek()?.base === submitted.base
  const current = inNewPage ? newPage.peek() : drafts.peek().get(slug)
  if (!current || current.base !== submitted.base || current.slug.trim() !== slug) return
  if (current === submitted) {
    if (inNewPage) newPage.value = null
    else updateWikiDraft(slug, () => null)
    return
  }
  // Never replace an independently opened editor with the new page draft.
  if (inNewPage && drafts.peek().has(slug)) return
  const source = action === 'UPDATED' && submitted.casConflict
    ? submitted.casConflict.source
    : submitted.source
  batch(() => {
    if (inNewPage) newPage.value = null
    updateWikiDraft(slug, () => ({
      ...current, slug, source, base: { kind: 'saved', revision, sha256 }, casConflict: null,
    }))
  })
}

export function forgetWikiDrafts(): void {
  drafts.value = new Map()
  newPage.value = null
}
