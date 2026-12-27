import type { SaveWikiPageInput } from '../../__generated__/WikiTabSaveMutation.graphql'
import type { WikiSource } from './types'
import type { WikiDraftState } from './wiki-unsaved-drafts'

export type WikiRequiredField = 'slug' | 'title' | 'summary' | 'body'

export interface MissingWikiField {
  readonly kind: 'missing'
  readonly field: WikiRequiredField
  readonly message: string
}

function wikiSourceInput(source: WikiSource): 'DIRECT_EXPERIENCE' | 'RESEARCH' | 'EXPERIMENT' | 'OBSERVATION' {
  switch (source) {
    case 'direct_experience': return 'DIRECT_EXPERIENCE'
    case 'research': return 'RESEARCH'
    case 'experiment': return 'EXPERIMENT'
    case 'observation': return 'OBSERVATION'
  }
}

/** The comparison and the write use the same fields, including a cleared tag list. */
export function wikiDraftContent(draft: WikiDraftState) {
  return {
    title: draft.title.trim(),
    summary: draft.summary.trim(),
    tags: draft.tags.split(',').map((tag) => tag.trim()).filter(Boolean),
    body: draft.body,
  }
}

/** Check the values the editor actually sends. Wiki_page_save requires
 * nonblank single-line fields and a nonempty Markdown body. */
export function prepareWikiSave(
  draft: WikiDraftState,
  override?: { readonly sha256: string; readonly revision: number },
): MissingWikiField | { readonly kind: 'ready'; readonly input: SaveWikiPageInput } {
  const slug = draft.slug.trim()
  const content = wikiDraftContent(draft)
  if (!slug) return { kind: 'missing', field: 'slug', message: '페이지 주소에 쓸 이름을 입력하세요.' }
  if (!content.title) return { kind: 'missing', field: 'title', message: '페이지 제목을 입력하세요.' }
  if (!content.summary) return { kind: 'missing', field: 'summary', message: '페이지 요약을 한 줄로 입력하세요.' }
  if (content.body === '') return { kind: 'missing', field: 'body', message: '본문을 입력하세요.' }
  const base = override ?? (draft.base.kind === 'saved' ? draft.base : null)
  return {
    kind: 'ready',
    input: {
      slug,
      ...content,
      // The server requires a source on creation and keeps it on updates,
      // including a retry after another writer created the same slug.
      ...(base === null ? { source: wikiSourceInput(draft.source) } : {}),
      note: draft.note.trim() || 'dashboard edit',
      expectedSha256: base?.sha256 ?? null,
      expectedRevision: base?.revision ?? null,
    },
  }
}
