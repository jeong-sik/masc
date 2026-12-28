/**
 * Settings: shared prompts
 *
 * - Lists the prompts (`Query.prompts`) by what each prompt is for
 *   (`prompt-names.ts`). The pieces the server fills into a larger text
 *   (`FRAGMENT`) join the list behind a switch; the others, which an operator
 *   writes whole, are always shown. The Keeper world's value system
 *   (`keeper.worldview`) is one of those, and the per-turn world frame is the
 *   `keeper.world.*` fragments.
 * - The answer lives in the Relay store (`prompts-read.ts`). The list, the
 *   open prompt (`prompt-detail.ts`), the texts the server does not use
 *   (`prompts-held-back.ts`) and a preset's comparison (`preset-detail.ts`)
 *   each read their own part of it, so what a write answers
 *   (`prompt-writes.ts`) shows in all of them.
 * - Only an admin may write, so another session gets no editor.
 * - Drafts and requests live in `prompt-edits.ts`, so they outlast the detail
 *   and the tab.
 * - Presets hold these texts together with the models and the Keepers' own
 *   instructions, and have a page of their own (`presets-tab.ts`).
 */

import { html } from '../../lib/html'
import { currentUiLang } from '../../lib/copy'
import { isDismissEscape } from '../../lib/keyboard'
import { listNavDelta as sharedListNavDelta } from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactNode, type SyntheticEvent } from 'react'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  return sharedListNavDelta(event, { homeEnd: 'always', acceptLowercaseJK: false })
}
import { graphql, useFragment } from 'react-relay'
import type { PromptsTabCatalogQuery } from '../../__generated__/PromptsTabCatalogQuery.graphql'
import promptDetailFragment, { type PromptDetail_prompt$key } from '../../__generated__/PromptDetail_prompt.graphql'
import type {
  PromptsTabCatalog_query$data,
  PromptsTabCatalog_query$key,
} from '../../__generated__/PromptsTabCatalog_query.graphql'
import { authSession, canAccessAdmin, canAccessMemberWorkspace, sessionEpoch } from '../../core'
import { useUnnamedReads } from '../../core/followed-reads'
import { answerRoot, useStoreRead, type StoreReadOpening } from '../../core/relay-store-read'
import { MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives'
import { SettingsLink } from '../settings/settings-link'
import { Chip, SourceChip } from './prompt-chip'
import { PromptDetail } from './prompt-detail'
import { promptEditsFor, setPromptDraft, type PromptDraft, type PromptEdits } from './prompt-edits'
import { groupPrompts, type NamedPrompt } from './prompt-names'
import { fieldStyle } from './prompt-styles'
import { HeldBackTexts } from './prompts-held-back'
import { promptsRead } from './prompts-read'
import './prompts.css'

void graphql`
  query PromptsTabCatalogQuery {
    ...PromptsTabCatalog_query
  }
`

const catalogFragment = graphql`
  fragment PromptsTabCatalog_query on Query {
    prompts {
      prompts {
        ...PromptsTabPrompt_prompt @relay(mask: false)
        ...PromptDetail_prompt
      }
      ...PromptsHeldBack_catalog
      ...PresetDetailOverrides_catalog
    }
  }
`

void graphql`
  fragment PromptsTabPrompt_prompt on PromptItem {
    key
    category
    description
    operatorSurface
    source
    authoringIssues {
      value
    }
    override {
      defaultMoved
    }
  }
`

type ListedPrompt = PromptsTabCatalog_query$data['prompts']['prompts'][number]

function matchesSearch({ entry, name, about }: NamedPrompt<ListedPrompt>, group: string, needle: string): boolean {
  return `${entry.key}\n${entry.description}\n${name ?? ''}\n${about}\n${group}`.toLowerCase().includes(needle)
}

/** The text in force was written over another default. */
function hasMovedDefault({ source, override }: ListedPrompt): boolean {
  return source === 'OVERRIDE' && override?.defaultMoved === true
}

function needsPromptAttention(entry: ListedPrompt, drafts: PromptEdits['drafts']): boolean {
  return entry.authoringIssues.length > 0
    || hasMovedDefault(entry)
    || entry.source === 'MISSING'
    || drafts.has(entry.key)
}

/** Why there is no list, or why the one that is shown may not be the newest. */
function readFailure(opening: StoreReadOpening<PromptsTabCatalogQuery>): string | null {
  switch (opening.kind) {
    case 'reading':
    case 'not_permitted':
      return null
    case 'unreadable':
      return `프롬프트 목록을 읽지 못했습니다: ${opening.read.kind === 'failed' ? opening.read.error.message : opening.read.reason ?? '서버가 목록을 주지 않았습니다.'}`
    case 'readable':
      return opening.refreshError === null ? null : `프롬프트 목록을 다시 읽지 못했습니다: ${opening.refreshError}`
  }
}

/** The shared prompts, read again when a person comes back to the page. `null` until there is a list. */
export function usePromptCatalog() {
  const opening = useStoreRead(promptsRead)
  const root: PromptsTabCatalog_query$key | null = answerRoot(promptsRead, opening)
  const catalog = useFragment(catalogFragment, root)?.prompts ?? null
  useUnnamedReads(() => { if (canAccessMemberWorkspace(authSession.peek())) void promptsRead.refresh('mount') })
  return { opening, catalog }
}

/** A linked view reads the saved template, never an open editor's draft or
 *  the first item of a catalog that no longer contains the requested key. */
export function SavedPromptPreview({ promptKey }: { readonly promptKey: string }) {
  const { opening, catalog } = usePromptCatalog()
  const row: PromptDetail_prompt$key | null = catalog?.prompts.find(item => item.key === promptKey) ?? null
  const prompt = useFragment(promptDetailFragment, row)
  if (opening.kind === 'not_permitted') return html`<p role="status">이 계정에는 공용 프롬프트를 읽을 권한이 없습니다.</p>`
  if (opening.kind === 'reading') return html`<p role="status">프롬프트를 읽고 있습니다.</p>`
  const failure = readFailure(opening)
  if (failure) return html`<p role="alert">${failure}</p>`
  if (!prompt || prompt.source === 'MISSING') return html`<p role="alert">${promptKey} 본문이 없습니다.</p>`
  if (prompt.source === '%future added value') return html`<p role="alert">프롬프트 출처를 확인할 수 없습니다.</p>`
  return html`
    <div><${SourceChip} source=${prompt.source} /> 저장된 템플릿 · <code>${prompt.key}</code></div>
    <pre tabIndex=${0} data-testid="saved-prompt-preview">${prompt.effective}</pre>
  `
}

/** `title` is the heading of the settings page. */
export function PromptsTab({ title, linkedPrompt }: { readonly title: ReactNode; readonly linkedPrompt?: string }) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canReadPrompts = canAccessMemberWorkspace(session)
  const canEdit = canAccessAdmin(session)
  const { opening, catalog } = usePromptCatalog()
  const failure = readFailure(opening)
  const [search, setSearch] = useState('')
  const [withFragments, setWithFragments] = useState(false)
  const [onlyOverrides, setOnlyOverrides] = useState(false)
  const [onlyAttention, setOnlyAttention] = useState(false)
  // A missing linked prompt must never open the first unrelated editor.
  const linkedKey = linkedPrompt?.trim() || null
  const [pickedKey, setPickedKey] = useState<string | null>(linkedKey)
  const [kbdCursorIndex, setKbdCursorIndex] = useState<number | null>(null)
  const kbdCursorRef = useRef<number | null>(null)
  kbdCursorRef.current = kbdCursorIndex
  const rowsRef = useRef<readonly ListedPrompt[]>([])
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
  const listRef = useRef<HTMLDivElement>(null)
  const { drafts, writes } = promptEditsFor(epoch)

  const attentionCount = useMemo(
    () => (catalog === null ? 0 : catalog.prompts.filter(p => needsPromptAttention(p, drafts)).length),
    [catalog, drafts],
  )
  const lang = currentUiLang()
  const groups = useMemo(() => {
    if (catalog === null) return []
    const needle = search.trim().toLowerCase()
    const listed = catalog.prompts.filter(p =>
      (onlyAttention || withFragments || p.operatorSurface !== 'FRAGMENT')
      && (!onlyAttention || needsPromptAttention(p, drafts))
      && (!onlyOverrides || p.source === 'OVERRIDE'))
    return groupPrompts(listed, lang)
      .map(group => ({ ...group, prompts: group.prompts.filter(p => matchesSearch(p, group.title, needle)) }))
      .filter(group => group.prompts.length > 0)
  }, [catalog, search, withFragments, onlyOverrides, onlyAttention, drafts, lang])
  const rows = useMemo(() => groups.flatMap(group => group.prompts.map(({ entry }) => entry)), [groups])
  // The first prompt is open before anyone picks one, so the page shows its editor.
  const selectedKey = pickedKey ?? rows[0]?.key ?? null
  const selectedKeyRef = useRef<string | null>(selectedKey)
  selectedKeyRef.current = selectedKey
  const selected = catalog?.prompts.find(p => p.key === selectedKey) ?? null
  rowsRef.current = rows

  useEffect(() => {
    if (!canReadPrompts) return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null) return
      const items = rowsRef.current
      if (items.length === 0) return
      const rowBtns = Array.from(listRef.current?.querySelectorAll<HTMLButtonElement>('[role="listitem"] button') ?? [])
      const activeIdx = document.activeElement instanceof HTMLButtonElement
        ? rowBtns.indexOf(document.activeElement)
        : -1
      const selectedIdx = items.findIndex((p) => p.key === selectedKeyRef.current)
      const currentIdx = activeIdx >= 0
        ? activeIdx
        : kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < items.length
          ? kbdCursorRef.current
          : selectedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const entry = items[targetIdx]
        if (!entry) return
        event.preventDefault()
        setKbdCursorIndex(targetIdx)
        setPickedKey(entry.key)
        return
      }
      const nextIdx = action === 'home'
        ? 0
        : action === 'end'
          ? items.length - 1
          : currentIdx < 0
            ? 0
            : Math.max(0, Math.min(items.length - 1, currentIdx + action))
      event.preventDefault()
      setKbdCursorIndex(nextIdx)
      const rowBtn = rowBtns[nextIdx]
      if (rowBtn) {
        rowBtn.scrollIntoView?.({ block: 'nearest' })
        rowBtn.focus()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [canReadPrompts])

  // An edited prompt stays open while a search or a filter changes the list.
  const setDraft = (key: string, draft: PromptDraft | undefined) => {
    setPickedKey(key)
    setPromptDraft(epoch, key, draft)
  }

  const master = html`
    <div className="pr-pane pr-pane--list">
      <div style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center' }}>
        <input
          type="search"
          data-shortcut-search="true"
          aria-label="프롬프트 찾기"
          placeholder="프롬프트 찾기…"
          value=${search}
          onInput=${(e: SyntheticEvent) => setSearch((e.currentTarget as HTMLInputElement).value)}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
            if (!isDismissEscape(e)) return
            e.preventDefault()
            e.stopPropagation()
            if (search !== '') {
              setSearch('')
            } else {
              e.currentTarget.blur()
            }
          }}
          style=${{ ...fieldStyle, flex: '1 1 0%', minWidth: 0 }}
        />
        <${RefreshButton} onRefresh=${() => promptsRead.refresh('manual')} />
      </div>
      <div className="pr-filters">
        <label className="ap-touch-label"><input type="checkbox" checked=${withFragments} onChange=${() => setWithFragments(v => !v)} /> 다른 글에 들어가는 조각도 보기</label>
        <label className="ap-touch-label"><input type="checkbox" checked=${onlyOverrides} onChange=${() => setOnlyOverrides(v => !v)} /> 고친 것만</label>
        ${(attentionCount > 0 || onlyAttention) && html`
          <button
            type="button"
            className="btn-ghost btn-compact"
            data-testid="prompts-attention-only"
            aria-pressed=${onlyAttention}
            onClick=${() => setOnlyAttention(v => !v)}
          >
            확인할 것 ${attentionCount}
          </button>
        `}
      </div>
      ${failure !== null && html`<div role="alert" className="ap-error">${failure}</div>`}
      ${catalog !== null && html`<${HeldBackTexts} catalog=${catalog} canEdit=${canEdit} writes=${writes} />`}
      <div ref=${listRef} className="pr-list" aria-label="프롬프트 목록" role="group">
        ${catalog === null
          ? html`<div className="dtable-absent">${opening.kind === 'reading' ? '프롬프트 불러오는 중…' : '프롬프트 목록이 없습니다.'}</div>`
          : rows.length === 0
            ? html`<div className="dtable-absent">조건에 맞는 프롬프트가 없습니다.</div>`
            : groups.map(group => html`
              <section key=${group.title} className="pr-group" aria-label=${group.title}>
                <h4>${group.title}</h4>
                <div role="list">
                  ${group.prompts.map(({ entry: p, name, about }) => {
                    const index = rows.indexOf(p)
                    return html`
                      <div key=${p.key} role="listitem">
                        <button
                          type="button"
                          className="pr-row"
                          data-opens-detail
                          data-prompt-key=${p.key}
                          aria-current=${p.key === selectedKey ? 'true' : undefined}
                          data-kbd-cursor=${index === kbdCursorIndex ? 'true' : undefined}
                          onClick=${() => {
                            setKbdCursorIndex(index)
                            setPickedKey(p.key)
                          }}
                        >
                          <span className=${name === undefined ? 'mono' : undefined} style=${{ overflowWrap: 'anywhere' }}>${name ?? p.key}</span>
                          ${p.source !== 'FILE' && html`<${SourceChip} source=${p.source} />`}
                          ${hasMovedDefault(p) && html`<${Chip} tone="warn">기본 글이 바뀜</${Chip}>`}
                          ${p.authoringIssues.length > 0 && html`<${Chip} tone="bad">작성 오류</${Chip}>`}
                          ${drafts.has(p.key) && html`<${Chip} tone="info">저장 안 함</${Chip}>`}
                          <span className="pr-row-about">${about}</span>
                        </button>
                      </div>
                    `
                  })}
                </div>
              </section>
            `)}
        ${canEdit && html`
          <p className="pr-elsewhere">Keeper가 스스로 깨어날 때 받는 글은 따로 있습니다. <${SettingsLink} page="keepers" section="start" /></p>
          <p className="pr-elsewhere">고친 글은 모델, 지시문과 함께 이름을 붙여 저장해 둘 수 있습니다. <${SettingsLink} page="presets" nameOnly /></p>
        `}
      </div>
    </div>
  `

  const detail = selected === null
    ? null
    : html`<${PromptDetail}
        key=${selected.key}
        prompt=${selected}
        canEdit=${canEdit}
        draft=${drafts.get(selected.key)}
        onDraft=${(draft: PromptDraft | undefined) => setDraft(selected.key, draft)}
        write=${writes.get(selected.key)}
      />`

  if (!canReadPrompts) {
    return html`
      <div className="ap-tab-body" data-testid="settings-prompts">
        <header className="set-page-head">${title}</header>
        <div className="wka-card" role="status" data-testid="prompts-mode-notice" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          작업 공간 구성원(Admin/Worker)만 공유 프롬프트를 조회할 수 있습니다.
        </div>
      </div>
    `
  }

  return html`
    <div ref=${rootRef} className="set-panel-fill" data-testid="settings-prompts">
      <header className="set-page-head">${title}</header>
      ${catalog !== null && pickedKey !== null && selected === null && html`
        <p role="status">선택한 프롬프트를 찾을 수 없습니다. 목록에서 다시 골라 주세요.</p>
      `}
      ${!canEdit && html`
        <div className="wka-card" role="status" data-testid="prompts-admin-locked" style=${{ flexShrink: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          읽을 수만 있습니다. 프롬프트는 관리자가 고칩니다.
        </div>
      `}
      <div style=${{ flex: '1 1 0%', minHeight: 0 }}>
        <${MasterDetail}
          masterLabel="프롬프트 목록"
          detailLabel="프롬프트"
          master=${master}
          detail=${detail}
          hasSelection=${selected !== null}
          selectionKey=${selectedKey}
          linkedKey=${linkedKey}
          emptyDetail=${html`<div className="pr-pane dtable-absent">왼쪽에서 프롬프트를 고르세요.</div>`}
        />
      </div>
    </div>
  `
}
