/**
 * `3 Knowledge > Artifacts` Tab (`artifacts-tab.ts`)
 *
 * - `MasterDetail` + `VirtualList`: Published HTML / Markdown artifact list (`Query.publishedArtifacts`).
 * - Multi-document `DocumentTabs` bar with dirty indicator dot & tab reorder/close guard. A phone
 *   has no bar: it opens one artifact from the list, and the list marks one with unsaved edits.
 * - Artifact Check (`✓ 확인됨` / `확인`) badge & toggle wired to `published-artifact-checks.ts`.
 * - Collaborative block-based Markdown editing (`ArtifactDraftEditor`) for Markdown artifacts.
 * - Safe sandboxed HTML iframe preview (`sandbox=""`) with authenticated `/api/v1/media/<sha256>`
 *   data-URI hydration for read-only HTML artifacts.
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import './wiki-editor.css'
import { copyToClipboard } from '../../components/common/copyable-code'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import {
  importDocumentToArtifactDraft,
  type DraftFullView,
  type PublishedArtifactSummary,
} from '../../api/artifact-drafts'
import {
  DOCUMENT_FORMAT_EXTENSIONS,
  DOCUMENT_RENDERER_MISSING_MESSAGE,
  DOCUMENT_RENDERER_SETUP_COMMAND,
  uploadAttachment,
} from '../../api/attachments'
import {
  fetchArtifactChecks,
  resolveArtifactCheck,
  setArtifactCheck,
  type ArtifactCheckList,
  type ArtifactCheckState,
} from '../../api/published-artifact-checks'
import {
  fetchPublishedArtifactGql,
  mapPublishedArtifactFormat,
  type PublishedArtifact,
} from '../../api/published-artifacts'
import {
  authSession,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { markViewSnapshot } from '../../core/observer'
import {
  prepareArtifactHtmlPreview,
  prepareArtifactHtmlPreviewWithMeta,
  readArtifactFoundationTheme,
  readDashboardStyleNonce,
} from '../../lib/artifact-html-foundation'
import { formatRelativeTime } from '../../lib/format-time'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { scrollVlistIndexIntoView } from '../../lib/vlist-scroll'
import { containsWorkspaceMediaRef } from '../../lib/keeper-media'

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
import {
  hydrateSandboxedHtmlMedia,
  SANDBOX_HTML_MAX_MEDIA_ITEMS,
  type SandboxedHtmlMediaHydrationResult,
} from '../../lib/workspace-media-cache'
import { KeeperBadge } from '../../components/keeper-badge'
import { LinkedItemAbsent, MasterDetail } from '../../components/primitives/master-detail'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast } from '../../shell/shell-state'
import { refreshIcon } from '../../components/common/list-head-buttons'
import { ArtifactShareControl } from './artifact-share'
import { DocumentTabs, UnsavedRowMark, reorderDocumentTabs, type DocumentTabItem } from './document-tabs'
import { ArtifactDraftEditor, type DraftDirtyBlockMap } from './unified-doc-editor'
import {
  asNonEmptyString,
  asSafeInt,
  asString,
  formatBytes,
  type ArtifactDocumentData,
  type ArtifactRevisionRef,
  type ArtifactShareState,
  type PublishedArtifactItem,
  type WorkspaceViewProps,
} from './types'
import { ROUTE, entityPath } from '../../routes/paths'

import { readPublishedArtifactsList, type ArtifactListBundle } from './artifact-observations'

function toPublishedArtifactWire(item: PublishedArtifactItem): PublishedArtifact {
  return {
    id: item.id,
    revision: item.revision,
    title: item.title,
    summary: item.summary,
    format: item.format,
    author: item.author,
    created_at: item.createdAt,
    task_id: item.taskId,
    goal_id: item.goalId,
    url: `/dashboard/#/knowledge/artifacts/${item.id}`,
    body: { _blob: { sha256: item.sha256 } },
  }
}

type HtmlHydrationState =
  | { readonly key: string; readonly kind: 'ready'; readonly result: SandboxedHtmlMediaHydrationResult }
  | { readonly key: string; readonly kind: 'error'; readonly message: string }

/** The strip's dot and a phone's row mark both read this. */
function hasUnsavedBlocks(dirtyBlocks: Readonly<Record<string, DraftDirtyBlockMap>>, id: string): boolean {
  return Object.keys(dirtyBlocks[id] ?? {}).length > 0
}

function dirtyBlockMapsEqual(a: DraftDirtyBlockMap | undefined, b: DraftDirtyBlockMap): boolean {
  const aKeys = a ? Object.keys(a) : []
  const bKeys = Object.keys(b)
  if (aKeys.length !== bKeys.length) return false
  for (const k of bKeys) {
    const av = a?.[k]
    const bv = b[k]!
    if (!av || av.text !== bv.text || av.baseRev !== bv.baseRev) return false
  }
  return true
}

const IMPORTABLE_DOCUMENT_ACCEPT = Object.values(DOCUMENT_FORMAT_EXTENSIONS).join(',')

type ImportDraftNotice =
  | null
  | { readonly kind: 'image_missing'; readonly message: string; readonly setupCommand: string }
  | { readonly kind: 'error'; readonly message: string }

function toPublishedArtifactItemFromImport(artifact: PublishedArtifactSummary): PublishedArtifactItem {
  return {
    id: artifact.id,
    revision: artifact.revision,
    title: artifact.title,
    summary: artifact.summary,
    format: artifact.format,
    author: artifact.author,
    createdAt: artifact.created_at,
    sha256: artifact.sha256,
    bytes: artifact.bytes,
    taskId: artifact.task_id,
    goalId: artifact.goal_id,
  }
}

/** The newest revision this page has read, or `null` when it holds no body hash for it. */
function latestShownRevision(doc: ArtifactDocumentData): ArtifactRevisionRef | null {
  const latest = doc.revisions.reduce<ArtifactRevisionRef>(
    (found, item) => (item.revision > found.revision ? item : found),
    doc.artifact,
  )
  return latest.sha256 ? { revision: latest.revision, sha256: latest.sha256 } : null
}

