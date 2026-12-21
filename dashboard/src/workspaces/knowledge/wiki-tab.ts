/**
 * `3 Knowledge > Librarian Wiki` Tab (`wiki-tab.ts` — BRAND NEW!)
 *
 * - `MasterDetail`:
 *   - Server-filtered Wiki Connection with Relay pagination and fragments.
 *   - Submitted search (`WikiSearchQuery`) and selected revision Log (`WikiLogPanelQuery`).
 *   - Independent Lint, detail, search and Log query lifetimes.
 *   - Safe sanitized Markdown preview (`marked` + `dompurify`).
 *   - CAS Markdown Editor (`WikiTabSaveMutation` with `expectedSha256` & `expectedRevision`)
 *     with the latest canonical page in conflict responses and local diff recovery.
 */

import { html } from '../../lib/html'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  Suspense,
  type SyntheticEvent,
  type DragEvent as ReactDragEvent,
  type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import './wiki-editor.css'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import {
  authSession,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  isSharedWorkspaceReadOnly,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { extractObserverTopics, markViewSynced, subscribeObserverFrames, subscribeObserverResync } from '../../core/observer'
import { RelayEnvironmentProvider, useMutation, useQueryLoader, type PreloadedQuery } from 'react-relay'
import { readInlineData, type Disposable } from 'relay-runtime'
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { mapWikiSource } from '../../api/wiki'
import type { WikiTabIndexQuery } from '../../__generated__/WikiTabIndexQuery.graphql'
import type { WikiTabLintQuery } from '../../__generated__/WikiTabLintQuery.graphql'
import type { WikiTabSaveMutation, WikiTabSaveMutation$data } from '../../__generated__/WikiTabSaveMutation.graphql'
import type { WikiPageDetailQuery } from '../../__generated__/WikiPageDetailQuery.graphql'
import type { WikiPageDetail_inline$key } from '../../__generated__/WikiPageDetail_inline.graphql'
import { wikiTabSaveMutation } from './wiki-relay'
import { MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import { computeMarkdownLineDiff } from './wiki-diff'
import { formatRelativeTime } from '../../lib/format-time'
import { dataTransferHasFiles, WORKSPACE_MEDIA_ACCEPT, useWorkspaceMediaComposer } from '../../lib/use-workspace-media-composer'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast } from '../../shell/shell-state'
import { createButtonFace, refreshIcon } from '../../components/common/list-head-buttons'
import { WikiEmbedPicker, type WikiEmbedPages } from './wiki-embed-picker'
import { WikiPageDetail, wikiPageDetailData, wikiPageDetailInlineFragment, wikiPageDetailQuery } from './wiki-page-detail'
import { WikiSearchResults } from './wiki-search-results'
import { WikiLogPanel } from './wiki-log-panel'
import { DocumentTabs, UnsavedRowMark, reorderDocumentTabs, type DocumentTabItem } from './document-tabs'
import {
  EditorFormatBar,
  SlashCommandMenu,
  UploadQueuePanel,
  filterSlashCommands,
  type SlashCommandOption,
} from './unified-doc-editor'
import {
  WIKI_SOURCES,
  type WikiPageData,
  type WikiSource,
  type WorkspaceViewProps,
} from './types'
import { isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { scrollVlistIndexIntoView } from '../../lib/vlist-scroll'

const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'
const KBD_NAV_CONTAINER_SELECTOR =
  '[role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableTarget(event.target)) return null
  if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]')) {
    return null
  }
  if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return null
  const inVlist = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
  if (event.code === 'KeyJ' || event.key === 'j' || (!inVlist && event.key === 'ArrowDown')) return 1
  if (event.code === 'KeyK' || event.key === 'k' || (!inVlist && event.key === 'ArrowUp')) return -1
  if (!inVlist && event.key === 'Home') return 'home'
  if (!inVlist && event.key === 'End') return 'end'
  if (event.key === 'Enter') {
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}
import { ErrorBoundary } from '../../components/common/error-boundary'
import { WikiLintPanel, wikiTabLintQuery } from './wiki-lint-panel'
import {
  DEFAULT_WIKI_PAGE_FILTERS,
  useWikiPageList,
  wikiPageQueryVariables,
  wikiTabIndexQuery,
  type WikiPageFilters,
  type WikiPageListData,
  type WikiPageListNode,
} from './wiki-page-list'

type WikiLeftView = 'pages' | 'lint' | 'log'
type WikiEditorViewMode = 'write' | 'split' | 'preview'

const SPLIT_PREVIEW_DEBOUNCE_MS = 150

function wikiSourceInput(source: WikiSource): 'DIRECT_EXPERIENCE' | 'RESEARCH' | 'EXPERIMENT' | 'OBSERVATION' {
  switch (source) {
    case 'direct_experience': return 'DIRECT_EXPERIENCE'
    case 'research': return 'RESEARCH'
    case 'experiment': return 'EXPERIMENT'
    case 'observation': return 'OBSERVATION'
  }
}

function embedPagesOf(indexData: WikiPageListData | null, indexError: string | null): WikiEmbedPages {
  if (indexData) return { kind: 'ready', pages: indexData.pages }
  if (indexError) return { kind: 'failed', message: indexError }
  return { kind: 'loading' }
}

interface CasConflictState {
  readonly serverPage: WikiPageData
  readonly localBody: string
  readonly localTitle: string
  readonly localSummary: string
  readonly message: string
}

const NEW_WIKI_TAB_ID = '__new__'

interface WikiDraftState {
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
}

function createDraftFromPage(page: WikiPageData, summary: string, source: WikiSource): WikiDraftState {
  return {
    slug: page.slug,
    title: page.frontmatter.title,
    summary,
    source,
    tags: page.frontmatter.tags.join(', '),
    body: page.body_markdown,
    note: '',
    expectedSha: page.sha256,
    expectedRev: page.frontmatter.revision,
    casConflict: null,
  }
}

function createEmptyNewPageDraft(): WikiDraftState {
  return {
    slug: '',
    title: '',
    summary: '',
    source: 'observation',
    tags: '',
    body: '',
    note: 'create page',
    expectedSha: null,
    expectedRev: null,
    casConflict: null,
  }
}

interface WikiTabContentProps extends WorkspaceViewProps {
  readonly queryRef: PreloadedQuery<WikiTabIndexQuery>
  readonly filters: WikiPageFilters
  readonly onFiltersChange: (filters: WikiPageFilters) => void
  readonly refreshIndex: () => Promise<boolean>
  readonly refreshing: boolean
  readonly refreshError: string | null
}

interface WikiTabContentBodyProps extends WikiTabContentProps {
  readonly indexData: WikiPageListData | null
  readonly indexError: string | null
  readonly onIndexRetry?: () => void
}