export function ArtifactsTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const routeQuery = props.route.query
  // `#/knowledge/artifacts/<id>?revision=<n>` names one revision. The server decides whether the value
  // is one: a value it refuses shows its error, never the latest revision in its place.
  const linkedRev = props.entityId ? routeQuery.revision ?? null : null
  const canListArtifacts = canAccessMemberWorkspace(session)
  const canManageArtifacts = canManageWorkspaceContent(session)
  const canImportDraft = canManageArtifacts
  const [bundle, setBundle] = useState<ArtifactListBundle>({ artifacts: [], diagnostics: [] })
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [formatFilter, setFormatFilter] = useState<'all' | 'html' | 'markdown'>('all')
  const [query, setQuery] = useState('')

  const [selectedId, setSelectedId] = useState<string | null>(props.entityId ?? null)
  const [selectedRevision, setSelectedRevision] = useState<string | null>(linkedRev)
  const [kbdCursorIndex, setKbdCursorIndex] = useState<number | null>(null)
  const kbdCursorRef = useRef<number | null>(null)
  kbdCursorRef.current = kbdCursorIndex
  const selectedIdRef = useRef<string | null>(selectedId)
  selectedIdRef.current = selectedId
  const filteredRef = useRef<readonly PublishedArtifactItem[]>([])
  const artifactsMasterRef = useRef<HTMLDivElement>(null)
  const artifactsListRef = useRef<VirtualListHandle | null>(null)
  useShortcutSearchTarget(artifactsMasterRef)
  const [openTabIds, setOpenTabIds] = useState<readonly string[]>(() => (props.entityId ? [props.entityId] : []))
  const [editingDraftIds, setEditingDraftIds] = useState<Readonly<Record<string, boolean>>>({})
  const [importedDraftsById, setImportedDraftsById] = useState<Readonly<Record<string, DraftFullView>>>({})
  const [dirtyBlocksByArtifactId, setDirtyBlocksByArtifactId] = useState<
    Readonly<Record<string, DraftDirtyBlockMap>>
  >({})

  const [showImportPanel, setShowImportPanel] = useState(false)
  const [importAttachmentId, setImportAttachmentId] = useState('')
  const [importTitle, setImportTitle] = useState('')
  const [importingDoc, setImportingDoc] = useState(false)
  const [importNotice, setImportNotice] = useState<ImportDraftNotice>(null)
  const importFileInputRef = useRef<HTMLInputElement | null>(null)
  const autoOpenedDraftKeyRef = useRef<string | null>(null)

  const [checksList, setChecksList] = useState<ArtifactCheckList | null>(null)
  const [togglingCheckId, setTogglingCheckId] = useState<string | null>(null)

  const [doc, setDoc] = useState<ArtifactDocumentData | null>(null)
  const [docError, setDocError] = useState<string | null>(null)
  const [htmlHydration, setHtmlHydration] = useState<HtmlHydrationState | null>(null)
  const [themeRevision, setThemeRevision] = useState(0)

  useEffect(() => {
    if (typeof document === 'undefined' || typeof MutationObserver === 'undefined') return undefined
    const root = document.documentElement
    const observer = new MutationObserver(() => {
      setThemeRevision((rev) => rev + 1)
    })
    observer.observe(root, {
      attributes: true,
      attributeFilter: ['data-theme', 'data-theme-preset', 'data-contrast', 'data-accent', 'style'],
    })
    return () => {
      observer.disconnect()
    }
  }, [])

  const foundationTheme = useMemo(() => {
    void themeRevision
    return readArtifactFoundationTheme()
  }, [themeRevision])
  // A selected artifact with no document and no error is one being read: from
  // the first render, before the effect that reads it has run.
  const docLoading = canListArtifacts && selectedId !== null && doc === null && docError === null
  // The artifact a link names, once a list was read without it.
  const linkedArtifactAbsent = !loading && loadError === null && selectedId !== null
    && selectedId === (props.entityId ?? null) && !bundle.artifacts.some((a) => a.id === selectedId)
  const docAbortRef = useRef<AbortController | null>(null)
  const checksAbortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      docAbortRef.current?.abort()
      checksAbortRef.current?.abort()
    }
  }, [])

  const openArtifactTab = useCallback((id: string) => {
    setSelectedId(id)
    setSelectedRevision(null)
    setOpenTabIds((prev) => (prev.includes(id) ? prev : [...prev, id]))
  }, [])

  // The address names an artifact: that one is selected, once for each address.
  useLayoutEffect(() => {
    if (props.entityId) {
      setSelectedId(props.entityId)
      setOpenTabIds((prev) => (prev.includes(props.entityId!) ? prev : [...prev, props.entityId!]))
    }
  }, [props.entityId])

  useEffect(() => {
    setSelectedRevision(linkedRev)
  }, [props.entityId, linkedRev])

  useEffect(() => {
    if (!canManageArtifacts) {
      checksAbortRef.current?.abort()
      setChecksList(null)
      setEditingDraftIds((prev) => (Object.keys(prev).length === 0 ? prev : {}))
      setImportedDraftsById((prev) => (Object.keys(prev).length === 0 ? prev : {}))
      setShowImportPanel(false)
    }
  }, [canManageArtifacts])

  useEffect(() => {
    setImportedDraftsById((prev) => (Object.keys(prev).length === 0 ? prev : {}))
  }, [epoch])

  useEffect(() => {
    if (!canManageArtifacts || !props.entityId || routeQuery.open_draft !== '1') return
    const key = `${epoch}:${props.entityId}`
    if (autoOpenedDraftKeyRef.current === key) return
    autoOpenedDraftKeyRef.current = key
    setEditingDraftIds((prev) => (prev[props.entityId!] ? prev : { ...prev, [props.entityId!]: true }))
  }, [canManageArtifacts, epoch, props.entityId, routeQuery.open_draft])

  const loadChecks = useCallback(async () => {
    checksAbortRef.current?.abort()
    const curSession = authSession.peek()
    if (!canManageWorkspaceContent(curSession)) {
      setChecksList(null)
      return
    }
    const ctrl = new AbortController()
    checksAbortRef.current = ctrl
    try {
      const listing = await fetchArtifactChecks(ctrl.signal)
      if (!mountedRef.current || ctrl.signal.aborted) return
      setChecksList(listing)
    } catch {
      // Checks listing is optional in read-only or degraded test environments; never block artifact viewing.
    }
  }, [])

  const loadList = useCallback(async (reason: 'mount' | 'manual' = 'mount') => {
    const curSession = authSession.peek()
    if (!canAccessMemberWorkspace(curSession)) {
      setBundle({ artifacts: [], diagnostics: [] })
      setSelectedId(null)
      setDoc(null)
      setLoading(false)
      setLoadError(null)
      return
    }
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setLoadError(null)
    void loadChecks()
    const obs = await readPublishedArtifactsList(reason)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setLoading(false)
    if (obs.kind === 'value') {
      setBundle(obs.data)
      markViewSnapshot()
      setSelectedId((prev) => {
        // A read keeps what is selected: the artifact the reader picked, or
        // the one a link names, in the list or not. The document is read by
        // its id, so one the list does not hold is shown or says why not.
        const nextId = (prev && (prev === props.entityId || obs.data.artifacts.some((a) => a.id === prev)))
          ? prev
          : (obs.data.artifacts[0]?.id ?? null)
        if (nextId) {
          setOpenTabIds((tabs) => (tabs.includes(nextId) ? tabs : [...tabs, nextId]))
        }
        return nextId
      })
    } else if (obs.kind === 'failed') {
      setLoadError(obs.error.message)
    }
  }, [props.entityId, loadChecks])

  useEffect(() => {
    void loadList('mount')
  }, [loadList, canListArtifacts, epoch])

  const loadDocument = useCallback(async (id: string, revision: string | null, signal?: AbortSignal) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    setDocError(null)
    const res = await fetchPublishedArtifactGql(id, revision ?? undefined, { signal })
    if (signal?.aborted) return
    if (!res.ok) {
      setDocError(res.error.message)
      return
    }
    const rawArtifact = res.value.artifact
    const artifactId = asNonEmptyString(rawArtifact?.artifactId)
    const title = asNonEmptyString(rawArtifact?.title)
    if (!rawArtifact || !artifactId || !title) {
      setDocError('아티팩트 메타데이터를 해석하지 못했습니다.')
      return
    }
    let format: 'markdown' | 'html'
    try {
      format = mapPublishedArtifactFormat(rawArtifact.format)
    } catch (error) {
      setDocError(error instanceof Error ? error.message : '아티팩트 메타데이터를 해석하지 못했습니다.')
      return
    }
    const artifact: PublishedArtifactItem = {
      id: artifactId,
      revision: asSafeInt(rawArtifact.revision) ?? 1,
      title,
      summary: asString(rawArtifact.summary, ''),
      format,
      author: asString(rawArtifact.author, 'unknown'),
      createdAt: asString(rawArtifact.createdAt, ''),
      sha256: asNonEmptyString(rawArtifact.body?.sha256) ?? '',
      bytes: asSafeInt(rawArtifact.body?.bytes),
      taskId: asNonEmptyString(rawArtifact.taskId),
      goalId: asNonEmptyString(rawArtifact.goalId),
    }
    const content = asString(res.value.content, '')
    const revisions: ArtifactDocumentData['revisions'][number][] = []
    if (Array.isArray(res.value.revisions)) {
      for (const r of res.value.revisions) {
        const revNum = asSafeInt(r.revision)
        if (revNum === null) continue
        revisions.push({
          revision: revNum,
          title: asString(r.title, artifact.title),
          createdAt: asString(r.createdAt, ''),
          sha256: asString(r.body?.sha256, ''),
        })
      }
    }
    if (signal?.aborted) return
    const shareVersion = asSafeInt(res.value.shareVersion)
    const share: ArtifactShareState = typeof res.value.shared === 'boolean' && shareVersion !== null
      ? { shared: res.value.shared, version: shareVersion }
      : 'unknown'
    setDoc({ artifact, content, revisions, share })
  }, [])

  // The artifact and revision on screen now. A change made through the share control can settle after
  // the reader moved on, so the tab reads this, not the render the control was made in.
  const shownRef = useRef<{ readonly id: string | null; readonly revision: string | null }>({
    id: selectedId, revision: selectedRevision,
  })
  const rereadShown = useCallback((artifactId: string) => {
    const shown = shownRef.current
    if (shown.id !== artifactId) return // the reader is elsewhere; that document reads its own state
    const ctrl = new AbortController()
    docAbortRef.current?.abort()
    docAbortRef.current = ctrl
    void loadDocument(artifactId, shown.revision, ctrl.signal)
  }, [loadDocument])

  // The share state is the artifact's, not the revision's. The control reports each answer of the server here,
  // so the document keeps it when the draft editor takes the control's place and gives it back later.
  const adoptShare = useCallback((artifactId: string, share: ArtifactShareState) => {
    setDoc((current) => (current !== null && current.artifact.id === artifactId ? { ...current, share } : current))
  }, [])

  useEffect(() => {
    shownRef.current = { id: selectedId, revision: selectedRevision }
    docAbortRef.current?.abort()
    setDoc(null)
    setHtmlHydration(null)
    if (!selectedId) return
    const ctrl = new AbortController()
    docAbortRef.current = ctrl
    void loadDocument(selectedId, selectedRevision, ctrl.signal)
    return () => {
      ctrl.abort()
    }
  }, [selectedId, selectedRevision, epoch, loadDocument])

  const refreshByHand = () => loadList('manual')

  const htmlDocKey = doc && doc.artifact.format === 'html'
    ? `${epoch}:${doc.artifact.id}:${doc.artifact.revision}:${doc.artifact.sha256}:${doc.content.length}`
    : null
  const needsHtmlMediaHydration = doc !== null
    && doc.artifact.format === 'html'
    && containsWorkspaceMediaRef(doc.content)
  // The effect below reads the body, not the document: a new `doc` that holds the same body, as when
  // the share state changes, must not hydrate it again.
  const htmlContent = doc !== null && doc.artifact.format === 'html' ? doc.content : null

  useEffect(() => {
    if (htmlContent === null || !htmlDocKey || !needsHtmlMediaHydration) {
      setHtmlHydration(null)
      return undefined
    }
    const controller = new AbortController()
    void hydrateSandboxedHtmlMedia(htmlContent, {
      epoch,
      signal: controller.signal,
    }).then((res) => {
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(epoch)) return
      if (res.ok) {
        setHtmlHydration({ key: htmlDocKey, kind: 'ready', result: res.value })
      } else if (res.error.kind !== 'aborted') {
        setHtmlHydration({
          key: htmlDocKey,
          kind: 'error',
          message: '아티팩트 내부 이미지를 인라인으로 불러오지 못했습니다.',
        })
      }
    })
    return () => {
      controller.abort()
    }
  }, [htmlContent, epoch, htmlDocKey, needsHtmlMediaHydration])

  const resolveCheckState = useCallback((item: PublishedArtifactItem): ArtifactCheckState | null => {
    if (!checksList || !item.sha256) return null
    return resolveArtifactCheck(toPublishedArtifactWire(item), checksList)
  }, [checksList])

  const toggleCheck = useCallback(async (item: PublishedArtifactItem) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !checksList || !item.sha256) return
    const state = resolveArtifactCheck(toPublishedArtifactWire(item), checksList)
    if (state.kind !== 'known') {
      pushShellToast(state.message, 'warning')
      return
    }
    const nextChecked = !(state.check?.checked ?? false)
    setTogglingCheckId(item.id)
    try {
      const updated = await setArtifactCheck(toPublishedArtifactWire(item), state.check, nextChecked)
      if (!mountedRef.current) return
      setChecksList((prev) => {
        if (!prev) return prev
        const rest = prev.checks.filter((c) => !(c.id === updated.id && c.revision === updated.revision))
        return { ...prev, checks: [...rest, updated] }
      })
      pushShellToast(updated.checked ? '문서를 확인 완료로 표시했습니다.' : '문서 확인 표시를 해제했습니다.', 'success')
    } catch (e) {
      if (!mountedRef.current) return
      pushShellToast(e instanceof Error ? e.message : '확인 상태를 변경하지 못했습니다.', 'error')
    } finally {
      if (mountedRef.current) setTogglingCheckId(null)
    }
  }, [checksList])

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase()
    return bundle.artifacts.filter((a) => {
      if (formatFilter !== 'all' && a.format !== formatFilter) return false
      if (q && !a.title.toLowerCase().includes(q) && !a.summary.toLowerCase().includes(q) && !a.id.toLowerCase().includes(q)) {
        return false
      }
      return true
    })
  }, [bundle.artifacts, formatFilter, query])
  filteredRef.current = filtered

  useEffect(() => {
    if (!canListArtifacts) return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null) return
      const items = filteredRef.current
      if (items.length === 0) return
      const selectedIdx = items.findIndex((item) => item.id === selectedIdRef.current)
      const currentIdx = kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < items.length
        ? kbdCursorRef.current
        : selectedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const item = items[targetIdx]
        if (!item) return
        event.preventDefault()
        setKbdCursorIndex(targetIdx)
        openArtifactTab(item.id)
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
      scrollVlistIndexIntoView(artifactsMasterRef.current?.querySelector<HTMLElement>('.vlist'), nextIdx, items.length, 76, 480)
      artifactsListRef.current?.focusIndex(nextIdx)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [canListArtifacts, openArtifactTab])

  const tabItems = useMemo<readonly DocumentTabItem[]>(() => {
    const byId = new Map(bundle.artifacts.map((a) => [a.id, a]))
    return openTabIds.map((id) => {
      const found = byId.get(id) ?? (doc?.artifact.id === id ? doc.artifact : null)
      return {
        id,
        kind: 'artifact' as const,
        title: found?.title ?? id.slice(0, 16),
        dirty: hasUnsavedBlocks(dirtyBlocksByArtifactId, id),
        badge: found ? found.format.toUpperCase() : undefined,
      }
    })
  }, [openTabIds, bundle.artifacts, doc, dirtyBlocksByArtifactId])

  const closeArtifactTab = useCallback((id: string) => {
    setDirtyBlocksByArtifactId((prev) => {
      if (prev[id] === undefined) return prev
      const next = { ...prev }
      delete next[id]
      return next
    })
    setEditingDraftIds((prev) => {
      if (!prev[id]) return prev
      const next = { ...prev }
      delete next[id]
      return next
    })
    setOpenTabIds((prev) => {
      const next = prev.filter((t) => t !== id)
      if (selectedId === id) {
        setSelectedId(next[next.length - 1] ?? null)
        setSelectedRevision(null)
      }
      return next
    })
  }, [selectedId])

  const copyText = async (text: string, label: string) => {
    const copied = await copyToClipboard(text)
    if (!mountedRef.current) return
    if (copied) {
      pushShellToast(`${label} 복사됨`, 'success')
    } else {
      pushShellToast('클립보드 복사를 지원하지 않는 환경입니다.', 'warning')
    }
  }

  const activeHtmlHydration = htmlDocKey && htmlHydration?.key === htmlDocKey ? htmlHydration : null
  const rawHtmlPreviewSource = doc !== null
    && doc.artifact.format === 'html'
    && !(needsHtmlMediaHydration && activeHtmlHydration === null)
    ? (activeHtmlHydration?.kind === 'ready' ? activeHtmlHydration.result.html : doc.content)
    : null
  // The nonce of this answer of the page: it does not change while the page lives.
  const styleNonce = useMemo(() => readDashboardStyleNonce(), [])
  const preparedHtmlPreview = useMemo(
    () => (rawHtmlPreviewSource !== null
      ? prepareArtifactHtmlPreviewWithMeta(rawHtmlPreviewSource, foundationTheme, styleNonce)
      : null),
    [rawHtmlPreviewSource, foundationTheme, styleNonce],
  )

  // An HTML download is the page the preview shows: foundation styles, synthesized
  // charts and inlined images, so it reads the same when opened from disk. It carries
  // no style nonce: that value belongs to one answer of the dashboard page. Copy keeps
  // the stored bytes for reuse.
  const downloadArtifact = (current: ArtifactDocumentData) => {
    if (typeof document === 'undefined' || typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function') return
    const isHtml = current.artifact.format === 'html'
    const ext = isHtml ? 'html' : 'md'
    const mime = isHtml ? 'text/html;charset=utf-8' : 'text/markdown;charset=utf-8'
    const body = isHtml
      ? prepareArtifactHtmlPreview(rawHtmlPreviewSource ?? current.content, foundationTheme)
      : current.content
    const blob = new Blob([body], { type: mime })
    const url = URL.createObjectURL(blob)
    const a = document.createElement('a')
    a.href = url
    a.download = `${current.artifact.id}-r${current.artifact.revision}.${ext}`
    a.click()
    URL.revokeObjectURL(url)
  }

  const renderHtmlPreview = (current: ArtifactDocumentData) => {
    if (needsHtmlMediaHydration && activeHtmlHydration === null) {
      return html`
        <div className="kn-notice kn-notice--info" role="status" data-testid="artifact-media-hydrating">
          아티팩트 이미지 불러오는 중…
        </div>
      `
    }
    const preview = preparedHtmlPreview ?? prepareArtifactHtmlPreviewWithMeta(current.content, foundationTheme, styleNonce)
    const warningParts: string[] = []
    if (activeHtmlHydration?.kind === 'ready') {
      if (activeHtmlHydration.result.failedCount > 0) {
        warningParts.push(`이미지 ${activeHtmlHydration.result.failedCount}건을 불러오지 못했습니다.`)
      }
      if (activeHtmlHydration.result.skippedCount > 0) {
        warningParts.push(`인라인 한도(최대 ${SANDBOX_HTML_MAX_MEDIA_ITEMS}건 / 32 MiB)로 ${activeHtmlHydration.result.skippedCount}건 생략됨.`)
      }
    } else if (activeHtmlHydration?.kind === 'error') {
      warningParts.push(activeHtmlHydration.message)
    }
    return html`
      ${warningParts.length > 0 && html`
        <div className="kn-notice kn-notice--warn" role="status" data-testid="artifact-media-warning">
          ${warningParts.join(' ')}
        </div>
      `}
      <iframe
        className="kn-artifact-frame"
        data-color-preserving=${preview.colorPreserving ? 'true' : undefined}
        sandbox=""
        srcDoc=${preview.html}
        title=${`Sandboxed HTML Artifact: ${current.artifact.title}`}
      />
    `
  }

  const openImportedArtifact = useCallback(
    (artifact: PublishedArtifactSummary, draft?: DraftFullView) => {
      const item = toPublishedArtifactItemFromImport(artifact)
      setBundle((prev) => ({
        ...prev,
        artifacts: [item, ...prev.artifacts.filter((a) => a.id !== item.id)],
      }))
      if (draft) setImportedDraftsById((prev) => ({ ...prev, [item.id]: draft }))
      openArtifactTab(item.id)
      setEditingDraftIds((prev) => ({ ...prev, [item.id]: true }))
      setShowImportPanel(false)
      setImportAttachmentId('')
      setImportTitle('')
      setImportNotice(null)
      void loadList('manual')
    },
    [loadList, openArtifactTab],
  )

  const runImportByAttachmentId = useCallback(
    async (attachmentId: string, explicitTitle?: string) => {
      const curSession = authSession.peek()
      if (!canManageWorkspaceContent(curSession)) return
      const trimmedId = attachmentId.trim()
      if (!trimmedId) {
        setImportNotice({ kind: 'error', message: '가져올 첨부 ID(att_...)를 입력하거나 문서 파일을 선택하세요.' })
        return
      }
      setImportingDoc(true)
      setImportNotice(null)
      try {
        const res = await importDocumentToArtifactDraft({
          attachment_id: trimmedId,
          ...(explicitTitle?.trim() ? { title: explicitTitle.trim() } : {}),
        })
        if (!mountedRef.current) return
        if (!res.ok) {
          setImportNotice({ kind: 'error', message: res.error.message })
          pushShellToast(res.error.message, 'error')
          return
        }
        const outcome = res.value
        switch (outcome.status) {
          case 'imported':
            pushShellToast(`「${outcome.artifact.title}」 초안으로 가져왔습니다.`, 'success')
            openImportedArtifact(outcome.artifact, outcome.draft)
            break
          case 'draft_open_failed':
            pushShellToast(`발행된 「${outcome.artifact.title}」에서 초안을 다시 엽니다.`, 'warning')
            openImportedArtifact(outcome.artifact)
            break
          case 'image_missing':
            setImportNotice({
              kind: 'image_missing',
              message: outcome.message || DOCUMENT_RENDERER_MISSING_MESSAGE,
              setupCommand: outcome.setup_command || DOCUMENT_RENDERER_SETUP_COMMAND,
            })
            pushShellToast(outcome.message || DOCUMENT_RENDERER_MISSING_MESSAGE, 'warning')
            break
          case 'attachment_not_found':
          case 'unsupported_import_format':
          case 'empty_document':
          case 'document_refused':
          case 'renderer_unavailable':
            setImportNotice({ kind: 'error', message: outcome.message })
            pushShellToast(outcome.message, 'error')
            break
        }
      } finally {
        if (mountedRef.current) setImportingDoc(false)
      }
    },
    [openImportedArtifact],
  )

  const handleImportFileChange = useCallback(
    async (event: SyntheticEvent) => {
      const input = event.target as HTMLInputElement
      const file = input.files?.[0]
      input.value = ''
      if (!file) return
      const curSession = authSession.peek()
      if (!canManageWorkspaceContent(curSession)) return
      setImportingDoc(true)
      setImportNotice(null)
      const uploaded = await uploadAttachment(file, {
        filename: file.name,
        mimeType: 'application/octet-stream',
      })
      if (!mountedRef.current) return
      if (!uploaded.ok) {
        setImportingDoc(false)
        setImportNotice({ kind: 'error', message: `파일 업로드 실패: ${uploaded.error.message}` })
        pushShellToast(uploaded.error.message, 'error')
        return
      }
      const fallbackTitle = importTitle.trim() || file.name.replace(/\.[^.]+$/, '')
      await runImportByAttachmentId(uploaded.value.attachment_id, fallbackTitle)
    },
    [importTitle, runImportByAttachmentId],
  )

  // A phone names the list by its tab above and puts refresh beside the search.
  // Importing a document as a draft stays with a wide screen.
  const mobile = isMobileViewport.value
  const refreshButton = html`<${RefreshButton} onRefresh=${refreshByHand} icon=${refreshIcon(mobile)} />`
  const searchInput = html`
    <input
      type="search"
      className="kn-input"
      data-shortcut-search="true"
      placeholder=${mobile ? '아티팩트 검색' : '아티팩트 제목, 요약, ID 검색…'}
      value=${query}
      onInput=${(e: SyntheticEvent) => setQuery((e.target as HTMLInputElement).value)}
      onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
        if (!isDismissEscape(e)) return
        if (query !== '') {
          e.preventDefault()
          e.stopPropagation()
          setQuery('')
        } else {
          e.currentTarget.blur()
        }
      }}
      aria-label="아티팩트 검색"
    />
  `
  const masterPane = html`
    <div ref=${artifactsMasterRef} className="kn-pane-col">
      ${mobile ? html`<h2 className="sr-only">Artifacts (${filtered.length})</h2>` : html`
      <div className="kn-pane-head">
        <h2 className="kn-pane-title">Artifacts <span className="kn-count">(${filtered.length})</span></h2>
        <div className="kn-actions">
          ${canImportDraft && html`
            <button
              type="button"
              className="btn-ghost kn-btn-compact"
              data-testid="artifacts-import-btn"
              aria-expanded=${showImportPanel ? 'true' : 'false'}
              onClick=${() => {
                setShowImportPanel((v) => !v)
                setImportNotice(null)
              }}
            >
              초안으로 가져오기
            </button>
          `}
          ${refreshButton}
        </div>
      </div>
      `}

      ${!mobile && canImportDraft && showImportPanel && html`
        <section
          className="kn-import-panel"
          role="region"
          aria-label="문서를 초안으로 가져오기"
          data-testid="artifacts-import-panel"
        >
          <div className="kn-import-panel-head">
            <span className="kn-field-label">9종 문서(PDF·HWP·HWPX·Office) → Markdown 초안</span>
            <button
              type="button"
              className="btn-ghost kn-btn-compact"
              onClick=${() => setShowImportPanel(false)}
            >
              닫기
            </button>
          </div>
          <div className="kn-import-panel-row">
            <input
              type="text"
              className="kn-input kn-import-panel-input"
              placeholder="선택: 새 아티팩트 제목"
              value=${importTitle}
              data-testid="artifacts-import-title-input"
              onInput=${(e: SyntheticEvent) => setImportTitle((e.target as HTMLInputElement).value)}
              aria-label="가져올 초안 제목"
            />
          </div>
          <div className="kn-import-panel-row">
            <input
              type="text"
              className="kn-input kn-import-panel-input mono"
              placeholder="첨부 ID (att_...)"
              value=${importAttachmentId}
              data-testid="artifacts-import-attachment-input"
              onInput=${(e: SyntheticEvent) => setImportAttachmentId((e.target as HTMLInputElement).value)}
              aria-label="가져올 첨부 ID"
            />
            <button
              type="button"
              className="btn-primary kn-btn-compact"
              disabled=${importingDoc || !importAttachmentId.trim()}
              data-testid="artifacts-import-submit-btn"
              onClick=${() => void runImportByAttachmentId(importAttachmentId, importTitle)}
            >
              ${importingDoc ? '가져오는 중…' : '가져오기'}
            </button>
            <input
              ref=${importFileInputRef}
              type="file"
              accept=${IMPORTABLE_DOCUMENT_ACCEPT}
              className="kn-editor-file-input"
              tabIndex=${-1}
              aria-hidden="true"
              data-testid="artifacts-import-file-input"
              onChange=${(e: SyntheticEvent) => void handleImportFileChange(e)}
            />
            <button
              type="button"
              className="btn-ghost kn-btn-compact"
              disabled=${importingDoc}
              data-testid="artifacts-import-upload-btn"
              onClick=${() => importFileInputRef.current?.click()}
            >
              파일 업로드 후 가져오기
            </button>
          </div>
          ${importNotice && html`
            <div
              className=${`kn-notice ${importNotice.kind === 'image_missing' ? 'kn-notice--warn' : 'kn-notice--err'} kn-draft-export-notice`}
              role=${importNotice.kind === 'image_missing' ? 'status' : 'alert'}
              data-testid="artifacts-import-notice"
            >
              <div className="kn-draft-export-notice-body">
                <span>${importNotice.message}</span>
                ${importNotice.kind === 'image_missing' && html`
                  <div className="kn-draft-export-cmd-row">
                    <code className="kn-draft-export-cmd">${importNotice.setupCommand}</code>
                    <button
                      type="button"
                      className="btn-ghost kn-btn-compact"
                      onClick=${() => void copyText(importNotice.setupCommand, '설치 명령')}
                    >
                      명령 복사
                    </button>
                  </div>
                `}
              </div>
            </div>
          `}
        </section>
      `}

      <div className="kn-filter-bar">
        <div className="kn-chips" role="group" aria-label="아티팩트 형식 필터">
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${formatFilter === 'all'} onClick=${() => setFormatFilter('all')}>
            All <span className="kn-count">${bundle.artifacts.length}</span>
          </button>
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${formatFilter === 'html'} onClick=${() => setFormatFilter('html')}>
            HTML
          </button>
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${formatFilter === 'markdown'} onClick=${() => setFormatFilter('markdown')}>
            Markdown
          </button>
        </div>
        ${mobile ? html`<div className="list-head-row">${searchInput}${refreshButton}</div>` : searchInput}
      </div>

      ${!canListArtifacts && html`
        <div className="kn-notice kn-notice--info kn-inset" data-testid="artifacts-admin-locked" role="status">
          아티팩트 목록 조회(<code>/api/v1/published-artifacts</code>)는 워크스페이스 멤버(Worker 또는 Admin) 권한이 필요합니다.
        </div>
      `}
      ${loadError && html`<div className="kn-notice kn-notice--err kn-inset" role="alert">${loadError}</div>`}
      ${bundle.diagnostics.length > 0 && html`
        <div className="kn-notice kn-notice--warn kn-inset">
          읽기 진단 경고 ${bundle.diagnostics.length}건
        </div>
      `}

      ${loading && bundle.artifacts.length === 0
        ? html`<div className="kn-detail-pad"><span className="dtable-absent">아티팩트 불러오는 중…</span></div>`
        : html`
            <${VirtualList}
              navRef=${artifactsListRef}
              selectedKey=${selectedId}
              scrollParent=${isPhoneOnItsSide.value}
              items=${filtered}
              estimateSize=${76}
              height="100%"
              ariaLabel="발행된 아티팩트 목록"
              keyboardNavigation=${true}
              getItemKey=${(a: PublishedArtifactItem) => a.id}
              empty=${html`<div className="kn-detail-pad"><span className="dtable-absent">발행된 HTML/Markdown 아티팩트가 없습니다.</span></div>`}
              renderItem=${(a: PublishedArtifactItem, index: number) => {
                const checkState = resolveCheckState(a)
                const isChecked = checkState?.kind === 'known' && checkState.check?.checked === true
                return html`
                  <button
                    type="button"
                    className="kn-row-btn"
                    data-selected=${selectedId === a.id ? 'true' : 'false'}
                    data-kbd-cursor=${index === kbdCursorIndex ? 'true' : undefined}
                    onFocus=${(e: ReactFocusEvent<HTMLButtonElement>) => {
                      if (e.relatedTarget instanceof HTMLElement && e.currentTarget.closest('.vlist')?.contains(e.relatedTarget)) {
                        setKbdCursorIndex(index)
                      }
                    }}
                    onClick=${() => {
                      setKbdCursorIndex(index)
                      openArtifactTab(a.id)
                    }}
                  >
                    <div className="kn-row-top">
                      <span className="kn-row-title">${mobile && hasUnsavedBlocks(dirtyBlocksByArtifactId, a.id) && html`<${UnsavedRowMark} testId=${`row-dirty-${a.id}`} />`}${a.title}</span>
                      <div className="kn-row-badges">
                        ${isChecked && html`
                          <span className="kn-badge kn-badge--ok" data-testid=${`artifact-row-checked-${a.id}`} title="확인됨">✓</span>
                        `}
                        <span className=${`kn-badge ${a.format === 'html' ? 'kn-badge--info' : 'kn-badge--ok'}`}>
                          ${a.format.toUpperCase()}
                        </span>
                      </div>
                    </div>
                    <div className="kn-row-meta">
                      <${KeeperBadge} id=${a.author} />
                      <span className="mono tnum">r${a.revision}</span>
                      <span className="tnum">${formatBytes(a.bytes)}</span>
                      <span>${formatRelativeTime(a.createdAt)}</span>
                    </div>
                  </button>
                `
              }}
            />
          `}
    </div>
  `

  const activeCheckState = canManageArtifacts && doc ? resolveCheckState(doc.artifact) : null
  const activeArtifact = doc?.artifact
    ?? (selectedId ? bundle.artifacts.find((a) => a.id === selectedId) ?? null : null)
  const activeEditorId =
    canManageArtifacts
    && activeArtifact !== null
    && Boolean(editingDraftIds[activeArtifact.id])
    && activeArtifact.format === 'markdown'
      ? activeArtifact.id
      : null

  const handleEditorDirtyBlocksChange = useCallback((nextMap: DraftDirtyBlockMap, id: string) => {
    setDirtyBlocksByArtifactId((prev) =>
      dirtyBlockMapsEqual(prev[id], nextMap)
        ? prev
        : { ...prev, [id]: nextMap },
    )
  }, [])

  const handleInitialDraftConsumed = useCallback((id: string) => {
    setImportedDraftsById((prev) => {
      if (prev[id] === undefined) return prev
      const next = { ...prev }
      delete next[id]
      return next
    })
  }, [])

  const handleEditorPublished = useCallback((newRev: number) => {
    if (!activeEditorId) return
    setImportedDraftsById((prev) => {
      if (prev[activeEditorId] === undefined) return prev
      const next = { ...prev }
      delete next[activeEditorId]
      return next
    })
    const published = String(newRev)
    setSelectedRevision(published)
    void loadList('manual')
    void loadDocument(activeEditorId, published)
  }, [activeEditorId, loadList, loadDocument])

  const handleEditorClose = useCallback(() => {
    if (!activeEditorId) return
    const hasUnsaved = Object.keys(dirtyBlocksByArtifactId[activeEditorId] ?? {}).length > 0
    if (
      hasUnsaved
      && typeof window !== 'undefined'
      && typeof window.confirm === 'function'
      && !window.confirm('저장되지 않은 초안 편집이 있습니다. 편집을 버리고 읽기 보기로 돌아가시겠습니까?')
    ) {
      return
    }
    setEditingDraftIds((prev) => {
      if (!prev[activeEditorId]) return prev
      const next = { ...prev }
      delete next[activeEditorId]
      return next
    })
    setImportedDraftsById((prev) => {
      if (prev[activeEditorId] === undefined) return prev
      const next = { ...prev }
      delete next[activeEditorId]
      return next
    })
    setDirtyBlocksByArtifactId((prev) => {
      if (prev[activeEditorId] === undefined) return prev
      const next = { ...prev }
      delete next[activeEditorId]
      return next
    })
  }, [activeEditorId, dirtyBlocksByArtifactId])

  const detailContent = activeEditorId && activeArtifact
    ? html`
        <div className="kn-detail-pad">
          ${doc !== null && doc.share !== 'unknown' && doc.share.shared && html`
            <div className="kn-notice kn-notice--warn" role="status" data-testid="artifact-editor-share-notice">
              외부 공유 중입니다. 발행하면 새 버전이 로그인 없이 바로 공개됩니다.
            </div>
          `}
          <${ArtifactDraftEditor}
            key=${activeArtifact.id}
            artifactId=${activeArtifact.id}
            artifactTitle=${activeArtifact.title}
            artifactRevision=${activeArtifact.revision}
            initialDraft=${importedDraftsById[activeArtifact.id]}
            onInitialDraftConsumed=${handleInitialDraftConsumed}
            initialDirtyBlocks=${dirtyBlocksByArtifactId[activeArtifact.id]}
            onDirtyBlocksChange=${handleEditorDirtyBlocksChange}
            onPublished=${handleEditorPublished}
            onClose=${handleEditorClose}
            onNavigate=${props.onNavigate}
          />
        </div>
      `
    : doc
      ? html`
          <div className="kn-detail-pad">
            ${docError && html`<div className="kn-notice kn-notice--err" role="alert">${docError}</div>`}
            <div className="kn-section-head">
              <div className="kn-min-w-0">
                <div className="kn-row-meta">
                  <span className="mono">${doc.artifact.id}</span>
                  <span className=${`kn-badge ${doc.artifact.format === 'html' ? 'kn-badge--info' : 'kn-badge--ok'}`}>
                    ${doc.artifact.format.toUpperCase()}
                  </span>
                  <span className="mono tnum">rev ${doc.artifact.revision}</span>
                  <span className="tnum">${formatBytes(doc.artifact.bytes)}</span>
                </div>
                <h2 className="kn-heading">${doc.artifact.title}</h2>
                ${doc.artifact.summary && html`
                  <${MarkdownContent} class="kn-subcopy" text=${doc.artifact.summary} onNavigate=${props.onNavigate} />
                `}
              </div>
              <div className="kn-actions">
                <${ArtifactShareControl}
                  key=${doc.artifact.id}
                  artifactId=${doc.artifact.id}
                  latestShown=${latestShownRevision(doc)}
                  share=${doc.share}
                  canManage=${canManageArtifacts}
                  onShare=${adoptShare}
                  onReread=${rereadShown}
                />
                ${canManageArtifacts && activeCheckState && activeCheckState.kind === 'known' && html`
                  <button
                    type="button"
                    className=${`kn-check-btn ${activeCheckState.check?.checked ? 'kn-check-btn--checked' : 'btn-ghost'}`}
                    aria-pressed=${activeCheckState.check?.checked ? 'true' : 'false'}
                    disabled=${togglingCheckId === doc.artifact.id}
                    data-testid="artifact-check-toggle"
                    onClick=${() => void toggleCheck(doc.artifact)}
                  >
                    ${activeCheckState.check?.checked ? '✓ 확인됨' : '✓ 확인'}
                  </button>
                `}
                ${canManageArtifacts && activeCheckState && activeCheckState.kind === 'unknown' && html`
                  <span className="kn-badge kn-badge--warn" data-testid="artifact-check-unknown" title=${activeCheckState.message}>
                    확인 상태 불명
                  </span>
                `}
                ${doc.artifact.format === 'markdown' && canManageArtifacts && html`
                  <button
                    type="button"
                    className="btn-primary"
                    data-testid="artifact-open-draft-btn"
                    onClick=${() => setEditingDraftIds((prev) => (prev[doc.artifact.id] ? prev : { ...prev, [doc.artifact.id]: true }))}
                  >
                    공동 편집 (Draft)
                  </button>
                `}
                <button type="button" className="btn-ghost" onClick=${() => void copyText(doc.content, '본문')}>본문 복사</button>
                <button type="button" className="btn-primary" onClick=${() => downloadArtifact(doc)}>다운로드</button>
                <${PopoverMenu}
                  align="right"
                  triggerLabel="⋯"
                  triggerClassName="btn-ghost"
                  triggerTestId="artifact-detail-actions"
                  popoverTestId="artifact-detail-actions-menu"
                  ariaLabel="아티팩트 추가 작업"
                  items=${[
                    {
                      id: 'copy-sha',
                      testId: 'artifact-action-copy-sha',
                      label: 'SHA-256 복사',
                      description: doc.artifact.sha256 ? `${doc.artifact.sha256.slice(0, 12)}…` : '없음',
                      disabled: !doc.artifact.sha256,
                      onSelect: () => void copyText(doc.artifact.sha256, 'SHA-256'),
                    },
                    {
                      id: 'metadata',
                      testId: 'artifact-action-metadata',
                      label: '메타데이터',
                      onSelect: () => props.onInspect({
                        title: `Artifact: ${doc.artifact.title}`,
                        subtitle: `${doc.artifact.id} · r${doc.artifact.revision}`,
                        kind: 'artifact',
                        data: doc.artifact,
                      }),
                    },
                  ]}
                />
              </div>
            </div>

            <div className="kn-row-meta">
              <${KeeperBadge} id=${doc.artifact.author} />
              <span className="mono kn-sha256" data-testid="artifact-sha256" title=${doc.artifact.sha256 || undefined}>
                SHA-256: ${doc.artifact.sha256 || '없음'}
              </span>
              ${doc.artifact.goalId && html`
                <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => props.onNavigate(entityPath(ROUTE.workGoals, doc.artifact.goalId!))}>
                  Goal: ${doc.artifact.goalId} →
                </button>
              `}
              ${doc.artifact.taskId && html`
                <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => props.onNavigate(entityPath(ROUTE.workTasks, doc.artifact.taskId!))}>
                  Task: ${doc.artifact.taskId} →
                </button>
              `}
              ${doc.revisions.length > 1 && html`
                <select
                  className="kn-select"
                  value=${String(doc.artifact.revision)}
                  onChange=${(e: SyntheticEvent) => setSelectedRevision((e.target as HTMLSelectElement).value)}
                  aria-label="리비전 선택"
                >
                  ${doc.revisions.map((r) => html`
                    <option key=${r.revision} value=${String(r.revision)}>rev ${r.revision} (${r.sha256.slice(0, 8)})</option>
                  `)}
                </select>
              `}
            </div>

            ${doc.artifact.format === 'html'
              ? renderHtmlPreview(doc)
              : html`
                  <article className="kn-md-panel">
                    <${MarkdownContent} text=${doc.content} document onNavigate=${props.onNavigate} />
                  </article>
                `}
          </div>
        `
      : docLoading
        ? html`<div className="kn-detail-pad"><span className="dtable-absent">아티팩트 본문 불러오는 중…</span></div>`
        : docError
          ? html`
              <div className="kn-detail-pad">
                ${linkedArtifactAbsent && html`<${LinkedItemAbsent} kind="아티팩트" id=${selectedId} class="kn-notice kn-notice--warn" />`}
                <div className="kn-notice kn-notice--err" role="alert">${docError}</div>
              </div>
            `
          : null

  const detailPane = detailContent
    ? html`
        <div className="kn-detail-with-tabs">
          ${!mobile && html`<${DocumentTabs}
            tabs=${tabItems}
            activeId=${selectedId}
            ariaLabel="열린 아티팩트 문서 탭"
            onSelect=${(id: string) => {
              setSelectedId(id)
              setSelectedRevision(null)
            }}
            onClose=${closeArtifactTab}
            onReorder=${(fromIdx: number, toIdx: number) => {
              setOpenTabIds((prev) => reorderDocumentTabs(prev, fromIdx, toIdx))
            }}
          />`}
          ${detailContent}
        </div>
      `
    : null

  return html`
    <${MasterDetail}
      splitId="knowledge-artifacts"
      master=${masterPane}
      detail=${detailPane}
      hasSelection=${selectedId !== null}
      selectionKey=${selectedId}
      linkedKey=${props.entityId ?? null}
      masterLabel="아티팩트 목록"
      detailLabel="아티팩트 미리보기"
      emptyDetail=${html`<div className="kn-detail-pad"><span className="dtable-absent">HTML 또는 Markdown 아티팩트를 선택해 미리보세요.</span></div>`}
    />
  `
}