function WikiTabContent(props: WikiTabContentProps) {
  const [retryVersion, setRetryVersion] = useState(0)
  return html`
    <${ErrorBoundary}
      key=${retryVersion}
      label="Wiki 인덱스"
      fallback=${(error: Error, reset: () => void) => html`
        <${WikiTabContentBody}
          ...${props}
          indexData=${null}
          indexError=${error.message}
          onIndexRetry=${() => {
            void props.refreshIndex().then((succeeded) => {
              if (succeeded) {
                setRetryVersion((value) => value + 1)
                reset()
              }
            })
          }}
        />
      `}
    >
      <${WikiTabContentData} ...${props} />
    <//>
  `
}

function WikiTabContentData(props: WikiTabContentProps) {
  const indexData = useWikiPageList(props.queryRef, props.filters)
  return html`<${WikiTabContentBody} ...${props} indexData=${indexData} indexError=${null} />`
}

function WikiTabContentBody(props: WikiTabContentBodyProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canReadDiagnostics = canReadMember && !isSharedWorkspaceReadOnly(session)
  const editLocked = !canManageWorkspaceContent(session)
  const canUploadAttachments = !editLocked
  const [requestedLeftView, setLeftView] = useState<WikiLeftView>('pages')
  const leftView = canReadDiagnostics ? requestedLeftView : 'pages'
  const {
    wikiIndex,
    pages: displayedPages,
    hasNext,
    isLoadingNext,
    loadNextPage,
    paginationError,
  } = props.indexData ?? {
    wikiIndex: null,
    pages: [],
    hasNext: false,
    isLoadingNext: false,
    loadNextPage: () => undefined,
    paginationError: null,
  }
  const loading = props.refreshing
  const loadError = props.refreshError ?? props.indexError ?? paginationError
  const [searchActive, setSearchActive] = useState(false)

  const tagFilter = props.filters.tag
  const sourceFilter = props.filters.source
  const sort = props.filters.sort

  // Active Page & Per-Tab Editor Drafts / CAS Recovery
  const [selectedSlug, setSelectedSlug] = useState<string | null>(props.entityId ?? null)
  const [openSlugs, setOpenSlugs] = useState<readonly string[]>(() => (props.entityId ? [props.entityId] : []))

  const [creatingNew, setCreatingNew] = useState(false)
  const [draftsBySlug, setDraftsBySlug] = useState<ReadonlyMap<string, WikiDraftState>>(() => new Map())
  const [newPageDraft, setNewPageDraft] = useState<WikiDraftState | null>(null)
  const [slashMenuOpen, setSlashMenuOpen] = useState(false)
  const [slashQuery, setSlashQuery] = useState('')
  const [slashActiveIdx, setSlashActiveIdx] = useState(0)
  const [commitSave, saving] = useMutation<WikiTabSaveMutation>(wikiTabSaveMutation)
  const [saveFeedback, setSaveFeedback] = useState<{ kind: 'err'; message: string } | null>(null)
  const [blockedDropNotice, setBlockedDropNotice] = useState<string | null>(null)
  const [editorViewMode, setEditorViewMode] = useState<WikiEditorViewMode>('split')
  const editorTabs = useManualTabs(editorViewMode)
  const [previewBody, setPreviewBody] = useState('')
  const submitSaveRef = useRef<() => Promise<void>>(async () => {})
  const savingRef = useRef(false)
  const saveAbortRef = useRef<Disposable | null>(null)
  const mountedRef = useRef(true)

  const selectedSlugRef = useRef(selectedSlug)
  selectedSlugRef.current = selectedSlug
  const [kbdCursorIndex, setKbdCursorIndex] = useState<number | null>(null)
  const kbdCursorRef = useRef<number | null>(null)
  kbdCursorRef.current = kbdCursorIndex
  const displayedPagesRef = useRef<readonly WikiPageListNode[]>([])
  const wikiMasterRef = useRef<HTMLDivElement>(null)
  const filterBarRef = useRef<HTMLDivElement>(null)
  const wikiListRef = useRef<VirtualListHandle | null>(null)
  useShortcutSearchTarget(filterBarRef)
  const creatingNewRef = useRef(creatingNew)
  creatingNewRef.current = creatingNew
  const draftsBySlugRef = useRef(draftsBySlug)
  draftsBySlugRef.current = draftsBySlug
  const newPageDraftRef = useRef(newPageDraft)
  newPageDraftRef.current = newPageDraft

  const activeDraft: WikiDraftState | null = creatingNew
    ? newPageDraft
    : (selectedSlug ? draftsBySlug.get(selectedSlug) ?? null : null)
  const editing = activeDraft !== null
  const editSlug = activeDraft?.slug ?? ''
  const editTitle = activeDraft?.title ?? ''
  const editSummary = activeDraft?.summary ?? ''
  const editSource: WikiSource = activeDraft?.source ?? 'observation'
  const editTags = activeDraft?.tags ?? ''
  const editBody = activeDraft?.body ?? ''
  const editNote = activeDraft?.note ?? ''
  const expectedSha = activeDraft?.expectedSha ?? null
  const expectedRev = activeDraft?.expectedRev ?? null
  const casConflict = activeDraft?.casConflict ?? null

  const updateActiveDraft = useCallback((patch: Partial<WikiDraftState>) => {
    if (creatingNewRef.current) {
      setNewPageDraft((prev) => (prev ? { ...prev, ...patch } : prev))
      return
    }
    const slug = selectedSlugRef.current
    if (!slug) return
    setDraftsBySlug((prev) => {
      const cur = prev.get(slug)
      if (!cur) return prev
      const next = new Map(prev)
      next.set(slug, { ...cur, ...patch })
      return next
    })
  }, [])

  const handleEditBodyChange = useCallback((nextBody: string) => {
    updateActiveDraft({ body: nextBody })
  }, [updateActiveDraft])

  const editorDraftKey = editing
    ? (creatingNew ? 'wiki:new' : `wiki:edit:${editSlug}`)
    : 'wiki:idle'

  const mediaComposer = useWorkspaceMediaComposer({
    value: editBody,
    onChange: handleEditBodyChange,
    draftKey: editorDraftKey,
    disabled: editLocked || saving || !canUploadAttachments,
  })
  const resetUploadUi = mediaComposer.reset

  const dropUploadAvailable = canUploadAttachments && editorViewMode !== 'preview' && !saving

  const handleBlockedDragOver = useCallback((e: ReactDragEvent) => {
    if (!dataTransferHasFiles(e.dataTransfer)) return
    e.preventDefault()
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'none'
  }, [])

  const handleBlockedDrop = useCallback((e: ReactDragEvent) => {
    if (!dataTransferHasFiles(e.dataTransfer)) return
    e.preventDefault()
    e.stopPropagation()
    const msg = canUploadAttachments
      ? '현재 보기에서는 첨부 업로드 드롭을 사용할 수 없습니다. 편집 또는 분할 모드에서 올려 주세요.'
      : '첨부 업로드는 관리자 세션에서만 사용할 수 있습니다.'
    setBlockedDropNotice(msg)
    pushShellToast(msg, 'info')
  }, [canUploadAttachments])

  useLayoutEffect(() => {
    setBlockedDropNotice(null)
  }, [dropUploadAvailable, editorDraftKey])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      saveAbortRef.current?.dispose()
    }
  }, [])

  useEffect(() => {
    if (editLocked && (editing || draftsBySlug.size > 0 || newPageDraft !== null)) {
      resetUploadUi()
      setDraftsBySlug(new Map())
      setNewPageDraft(null)
      setCreatingNew(false)
    }
  }, [editLocked, editing, draftsBySlug, newPageDraft, resetUploadUi])

  const slashTriggerRef = useRef<{ readonly start: number; readonly end: number } | null>(null)

  useEffect(() => {
    slashTriggerRef.current = null
    setSlashMenuOpen(false)
    setSlashQuery('')
    setSlashActiveIdx(0)
    setPreviewBody(editBody)
  }, [editorDraftKey])

  useEffect(() => {
    if (!editing || editorViewMode === 'write') return
    if (editorViewMode === 'preview') {
      setPreviewBody(editBody)
      return
    }
    const timer = setTimeout(() => {
      setPreviewBody(editBody)
    }, SPLIT_PREVIEW_DEBOUNCE_MS)
    return () => clearTimeout(timer)
  }, [editing, editorViewMode, editBody])

  useEffect(() => {
    setSelectedSlug((prev) => {
      if (prev && (prev === props.entityId || displayedPages.some((page) => page.slug === prev))) return prev
      return displayedPages[0]?.slug ?? null
    })
  }, [displayedPages, props.entityId])

  const loadPickerPages = useCallback((reason: 'mount' | 'manual') => {
    if (reason === 'manual') void (props.onIndexRetry?.() ?? props.refreshIndex())
  }, [props.onIndexRetry, props.refreshIndex])

  // The address names a page: that page is selected, once for each address.
  useLayoutEffect(() => {
    if (props.entityId) {
      setCreatingNew(false)
      setSelectedSlug(props.entityId)
    }
  }, [props.entityId])

  useEffect(() => {
    if (!selectedSlug) return
    setOpenSlugs((prev) => (prev.includes(selectedSlug) ? prev : [...prev, selectedSlug]))
  }, [selectedSlug])

  const wikiTabItems = useMemo<readonly DocumentTabItem[]>(() => {
    const bySlug = new Map(displayedPages.map((p) => [p.slug, p]))
    const items: DocumentTabItem[] = openSlugs.map((slug) => {
      const found = bySlug.get(slug)
      const title = found?.title ?? slug
      const isDirty = draftsBySlug.has(slug)
      return {
        id: slug,
        kind: 'wiki' as const,
        title,
        dirty: isDirty,
        badge: found ? `r${found.revision}` : undefined,
      }
    })
    if (newPageDraft !== null) {
      items.push({
        id: NEW_WIKI_TAB_ID,
        kind: 'wiki',
        title: newPageDraft.title.trim() || newPageDraft.slug.trim() || '새 페이지',
        dirty: true,
        badge: 'NEW',
      })
    }
    return items
  }, [openSlugs, displayedPages, draftsBySlug, newPageDraft])

  const selectWikiTab = useCallback((id: string) => {
    if (id === NEW_WIKI_TAB_ID) {
      if (newPageDraftRef.current !== null) {
        setCreatingNew(true)
      }
      return
    }
    setCreatingNew(false)
    setSelectedSlug(id)
  }, [])

  const closeWikiTab = useCallback((slug: string) => {
    if (slug === NEW_WIKI_TAB_ID) {
      if (creatingNewRef.current) resetUploadUi()
      setNewPageDraft(null)
      setCreatingNew(false)
      setSaveFeedback(null)
      return
    }
    if (draftsBySlugRef.current.has(slug)) {
      if (!creatingNewRef.current && selectedSlugRef.current === slug) {
        resetUploadUi()
        setSaveFeedback(null)
      }
      setDraftsBySlug((prev) => {
        if (!prev.has(slug)) return prev
        const next = new Map(prev)
        next.delete(slug)
        return next
      })
    }
    setOpenSlugs((prev) => {
      const next = prev.filter((s) => s !== slug)
      if (selectedSlugRef.current === slug) {
        setSelectedSlug(next[next.length - 1] ?? null)
      }
      return next
    })
  }, [resetUploadUi])

  const applySlashCommand = useCallback((cmd: SlashCommandOption) => {
    const trigger = slashTriggerRef.current
    slashTriggerRef.current = null
    setSlashMenuOpen(false)
    setSlashQuery('')
    setSlashActiveIdx(0)
    if (trigger) {
      mediaComposer.replaceRange(trigger.start, trigger.end, cmd.snippet)
    } else {
      mediaComposer.insertSnippet(cmd.snippet)
    }
  }, [mediaComposer])

  useEffect(() => {
    if (!selectedSlug || creatingNew || !canReadMember) return
    resetUploadUi()
    setSaveFeedback(null)
  }, [selectedSlug, creatingNew, canReadMember, epoch, resetUploadUi])

  const refreshByHand = () => props.refreshIndex()

  const startEdit = (page: WikiPageData) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    const { summary, source } = page.frontmatter
    if (summary === null || source === null) {
      setSaveFeedback({ kind: 'err', message: '이 응답에는 summary 와 source 가 없어 편집할 수 없습니다.' })
      return
    }
    const draft = createDraftFromPage(page, summary, source)
    resetUploadUi()
    setSaveFeedback(null)
    setDraftsBySlug((prev) => {
      const next = new Map(prev)
      next.set(page.slug, draft)
      return next
    })
    setCreatingNew(false)
    setSelectedSlug(page.slug)
    setPreviewBody(draft.body)
  }

  const startNewPage = () => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    resetUploadUi()
    setSaveFeedback(null)
    if (newPageDraftRef.current === null) {
      const fresh = createEmptyNewPageDraft()
      setNewPageDraft(fresh)
      setPreviewBody('')
    } else {
      setPreviewBody(newPageDraftRef.current.body)
    }
    setCreatingNew(true)
  }

  const cancelActiveEdit = () => {
    resetUploadUi()
    setSaveFeedback(null)
    if (creatingNewRef.current) {
      setNewPageDraft(null)
      setCreatingNew(false)
      return
    }
    const slug = selectedSlugRef.current
    if (!slug) return
    setDraftsBySlug((prev) => {
      if (!prev.has(slug)) return prev
      const next = new Map(prev)
      next.delete(slug)
      return next
    })
  }

  const submitSave = async (overrideCas?: { sha256: string; revision: number }) => {
    if (!canManageWorkspaceContent(authSession.peek()) || savingRef.current) return
    const wasCreatingNew = creatingNewRef.current
    const draftSlugKey = wasCreatingNew ? null : selectedSlugRef.current
    const draft = wasCreatingNew
      ? newPageDraftRef.current
      : (draftSlugKey ? draftsBySlugRef.current.get(draftSlugKey) ?? null : null)
    if (!draft) return
    if (mediaComposer.uploading) {
      setSaveFeedback({ kind: 'err', message: '이미지 업로드가 끝난 뒤 저장할 수 있습니다.' })
      return
    }
    const targetSlug = draft.slug.trim()
    if (!targetSlug || !draft.title.trim()) {
      setSaveFeedback({ kind: 'err', message: 'Slug와 페이지 제목을 모두 입력하세요.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    saveAbortRef.current?.dispose()
    saveAbortRef.current = null
    savingRef.current = true
    setSaveFeedback(null)
    let saveCtrl: Disposable | null = null
    const useSha = overrideCas?.sha256 ?? draft.expectedSha
    const useRev = overrideCas?.revision ?? draft.expectedRev
    const input = {
      slug: targetSlug,
      title: draft.title.trim(),
      summary: draft.summary.trim(),
      source: wikiSourceInput(draft.source),
      tags: draft.tags.split(',').map((tag) => tag.trim()).filter(Boolean),
      body: draft.body,
      note: draft.note.trim() || 'dashboard edit',
      expectedSha256: wasCreatingNew && overrideCas === undefined ? null : useSha,
      expectedRevision: wasCreatingNew && overrideCas === undefined ? null : useRev,
    }

    try {
      const response = await new Promise<WikiTabSaveMutation$data>((resolve, reject) => {
        saveCtrl = commitSave({
          variables: { input },
          updater: (store) => {
            const result = store.getRootField('saveWikiPage')
            if (!result) return
            const typename = result.getValue('__typename')
            if (typename !== 'SaveWikiPageSuccess' && typename !== 'SaveWikiPageConflict') return
            const page = result.getLinkedRecord('page')
            const slug = page?.getValue('slug')
            if (!page || typeof slug !== 'string') return
            store.getRoot().setLinkedRecord(page, 'wikiPage', { slug })
          },
          onCompleted: resolve,
          onError: reject,
        })
        saveAbortRef.current = saveCtrl
      })
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      const result = response.saveWikiPage
      switch (result.__typename) {
        case 'SaveWikiPageConflict': {
          if (!result.currentPage) {
            setSaveFeedback({ kind: 'err', message: `저장 실패: ${result.message}` })
            return
          }
          const serverPage = wikiPageDetailData(
            readInlineData<WikiPageDetail_inline$key>(wikiPageDetailInlineFragment, result.currentPage),
          )
          const conflict: CasConflictState = {
            serverPage,
            localBody: draft.body,
            localTitle: draft.title,
            localSummary: draft.summary,
            message: result.message || '다른 작성자가 페이지를 먼저 수정했습니다.',
          }
          if (wasCreatingNew) {
            setNewPageDraft((prev) => (prev === draft ? { ...prev, casConflict: conflict } : prev))
          } else if (draftSlugKey) {
            setDraftsBySlug((prev) => {
              const current = prev.get(draftSlugKey)
              if (current !== draft) return prev
              const next = new Map(prev)
              next.set(draftSlugKey, { ...current, casConflict: conflict })
              return next
            })
          }
          return
        }
        case 'SaveWikiPageValidationFailure':
        case 'SaveWikiPageUnavailable':
          setSaveFeedback({ kind: 'err', message: `저장 실패: ${result.message}` })
          return
        case 'SaveWikiPageSuccess': {
          // The slug and revision come from the save itself. `savedPage` is
          // read after the write lock is released: another save may land in
          // between, and a failed read leaves it null.
          const savedSlug = result.slug
          const submittedDraftIsCurrent = wasCreatingNew
            ? newPageDraftRef.current === draft
            : (draftSlugKey !== null && draftsBySlugRef.current.get(draftSlugKey) === draft)
          const stillOnThisDraft = submittedDraftIsCurrent && (wasCreatingNew
            ? creatingNewRef.current
            : (!creatingNewRef.current && selectedSlugRef.current === draftSlugKey))
          if (stillOnThisDraft) {
            resetUploadUi()
            setSaveFeedback(null)
          }
          if (wasCreatingNew) {
            setNewPageDraft((prev) => (prev === draft ? null : prev))
            if (stillOnThisDraft) {
              setCreatingNew(false)
              setSelectedSlug(savedSlug)
            } else {
              setOpenSlugs((prev) => (prev.includes(savedSlug) ? prev : [...prev, savedSlug]))
            }
          } else if (draftSlugKey) {
            setDraftsBySlug((prev) => {
              if (prev.get(draftSlugKey) !== draft) return prev
              const next = new Map(prev)
              next.delete(draftSlugKey)
              return next
            })
            if (stillOnThisDraft) setSelectedSlug(savedSlug)
          }
          pushShellToast(
            `${savedSlug} (rev ${result.revision}) ${result.action === 'CREATED' ? '생성' : '저장'} 완료`,
            'success',
          )
          resourceCache.invalidateTopic('wiki')
          if (!result.savedPage) {
            const reread = await fetchRelayQuery<WikiPageDetailQuery>(wikiPageDetailQuery, { slug: savedSlug })
            // A toast, not the page notice: the user may have moved to another
            // page during the read, and a new page that fails to load shows
            // only its own error.
            if (!reread.ok && isEpochCurrent(startEpoch)) {
              pushShellToast(
                `${savedSlug} (rev ${result.revision}) 저장은 됐지만 페이지를 다시 읽지 못했습니다: ${reread.error.message}`,
                'error',
              )
            }
          }
          await props.refreshIndex()
          if (leftView === 'lint') {
            await fetchRelayQuery<WikiTabLintQuery>(wikiTabLintQuery, {})
          }
          return
        }
        default:
          setSaveFeedback({ kind: 'err', message: '저장 실패: 알 수 없는 Wiki 저장 응답입니다.' })
      }
    } catch (error) {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      const message = error instanceof Error ? error.message : String(error)
      setSaveFeedback({ kind: 'err', message: `저장 실패: ${message}` })
    } finally {
      if (saveAbortRef.current === saveCtrl) {
        saveAbortRef.current = null
        savingRef.current = false
      }
    }
  }

  submitSaveRef.current = () => submitSave()
  displayedPagesRef.current = displayedPages

  useLayoutEffect(() => {
    if (leftView !== 'pages') return
    const searchInput = filterBarRef.current?.querySelector<HTMLInputElement>('input[type="search"]')
    searchInput?.setAttribute('data-shortcut-search', 'true')
  }, [leftView])

  useEffect(() => {
    if (leftView !== 'pages' || searchActive || editing) return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null) return
      const items = displayedPagesRef.current
      if (items.length === 0) return
      const selectedIdx = items.findIndex((page) => page.slug === selectedSlugRef.current)
      const currentIdx = kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < items.length
        ? kbdCursorRef.current
        : selectedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const page = items[targetIdx]
        if (!page) return
        event.preventDefault()
        setKbdCursorIndex(targetIdx)
        selectWikiTab(page.slug)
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
      scrollVlistIndexIntoView(wikiMasterRef.current?.querySelector<HTMLElement>('.vlist'), nextIdx, items.length, 76, 480)
      wikiListRef.current?.focusIndex(nextIdx)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [leftView, searchActive, editing, selectWikiTab])

  useEffect(() => {
    if (!editing) return
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.isComposing || e.keyCode === 229) return
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 's') {
        e.preventDefault()
        if (!saving) void submitSaveRef.current()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [editing, saving])

  const conflictDiff = useMemo(() => {
    if (!casConflict) return []
    return computeMarkdownLineDiff(casConflict.serverPage.body_markdown, casConflict.localBody)
  }, [casConflict])

  const tags = wikiIndex?.tags ?? []
  const activeFilters = Number(Boolean(tagFilter)) + Number(Boolean(sourceFilter)) + Number(sort !== 'updated')
  const pageCount = wikiIndex?.pagesTotal ?? '—'

  // A phone's head row has room for the view picker and two icons.
  const mobile = isMobileViewport.value
  const createFace = createButtonFace(mobile, false, '새 페이지')
  // A new page has no row yet: on a phone its + carries the unsaved dot.
  const newPageWaits = mobile && newPageDraft !== null
  const masterPane = html`
    <div ref=${wikiMasterRef} className="kn-pane-col">
      <div className="kn-pane-head kn-wiki-head">
        <select className="ap-select" aria-label="Wiki 보기" value=${leftView}
          onChange=${(event: SyntheticEvent) => setLeftView((event.currentTarget as HTMLSelectElement).value as WikiLeftView)}>
          <option value="pages">Pages (${pageCount})</option>
          ${canReadDiagnostics && html`<option value="lint">Lint (${wikiIndex?.lint.totalFindings ?? '—'})</option>`}
          ${canReadDiagnostics && html`<option value="log">Log</option>`}
        </select>
        <div className="kn-actions">
          ${!editLocked && html`<button type="button" className=${createFace.className} aria-label=${newPageWaits ? `${createFace.ariaLabel} · 저장되지 않은 초안` : createFace.ariaLabel} data-unsaved=${newPageWaits ? 'true' : undefined} data-opens-detail onClick=${startNewPage}>${createFace.content}</button>`}
          <${RefreshButton} targetLabel="Wiki 목록" onRefresh=${refreshByHand} icon=${refreshIcon(mobile)} />
        </div>
      </div>

      ${leftView === 'pages' && html`
        <div ref=${filterBarRef} className="kn-filter-bar kn-wiki-filter-bar">
          <${WikiSearchResults}
            selectedSlug=${selectedSlug}
            onSelectPage=${selectWikiTab}
            onActiveChange=${setSearchActive}
          />

          <details className="kn-wiki-filters">
            <summary className="btn-ghost">필터${activeFilters > 0 ? ` (${activeFilters})` : ''}</summary>
            <div className="kn-toolbar">
              <select
                className="ap-select"
                value=${sourceFilter}
                onChange=${(e: SyntheticEvent) => props.onFiltersChange({ ...props.filters, source: (e.target as HTMLSelectElement).value })}
                aria-label="출처 필터"
              >
                <option value="">전체 출처</option>
                ${WIKI_SOURCES.map((s) => html`<option key=${s} value=${s}>${s}</option>`)}
              </select>
              <select
                className="ap-select"
                value=${sort}
                onChange=${(e: SyntheticEvent) => props.onFiltersChange({ ...props.filters, sort: (e.target as HTMLSelectElement).value as WikiPageFilters['sort'] })}
                aria-label="페이지 정렬"
              >
                <option value="updated">최근 수정순</option>
                <option value="title">제목순</option>
                <option value="rank">연결 순위순</option>
              </select>
              ${(tags.length > 0 || tagFilter) && html`
                <select className="ap-select" aria-label="태그 필터" data-testid="wiki-tag-filter" value=${tagFilter}
                  onChange=${(event: SyntheticEvent) => props.onFiltersChange({ ...props.filters, tag: (event.currentTarget as HTMLSelectElement).value })}>
                  <option value="">전체 태그 (${tags.length})</option>
                  ${tagFilter && !tags.some(t => t.tag === tagFilter) && html`<option value=${tagFilter}>#${tagFilter}</option>`}
                  ${tags.map(t => html`<option key=${t.tag} value=${t.tag}>#${t.tag} (${t.count})</option>`)}
                </select>
              `}
            </div>
          </details>
        </div>

        ${loadError && html`
          <div className="kn-notice kn-notice--err kn-inset" role="alert">
            ${loadError}
            ${props.indexError && html`
              <button type="button" className="btn-ghost" data-testid="wiki-index-retry" onClick=${() => { void (props.onIndexRetry?.() ?? props.refreshIndex()) }}>
                다시 시도
              </button>
            `}
          </div>
        `}

        ${searchActive
          ? null
          : loading && !wikiIndex
            ? html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 인덱스 불러오는 중…</span></div>`
            : loadError && !wikiIndex
              ? null
              : html`
                  <${VirtualList}
                    navRef=${wikiListRef}
                    selectedKey=${selectedSlug}
                    scrollParent=${isPhoneOnItsSide.value}
                    items=${displayedPages}
                    estimateSize=${76}
                    height="100%"
                    ariaLabel="Wiki 페이지 목록"
                    keyboardNavigation=${true}
                    getItemKey=${(p: WikiPageListNode) => p.slug}
                    empty=${html`<div className="kn-detail-pad"><span className="dtable-absent">등록된 Wiki 페이지가 없습니다.</span></div>`}
                    renderItem=${(p: WikiPageListNode, index: number) => html`
                      <button
                        type="button"
                        className="kn-row-btn"
                        data-selected=${!creatingNew && selectedSlug === p.slug ? 'true' : 'false'}
                        data-kbd-cursor=${index === kbdCursorIndex ? 'true' : undefined}
                        onFocus=${(e: ReactFocusEvent<HTMLButtonElement>) => {
                          if (e.relatedTarget instanceof HTMLElement && e.currentTarget.closest('.vlist')?.contains(e.relatedTarget)) {
                            setKbdCursorIndex(index)
                          }
                        }}
                        onClick=${() => {
                          setKbdCursorIndex(index)
                          selectWikiTab(p.slug)
                        }}
                      >
                        <div className="kn-row-top">
                          <span className="kn-row-title">${mobile && draftsBySlug.has(p.slug) && html`<${UnsavedRowMark} testId=${`row-dirty-${p.slug}`} />`}${p.title}</span>
                          ${p.source !== null && html`<span className="kn-badge">${mapWikiSource(p.source)}</span>`}
                        </div>
                        <div className="kn-row-meta">
                          <span className="mono">${p.slug}</span>
                          <span className="tnum">rev ${p.revision}</span>
                          ${p.backlinkCount !== null && html`<span className="tnum">← ${p.backlinkCount}</span>`}
                          ${p.updated !== null && html`<span>${formatRelativeTime(p.updated)}</span>`}
                        </div>
                      </button>
                    `}
                  />
                ${hasNext && html`
                  <button type="button" className="btn-ghost kn-load-more" disabled=${isLoadingNext} onClick=${loadNextPage}>
                    ${isLoadingNext ? '다음 페이지 불러오는 중…' : '다음 페이지'}
                  </button>
                `}
              `}
      `}

      ${leftView === 'lint' && html`
        <${WikiLintPanel} onSelectPage=${selectWikiTab} />
      `}

      ${leftView === 'log' && html`
        <${WikiLogPanel} onSelectPage=${selectWikiTab} />
      `}
    </div>
  `

  const detailPane = editing && !editLocked
    ? html`
        <div className="kn-detail-pad">
          <div className="kn-section-head">
            <div>
              <h2 className="kn-heading-tight">
                ${creatingNew ? '새 Wiki 페이지 작성' : `편집: ${editSlug}`}
              </h2>
              ${!creatingNew && expectedSha && html`
                <div className="mono kn-sub-id">
                  CAS Lock: rev ${expectedRev ?? '없음'} · sha256 ${expectedSha.slice(0, 12)}…
                </div>
              `}
            </div>
            <div className="kn-actions">
              <button
                type="button"
                className="btn-primary"
                disabled=${saving || mediaComposer.uploading}
                onClick=${() => void submitSave()}
              >
                ${saving ? '저장 중…' : mediaComposer.uploading ? '업로드 완료 대기…' : 'CAS 저장'}
              </button>
              <button
                type="button"
                className="btn-ghost"
                data-opens-master=${creatingNew ? true : undefined}
                onClick=${cancelActiveEdit}
              >
                취소
              </button>
            </div>
          </div>

          ${saveFeedback && html`
            <div className="kn-notice kn-notice--err" role="alert">${saveFeedback.message}</div>
          `}

          ${casConflict && html`
            <section className="kn-section kn-conflict-box" role="alert" aria-label="409 CAS 충돌 복구">
              <div className="kn-section-head">
                <strong className="kn-conflict-title">409 conflict_cas — 동시 편집 충돌 감지</strong>
                <span className="mono kn-sub-id">
                  서버 최신 rev ${casConflict.serverPage.frontmatter.revision} · ${casConflict.serverPage.sha256.slice(0, 10)}…
                </span>
              </div>
              <div className="kn-body-sm">${casConflict.message}</div>
              <div className="kn-sub-id">
                Diff (- 서버 최신본 / + 내 로컬 초안):
              </div>
              <pre className="kn-diff-box">${conflictDiff.map((chunk, idx) => html`
                <span
                  key=${idx}
                  className=${chunk.kind === 'added' ? 'kn-diff-added' : chunk.kind === 'removed' ? 'kn-diff-removed' : 'kn-diff-equal'}
                >${chunk.kind === 'added' ? '+ ' : chunk.kind === 'removed' ? '- ' : '  '}${chunk.text}</span>
              `)}</pre>
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    startEdit(casConflict.serverPage)
                    pushShellToast('서버 최신 리비전으로 에디터를 다시 불러왔습니다.', 'info')
                  }}
                >
                  서버 최신본으로 다시 불러오기 (Reload)
                </button>
                <button
                  type="button"
                  className="kn-btn-warn"
                  disabled=${saving || mediaComposer.uploading}
                  onClick=${() => {
                    void submitSave({
                      sha256: casConflict.serverPage.sha256,
                      revision: casConflict.serverPage.frontmatter.revision,
                    })
                  }}
                >
                  최신 리비전 기준으로 내 수정본 저장 (Rebase & Retry)
                </button>
              </div>
            </section>
          `}

          <div className="kn-grid-auto">
            <div className="kn-field">
              <label htmlFor="wiki-slug" className="kn-field-label">Slug</label>
              <input
                id="wiki-slug"
                className="kn-input mono"
                disabled=${!creatingNew}
                value=${editSlug}
                onInput=${(e: SyntheticEvent) => updateActiveDraft({ slug: (e.target as HTMLInputElement).value })}
                placeholder="예: architecture-notes"
              />
            </div>
            <div className="kn-field">
              <label htmlFor="wiki-title" className="kn-field-label">제목</label>
              <input
                id="wiki-title"
                className="kn-input"
                value=${editTitle}
                onInput=${(e: SyntheticEvent) => updateActiveDraft({ title: (e.target as HTMLInputElement).value })}
              />
            </div>
            <div className="kn-field">
              <label htmlFor="wiki-source" className="kn-field-label">출처 (source)</label>
              <select
                id="wiki-source"
                className="kn-select"
                value=${editSource}
                onChange=${(e: SyntheticEvent) => updateActiveDraft({ source: (e.target as HTMLSelectElement).value as WikiSource })}
              >
                ${WIKI_SOURCES.map((s) => html`<option key=${s} value=${s}>${s}</option>`)}
              </select>
            </div>
          </div>

          <input
            type="text"
            className="kn-input"
            placeholder="요약 (summary)"
            value=${editSummary}
            onInput=${(e: SyntheticEvent) => updateActiveDraft({ summary: (e.target as HTMLInputElement).value })}
            aria-label="페이지 요약"
          />
          <div className="kn-grid-2">
            <input
              type="text"
              className="kn-input"
              placeholder="태그 (쉼표 구분)"
              value=${editTags}
              onInput=${(e: SyntheticEvent) => updateActiveDraft({ tags: (e.target as HTMLInputElement).value })}
              aria-label="태그"
            />
            <input
              type="text"
              className="kn-input"
              placeholder="변경 메모 (commit note)"
              value=${editNote}
              onInput=${(e: SyntheticEvent) => updateActiveDraft({ note: (e.target as HTMLInputElement).value })}
              aria-label="변경 메모"
            />
          </div>

          <div className="kn-editor-toolbar" data-testid="wiki-editor-toolbar">
            <div className="kn-chips" ...${editorTabs.list} aria-label="편집기 보기 모드">
              <button
                type="button"
                ...${editorTabs.tab('write')}
                className="btn-ghost btn-sm"
                data-testid="wiki-editor-mode-write"
                onClick=${() => setEditorViewMode('write')}
              >
                편집
              </button>
              <button
                type="button"
                ...${editorTabs.tab('split')}
                className="btn-ghost btn-sm"
                data-testid="wiki-editor-mode-split"
                onClick=${() => {
                  setPreviewBody(editBody)
                  setEditorViewMode('split')
                }}
              >
                분할
              </button>
              <button
                type="button"
                ...${editorTabs.tab('preview')}
                className="btn-ghost btn-sm"
                data-testid="wiki-editor-mode-preview"
                onClick=${() => {
                  setPreviewBody(editBody)
                  setEditorViewMode('preview')
                }}
              >
                미리보기
              </button>
            </div>
            <div className="kn-editor-toolbar-group">
              ${canUploadAttachments && html`
                <input
                  ref=${mediaComposer.fileInputRef}
                  type="file"
                  accept=${WORKSPACE_MEDIA_ACCEPT}
                  multiple
                  className="kn-editor-file-input"
                  tabIndex=${-1}
                  aria-hidden="true"
                  data-testid="wiki-editor-file-input"
                  onChange=${mediaComposer.handleFileInputChange}
                />
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  data-testid="wiki-editor-upload-btn"
                  disabled=${saving || mediaComposer.uploading}
                  onClick=${mediaComposer.openFilePicker}
                >
                  ${mediaComposer.uploading ? '업로드 중…' : '이미지 첨부'}
                </button>
              `}
              <${WikiEmbedPicker}
                wikiPages=${embedPagesOf(props.indexData, loadError)}
                onLoadWikiPages=${loadPickerPages}
                currentSlug=${creatingNew ? null : editSlug}
                disabled=${saving}
                onInsertEmbed=${mediaComposer.insertSnippet}
              />
            </div>
          </div>

          <${EditorFormatBar}
            disabled=${saving}
            onInsertSnippet=${mediaComposer.insertSnippet}
            onToggleSlashMenu=${() => {
              slashTriggerRef.current = null
              setSlashQuery('')
              setSlashActiveIdx(0)
              setSlashMenuOpen((prev) => !prev)
            }}
          />

          ${canUploadAttachments && html`
            <${UploadQueuePanel}
              items=${mediaComposer.uploadQueue}
              uploading=${mediaComposer.uploading}
              onCancel=${mediaComposer.cancelUpload}
              onRetryFailed=${() => void mediaComposer.retryFailedUploads()}
              onClear=${mediaComposer.clearUploadQueue}
            />
          `}

          ${canUploadAttachments && mediaComposer.uploadProgress && html`
            <div className="kn-notice kn-notice--info kn-section-head" role="status" aria-live="polite" data-testid="wiki-editor-upload-status">
              <span>이미지 업로드 중… (${mediaComposer.uploadProgress.current}/${mediaComposer.uploadProgress.total})</span>
              <button
                type="button"
                className="btn-ghost kn-btn-compact"
                onClick=${mediaComposer.cancelUpload}
              >
                업로드 취소
              </button>
            </div>
          `}

          ${canUploadAttachments && mediaComposer.uploadError && html`
            <div className="kn-notice kn-notice--err" role="alert" data-testid="wiki-editor-upload-error">
              ${mediaComposer.uploadError}
            </div>
          `}

          ${!dropUploadAvailable && blockedDropNotice && html`
            <div className="kn-notice kn-notice--info" role="status" aria-live="polite" data-testid="wiki-editor-upload-blocked-notice">
              ${blockedDropNotice}
            </div>
          `}

          <div
            className=${editorViewMode === 'split' ? 'kn-editor-workspace kn-editor-workspace--split' : 'kn-editor-workspace'}
            ...${editorTabs.panel}
            data-testid="wiki-editor-workspace"
            data-view-mode=${editorViewMode}
            onDragOver=${!dropUploadAvailable ? handleBlockedDragOver : undefined}
            onDrop=${!dropUploadAvailable ? handleBlockedDrop : undefined}
          >
            ${editorViewMode !== 'preview' && html`
              <div
                className="kn-editor-dropzone"
                data-testid="wiki-editor-dropzone"
                data-drag-active=${canUploadAttachments && mediaComposer.dragActive ? 'true' : 'false'}
                onDragEnter=${canUploadAttachments ? mediaComposer.handleDragEnter : undefined}
                onDragOver=${canUploadAttachments ? mediaComposer.handleDragOver : undefined}
                onDragLeave=${canUploadAttachments ? mediaComposer.handleDragLeave : undefined}
                onDrop=${canUploadAttachments ? mediaComposer.handleDrop : undefined}
              >
                <textarea
                  ref=${mediaComposer.textareaRef}
                  className="kn-textarea kn-textarea--editor"
                  value=${editBody}
                  onInput=${(e: SyntheticEvent) => {
                    const target = e.target as HTMLTextAreaElement
                    mediaComposer.syncSelection()
                    updateActiveDraft({ body: target.value })
                    const pos = target.selectionStart ?? target.value.length
                    const before = target.value.slice(0, pos)
                    const slashMatch = /(?:^|\s)(\/[a-z0-9-]*)$/i.exec(before)
                    if (slashMatch) {
                      const token = slashMatch[1]!
                      slashTriggerRef.current = { start: pos - token.length, end: pos }
                      setSlashMenuOpen(true)
                      setSlashQuery(token.slice(1))
                      setSlashActiveIdx(0)
                    } else if (slashMenuOpen) {
                      slashTriggerRef.current = null
                      setSlashMenuOpen(false)
                      setSlashQuery('')
                    }
                  }}
                  onPaste=${canUploadAttachments ? mediaComposer.handlePaste : undefined}
                  onSelect=${mediaComposer.syncSelection}
                  onKeyUp=${mediaComposer.syncSelection}
                  onClick=${mediaComposer.syncSelection}
                  onKeyDown=${(e: ReactKeyboardEvent) => {
                    if (isImeComposing(e)) return
                    if (slashMenuOpen) {
                      const matches = filterSlashCommands(slashQuery)
                      if (e.key === 'Escape') {
                        e.preventDefault()
                        slashTriggerRef.current = null
                        setSlashMenuOpen(false)
                        setSlashQuery('')
                        return
                      }
                      if (e.key === 'ArrowDown' && matches.length > 0) {
                        e.preventDefault()
                        setSlashActiveIdx((prev) => (prev + 1) % matches.length)
                        return
                      }
                      if (e.key === 'ArrowUp' && matches.length > 0) {
                        e.preventDefault()
                        setSlashActiveIdx((prev) => (prev - 1 + matches.length) % matches.length)
                        return
                      }
                      if (e.key === 'Enter' && matches[slashActiveIdx]) {
                        e.preventDefault()
                        applySlashCommand(matches[slashActiveIdx]!)
                        return
                      }
                    }
                    if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !saving) {
                      e.preventDefault()
                      void submitSave()
                    }
                  }}
                  aria-label="Markdown 본문 편집기"
                />
                ${slashMenuOpen && html`
                  <${SlashCommandMenu}
                    query=${slashQuery}
                    activeIndex=${slashActiveIdx}
                    onSelect=${applySlashCommand}
                    onClose=${() => {
                      slashTriggerRef.current = null
                      setSlashMenuOpen(false)
                      setSlashQuery('')
                    }}
                  />
                `}
                ${mediaComposer.dragActive && html`
                  <div className="kn-editor-drop-overlay" data-testid="wiki-editor-drop-overlay">
                    이미지를 놓아 업로드 (PNG, JPEG, GIF, WebP)
                  </div>
                `}
              </div>
            `}
            ${editorViewMode !== 'write' && html`
              <article
                className="kn-md-panel kn-editor-preview-pane"
                data-testid="wiki-editor-live-preview"
                aria-label="Markdown 실시간 미리보기"
              >
                <div className="kn-editor-preview-head">
                  <span>실시간 미리보기</span>
                  <span className="mono">${editBody.length}자</span>
                </div>
                ${previewBody.trim()
                  ? html`<${MarkdownContent} text=${previewBody} document />`
                  : html`<span className="dtable-absent">미리볼 본문을 입력하세요.</span>`}
              </article>
            `}
          </div>

          <div className="kn-editor-hint">
            이미지를 붙여넣거나 드래그해 업로드할 수 있습니다 (PNG, JPEG, GIF, WebP). ⌘/Ctrl+S 또는 ⌘/Ctrl+Enter로 저장합니다.
          </div>
        </div>
      `
    : selectedSlug
      ? html`
          <${WikiPageDetail}
            key=${selectedSlug}
            slug=${selectedSlug}
            linked=${props.entityId === selectedSlug}
            pages=${displayedPages}
            canEdit=${!editLocked}
            saveError=${saveFeedback?.message ?? null}
            onEdit=${startEdit}
            onInspect=${props.onInspect}
            onSelectPage=${selectWikiTab}
          />
        `
      : null

  const detailWithTabs = detailPane
    ? html`
        <div className="kn-detail-with-tabs">
          ${!mobile && html`<${DocumentTabs}
            tabs=${wikiTabItems}
            activeId=${creatingNew ? NEW_WIKI_TAB_ID : selectedSlug}
            ariaLabel="열린 Wiki 문서 탭"
            onSelect=${selectWikiTab}
            onClose=${closeWikiTab}
            onReorder=${(fromIdx: number, toIdx: number) => {
              if (fromIdx < openSlugs.length && toIdx < openSlugs.length) {
                setOpenSlugs((prev) => reorderDocumentTabs(prev, fromIdx, toIdx))
              }
            }}
          />`}
          ${detailPane}
        </div>
      `
    : null

  return html`
    <${MasterDetail}
      splitId="knowledge-wiki"
      master=${masterPane}
      detail=${detailWithTabs}
      hasSelection=${editing || selectedSlug !== null}
      selectionKey=${creatingNew ? NEW_WIKI_TAB_ID : selectedSlug}
      linkedKey=${props.entityId ?? null}
      masterLabel="Wiki 인덱스"
      detailLabel="Wiki 본문"
      emptyDetail=${html`<div className="kn-detail-pad"><span className="dtable-absent">${editLocked ? 'Wiki 페이지를 선택하세요.' : 'Wiki 페이지를 선택하거나 "+ 새 페이지"를 눌러 문서를 작성하세요.'}</span></div>`}
    />
  `
}


function WikiIndexErrorFallback(props: {
  readonly message: string
  readonly onRetry: () => void
}) {
  return html`
    <div className="kn-pane-col">
      <div className="kn-pane-head kn-wiki-head">
        <strong>Wiki 인덱스</strong>
        <button type="button" className="btn-ghost" data-testid="wiki-index-retry" onClick=${props.onRetry}>다시 시도</button>
      </div>
      <${WikiSearchResults} selectedSlug=${null} onSelectPage=${() => undefined} />
      <div className="kn-notice kn-notice--err" role="alert">Wiki 인덱스 조회 실패: ${props.message}</div>
    </div>
  `
}

function WikiTabLoader(props: WorkspaceViewProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canReadMember = canAccessMemberWorkspace(session)
  const [filters, setFilters] = useState<WikiPageFilters>(DEFAULT_WIKI_PAGE_FILTERS)
  const variables = useMemo(() => wikiPageQueryVariables(filters), [filters])
  const variablesRef = useRef(variables)
  variablesRef.current = variables
  const [queryRef, loadQuery] = useQueryLoader<WikiTabIndexQuery>(wikiTabIndexQuery)
  const [refreshing, setRefreshing] = useState(false)
  const [refreshError, setRefreshError] = useState<string | null>(null)
  const [retryVersion, setRetryVersion] = useState(0)
  const mountedRef = useRef(true)
  const inFlightRef = useRef<Promise<boolean> | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const refreshIndex = useCallback((): Promise<boolean> => {
    if (inFlightRef.current) return inFlightRef.current
    const startEpoch = currentSessionEpoch()
    const requestVariables = variablesRef.current
    setRefreshing(true)
    setRefreshError(null)
    const flight = (async () => {
      const result = await fetchRelayQuery<WikiTabIndexQuery>(
        wikiTabIndexQuery,
        requestVariables,
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return false
      setRefreshing(false)
      if (!result.ok) {
        setRefreshError(result.error.message)
        return false
      }
      if (variablesRef.current === requestVariables) {
        loadQuery(requestVariables, { fetchPolicy: 'store-only' })
      }
      markViewSynced()
      return true
    })()
    inFlightRef.current = flight
    void flight.finally(() => {
      if (inFlightRef.current === flight) inFlightRef.current = null
    })
    return flight
  }, [loadQuery])

  useEffect(() => {
    if (!canReadMember) return
    setRefreshError(null)
    loadQuery(variablesRef.current, { fetchPolicy: 'store-or-network' })
  }, [canReadMember, epoch, loadQuery])

  useEffect(() => {
    if (!canReadMember) return
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('wiki') || topics.includes('wiki_updated')) void refreshIndex()
    })
    const unsubscribeResync = subscribeObserverResync(() => {
      void refreshIndex()
    })
    return () => {
      unsubscribeFrames()
      unsubscribeResync()
    }
  }, [canReadMember, epoch, refreshIndex])

  if (!canReadMember) {
    return html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 목록을 읽을 권한이 없습니다.</span></div>`
  }

  return html`
    <${ErrorBoundary}
      key=${`${epoch}:${retryVersion}`}
      label="Wiki 인덱스"
      fallback=${(error: Error, reset: () => void) => html`
        <${WikiIndexErrorFallback}
          message=${error.message}
          onRetry=${() => {
            void refreshIndex().then((succeeded) => {
              if (succeeded) {
                setRetryVersion((value) => value + 1)
                reset()
              }
            })
          }}
        />
      `}
    >
      <${Suspense} fallback=${wikiIndexLoading(props)}>
        ${queryRef
          ? html`
              <${WikiTabContent}
                ...${props}
                queryRef=${queryRef}
                filters=${filters}
                onFiltersChange=${setFilters}
                refreshIndex=${refreshIndex}
                refreshing=${refreshing}
                refreshError=${refreshError}
              />
            `
          : wikiIndexLoading(props)}
      <//>
    <//>
  `
}

function wikiIndexLoading(props: WorkspaceViewProps) {
  return html`
    <${MasterDetail}
      splitId="knowledge-wiki"
      master=${html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 인덱스 불러오는 중…</span></div>`}
      detail=${html`<div className="kn-detail-pad"><span className="dtable-absent">Wiki 페이지 불러오는 중…</span></div>`}
      hasSelection=${props.entityId != null}
      selectionKey=${props.entityId ?? null}
      linkedKey=${props.entityId ?? null}
      masterLabel="Wiki 인덱스"
      detailLabel="Wiki 본문"
      emptyDetail=${null}
    />
  `
}

export function WikiTab(props: WorkspaceViewProps) {
  return html`
    <${RelayEnvironmentProvider} environment=${getRelayEnvironment()}>
      <${WikiTabLoader} ...${props} />
    <//>
  `
}
