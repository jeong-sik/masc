/**
 * `3 Knowledge > Artifacts` Tab (`artifacts-tab.ts`)
 *
 * - `MasterDetail` + `VirtualList`: Published HTML / Markdown artifact list (`Query.publishedArtifacts`).
 * - Multi-document `DocumentTabs` bar with dirty indicator dot & tab reorder/close guard. A phone
 *   has no bar: it opens one artifact from the list, and the list marks one with unsaved edits.
 * - Artifact Check (`✓ 확인됨` / `확인`) badge & toggle wired to `published-artifact-checks.ts`.
 * - Collaborative block-based Markdown editing (`ArtifactDraftEditor`) for Markdown artifacts.
 * - Safe sandboxed HTML iframe preview (`sandbox=""`) with authenticated `/api/v1/media/<sha256>`
 *   data-URI hydration for read-only HTML artifacts. One that carries scripts opens the same way and
 *   runs them only in `ScriptedArtifactPage`.
 */

import { html } from '../../lib/html'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { useThemeRevision } from '../../lib/use-theme-revision'
import { NAV_SUBTAB_COPY, resolveCopy, tCommon } from '../../lib/copy'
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
import { artifactFormatLabel, isHtmlFormat, type ArtifactFormat } from '../../api/artifact-format'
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
} from '../../api/published-artifacts'
import {
  authSession,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { useLateRead } from '../../core/late-read'
import { markViewSynced } from '../../core/observer'
import type { ServerRead } from '../../core/observer-notice'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import {
  prepareArtifactHtmlPreview,
  prepareArtifactHtmlPreviewWithMeta,
  readArtifactFoundationTheme,
  readDashboardStyleNonce,
  withoutScripts,
} from '../../lib/artifact-html-foundation'
import { isAbortError } from '../../lib/async-state'
import { formatRelativeTime } from '../../lib/format-time'
import { isDismissEscape } from '../../lib/keyboard'
import { listNavDelta as sharedListNavDelta } from '../../lib/list-keyboard-shortcuts'
import { err, ok, type Result } from '../../lib/result'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { containsWorkspaceMediaRef } from '../../lib/keeper-media'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  return sharedListNavDelta(event, { arrows: 'outside-vlist', homeEnd: 'outside-vlist' })
}
import {
  hydrateSandboxedHtmlMedia,
  SANDBOX_HTML_MAX_MEDIA_ITEMS,
  type SandboxedHtmlMediaHydrationResult,
} from '../../lib/workspace-media-cache'
import { KeeperBadge } from '../../components/keeper-badge'
import { LinkedItemAbsent, MasterDetail } from '../../components/primitives/master-detail'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast } from '../../shell/shell-state'
import { ReadState } from '../../components/common/read-state'
import { ArtifactExportMenu } from './artifact-export-menu'
import { ScriptedArtifactPage } from './artifact-scripted-page'
import { ArtifactShareControl } from './artifact-share'
import { documentShare, latestShare } from './artifact-share-state'
import { followShareRequests, reportShare, rereadShare } from './artifact-share-requests'
import {
  DocumentTabs,
  UnsavedRowMark,
  documentTabScopeFromSession,
  documentTabsStorageKey,
  nextActiveTabAfterClose,
  normalizeDocumentTabIds,
  pruneDocumentTabIds,
  readPersistedDocumentTabs,
  reorderDocumentTabs,
  writePersistedDocumentTabs,
  type DocumentTabItem,
  type DocumentTabScope,
} from './document-tabs'
import { forgetArtifactEdits, keepArtifactEdits, unsavedArtifactEdits } from './artifact-unsaved-edits'
import { ArtifactDraftEditor, type DraftDirtyBlockMap } from './unified-doc-editor'
import {
  formatBytes,
  type ArtifactDocumentData,
  type ArtifactRevisionRef,
  type ArtifactShareState,
  type PublishedArtifactItem,
  type WorkspaceViewProps,
} from './types'
import { ROUTE, entityPath } from '../../routes/paths'

import {
  PUBLISHED_ARTIFACTS_LIST_KEY,
  readPublishedArtifactsList,
  type ArtifactListBundle,
} from './artifact-observations'
import { asNonEmptyString, asSafeInt, asString } from '../../lib/json-coerce'

type HtmlHydrationState =
  | { readonly key: string; readonly kind: 'ready'; readonly result: SandboxedHtmlMediaHydrationResult }
  | { readonly key: string; readonly kind: 'error'; readonly message: string }

const NO_ARTIFACTS: ArtifactListBundle = { artifacts: [], diagnostics: [] }

/** What the list, its check marks and the open document are read from. */
const ARTIFACT_TAB_READS: readonly ServerRead[] = ['published_artifacts', 'artifact_checks']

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

function stringListsEqual(a: readonly string[], b: readonly string[]): boolean {
  if (a.length !== b.length) return false
  for (let i = 0; i < a.length; i += 1) {
    if (a[i] !== b[i]) return false
  }
  return true
}

function buildInitialArtifactTabIds(
  scope: DocumentTabScope | null,
  unsavedIds: readonly string[],
  selected: string | null,
): readonly string[] {
  const persisted = readPersistedDocumentTabs(scope)
  return normalizeDocumentTabIds([
    ...persisted,
    ...unsavedIds,
    ...(selected ? [selected] : []),
  ])
}

function pickInitialArtifactSelection(
  entityId: string | undefined,
  unsavedIds: readonly string[],
  scope: DocumentTabScope | null,
  artifacts: readonly PublishedArtifactItem[],
): string | null {
  if (entityId) return entityId
  const lastUnsaved = unsavedIds.at(-1)
  if (lastUnsaved) return lastUnsaved
  if (artifacts.length === 0) return null
  const existing = new Set(artifacts.map((a) => a.id))
  const restored = readPersistedDocumentTabs(scope).find((id) => existing.has(id))
  return restored ?? artifacts[0]?.id ?? null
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
  const tabScope = useMemo<DocumentTabScope | null>(
    () => documentTabScopeFromSession(session, 'artifact'),
    [session],
  )
  const storageKey = tabScope ? documentTabsStorageKey(tabScope) : null
  const tabScopeKey = JSON.stringify([epoch, storageKey])
  const listObs = resourceCache.observeKeepingLastValue<ArtifactListBundle>(PUBLISHED_ARTIFACTS_LIST_KEY).value
  const listLate = useLateRead(listObs)
  const list = canListArtifacts && listObs.kind === 'value' ? listObs.data : null
  const { artifacts, diagnostics } = list ?? NO_ARTIFACTS
  const [formatFilter, setFormatFilter] = useState<'all' | 'html' | 'markdown'>('all')
  const [query, setQuery] = useState('')

  // An artifact with unsaved edits comes back as it was left: its tab open, in the draft editor.
  // An address that names no artifact, as the menu's does, selects the one edited last.
  const unsavedEdits = unsavedArtifactEdits()
  const [selectedId, setSelectedId] = useState<string | null>(() =>
    pickInitialArtifactSelection(props.entityId, [...unsavedEdits.keys()], tabScope, artifacts),
  )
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
  const [scopedOpenTabIds, setScopedOpenTabIds] = useState<{
    readonly scopeKey: string
    readonly ids: readonly string[]
  }>(() => ({
    scopeKey: tabScopeKey,
    ids: buildInitialArtifactTabIds(tabScope, [...unsavedEdits.keys()], selectedId),
  }))
  if (scopedOpenTabIds.scopeKey !== tabScopeKey) {
    const scopeSelected = props.entityId ?? [...unsavedEdits.keys()].at(-1) ?? null
    setSelectedId(scopeSelected)
    setSelectedRevision(linkedRev)
    setScopedOpenTabIds({
      scopeKey: tabScopeKey,
      ids: buildInitialArtifactTabIds(tabScope, [...unsavedEdits.keys()], scopeSelected),
    })
  }
  const openTabIds = scopedOpenTabIds.scopeKey === tabScopeKey ? scopedOpenTabIds.ids : []
  const openTabIdsRef = useRef<readonly string[]>(openTabIds)
  openTabIdsRef.current = openTabIds
  const unsavedEditsRef = useRef(unsavedEdits)
  unsavedEditsRef.current = unsavedEdits

  const setOpenTabIds = useCallback(
    (updater: readonly string[] | ((prev: readonly string[]) => readonly string[])) => {
      setScopedOpenTabIds((current) => {
        const base = current.scopeKey === tabScopeKey ? current.ids : []
        const rawNext = typeof updater === 'function' ? updater(base) : updater
        const next = normalizeDocumentTabIds(rawNext)
        if (current.scopeKey === tabScopeKey && stringListsEqual(current.ids, next)) return current
        return { scopeKey: tabScopeKey, ids: next }
      })
    },
    [tabScopeKey],
  )
  const [editingDraftIds, setEditingDraftIds] = useState<Readonly<Record<string, boolean>>>(() =>
    Object.fromEntries([...unsavedEdits.keys()].map((id) => [id, true])),
  )
  // A document imported here is open before the list has been read with it.
  const [importedById, setImportedById] = useState<Readonly<Record<string, {
    readonly artifact: PublishedArtifactItem
    readonly draft?: DraftFullView
  }>>>({})
  const importedByIdRef = useRef(importedById)
  importedByIdRef.current = importedById

  const [showImportPanel, setShowImportPanel] = useState(false)
  const [importAttachmentId, setImportAttachmentId] = useState('')
  const [importTitle, setImportTitle] = useState('')
  const [importingDoc, setImportingDoc] = useState(false)
  const importingDocRef = useRef(false)
  const [importNotice, setImportNotice] = useState<ImportDraftNotice>(null)
  const importFileInputRef = useRef<HTMLInputElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement>(null)
  const autoOpenedDraftKeyRef = useRef<string | null>(null)

  // What the last read of the checks answered, or why it did not. `null` until one ended.
  const [checksList, setChecksList] = useState<Result<ArtifactCheckList, string> | null>(null)
  const [togglingCheckIds, setTogglingCheckIds] = useState<ReadonlySet<string>>(() => new Set())
  const togglingCheckIdsRef = useRef<Set<string>>(new Set())

  const [loadedDoc, setLoadedDoc] = useState<ArtifactDocumentData | null>(null)
  const doc = loadedDoc?.artifact.id === selectedId ? loadedDoc : null
  const [docError, setDocError] = useState<string | null>(null)
  const [htmlHydration, setHtmlHydration] = useState<HtmlHydrationState | null>(null)
  const themeRevision = useThemeRevision('document')

  const foundationTheme = useMemo(() => {
    void themeRevision
    return readArtifactFoundationTheme()
  }, [themeRevision])
  // A selected artifact with no document and no error is one being read: from
  // the first render, before the effect that reads it has run.
  const docLoading = canListArtifacts && selectedId !== null && doc === null && docError === null
  // The artifact a link names, once a list was read without it.
  const linkedArtifactAbsent = list !== null && listObs.kind === 'value' && !listObs.stale && selectedId !== null
    && selectedId === (props.entityId ?? null) && !artifacts.some((a) => a.id === selectedId)
  const docAbortRef = useRef<AbortController | null>(null)
  const lastShareAnswer = useRef<{ id: string; share: ArtifactShareState } | null>(null)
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

  useEffect(() => {
    togglingCheckIdsRef.current.clear()
    setTogglingCheckIds((prev) => (prev.size === 0 ? prev : new Set()))
  }, [epoch])

  const openArtifactTab = useCallback((id: string) => {
    setSelectedId(id)
    setSelectedRevision(null)
    setOpenTabIds((prev) => (prev.includes(id) ? prev : [...prev, id]))
  }, [setOpenTabIds])

  // The address names an artifact: that one is selected, once for each address.
  useLayoutEffect(() => {
    if (props.entityId) {
      setSelectedId(props.entityId)
      setOpenTabIds((prev) => (prev.includes(props.entityId!) ? prev : [...prev, props.entityId!]))
    }
  }, [props.entityId, setOpenTabIds])

  useEffect(() => {
    if (!canListArtifacts || !selectedId) return
    setOpenTabIds((prev) => (prev.includes(selectedId) ? prev : [...prev, selectedId]))
  }, [canListArtifacts, selectedId, setOpenTabIds])

  useEffect(() => {
    if (!tabScope || scopedOpenTabIds.scopeKey !== tabScopeKey) return
    const keepIds = new Set<string>(unsavedEdits.keys())
    if (selectedId) keepIds.add(selectedId)
    writePersistedDocumentTabs(tabScope, scopedOpenTabIds.ids, { keepIds })
  }, [tabScope, tabScopeKey, scopedOpenTabIds, unsavedEdits, selectedId])

  useEffect(() => {
    setSelectedRevision(linkedRev)
  }, [props.entityId, linkedRev])

  useEffect(() => {
    if (!canManageArtifacts) {
      checksAbortRef.current?.abort()
      setChecksList(null)
      setEditingDraftIds((prev) => (Object.keys(prev).length === 0 ? prev : {}))
      setImportedById((prev) => (Object.keys(prev).length === 0 ? prev : {}))
      setShowImportPanel(false)
    }
  }, [canManageArtifacts])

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
      setChecksList(ok(listing))
    } catch (e) {
      if (!mountedRef.current || ctrl.signal.aborted || isAbortError(e)) return
      setChecksList(err(`확인 기록을 읽지 못했습니다. (${e instanceof Error ? e.message : String(e)})`))
    }
  }, [])

  const loadList = useCallback(async (reason: FetchReason) => {
    if (!canAccessMemberWorkspace(authSession.peek())) {
      if (mountedRef.current) {
        setSelectedId(null)
        setLoadedDoc(null)
      }
      return
    }
    // The shared list can already have a new reader when the tab that
    // published closes. Check marks belong only to this instance.
    if (mountedRef.current) void loadChecks()
    await readPublishedArtifactsList(reason)
  }, [loadChecks])

  useEffect(() => {
    void loadList('mount')
  }, [loadList, canListArtifacts, epoch])

  // A selected artifact stays while a current list has it, or a link names it, in the list or not: the document is
  // read by its id, so one that the list does not have is shown or says why not. Without one the first artifact opens.
  const listCurrent = list !== null && listObs.kind === 'value' && !listObs.stale
  const artifactIndexAuthoritative = listCurrent && diagnostics.length === 0
  const lastPrunedArtifactsRef = useRef<{
    readonly scopeKey: string
    readonly artifacts: readonly PublishedArtifactItem[]
  } | null>(null)
  useEffect(() => {
    if (!listCurrent) return
    markViewSynced()
    const selected = selectedIdRef.current
    const existingIds = new Set(artifacts.map((a) => a.id))
    if (selected !== null && (selected === props.entityId || existingIds.has(selected))) return
    const restored = openTabIdsRef.current.find((id) => existingIds.has(id))
    const next = restored ?? artifacts[0]?.id ?? null
    setSelectedId(next)
    if (next !== null) setOpenTabIds((tabs) => (tabs.includes(next) ? tabs : [...tabs, next]))
  }, [artifacts, listCurrent, props.entityId, setOpenTabIds])

  useEffect(() => {
    if (!artifactIndexAuthoritative) return
    if (
      lastPrunedArtifactsRef.current !== null
      && lastPrunedArtifactsRef.current.scopeKey === tabScopeKey
      && lastPrunedArtifactsRef.current.artifacts === artifacts
    ) {
      return
    }
    lastPrunedArtifactsRef.current = { scopeKey: tabScopeKey, artifacts }
    const existingIds = new Set(artifacts.map((a) => a.id))
    const preserveIds = new Set<string>([
      ...unsavedEditsRef.current.keys(),
      ...Object.keys(importedByIdRef.current),
    ])
    if (props.entityId) preserveIds.add(props.entityId)
    setOpenTabIds((prev) => pruneDocumentTabIds(prev, existingIds, preserveIds))
  }, [artifactIndexAuthoritative, tabScopeKey, artifacts, props.entityId, setOpenTabIds])

  const loadDocument = useCallback(async (id: string, revision: string | null, signal: AbortSignal) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const before = lastShareAnswer.current
    setDocError(null)
    const res = await fetchPublishedArtifactGql(id, revision ?? undefined, { signal })
    if (signal.aborted) return
    if (!res.ok) {
      setDocError(res.error.message)
      return
    }
    const docRevision = res.value.selectedRevision
    const artifactId = asNonEmptyString(res.value.publishedArtifact?.artifactId)
    const title = asNonEmptyString(docRevision?.title)
    if (!docRevision || !artifactId || artifactId !== id || !title) {
      setLoadedDoc(null)
      setDocError('산출물 메타데이터를 해석하지 못했습니다.')
      return
    }
    let format: ArtifactFormat
    try {
      format = mapPublishedArtifactFormat(docRevision.format)
    } catch (error) {
      setDocError(error instanceof Error ? error.message : '산출물 메타데이터를 해석하지 못했습니다.')
      return
    }
    const artifact: PublishedArtifactItem = {
      id: artifactId,
      revision: asSafeInt(docRevision.revision) ?? 1,
      title,
      summary: asString(docRevision.summary, ''),
      format,
      author: asString(docRevision.author, 'unknown'),
      createdAt: asString(docRevision.createdAt, ''),
      sha256: asNonEmptyString(docRevision.body?.sha256) ?? '',
      bytes: asSafeInt(docRevision.body?.bytes),
      taskId: asNonEmptyString(docRevision.taskId),
      goalId: asNonEmptyString(docRevision.goalId),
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
    const incoming = documentShare(id, res.value)
    // A read already in flight cannot settle an uncertain change. A later
    // read or the control's recheck can, even at the previous version.
    const answer = lastShareAnswer.current
    const intervening = answer?.id === id && before !== answer ? answer : null
    setLoadedDoc((previous) => {
      const held = previous?.artifact.id === id ? previous.share : intervening?.share ?? 'unknown'
      const share = intervening && held === 'unknown' ? held : latestShare(held, incoming)
      return { artifact, content, revisions, share }
    })
  }, [])

  // The artifact and revision on screen now. A change made through the share control can settle after
  // the reader moved on, so the tab reads this, not the render the control was made in.
  const shownRef = useRef<{ readonly id: string | null; readonly revision: string | null }>({
    id: selectedId, revision: selectedRevision,
  })
  const rereadShown = useCallback((artifactId: string) => {
    const shown = shownRef.current
    if (!mountedRef.current || shown.id !== artifactId) return
    const ctrl = new AbortController()
    docAbortRef.current?.abort()
    docAbortRef.current = ctrl
    void loadDocument(artifactId, shown.revision, ctrl.signal)
  }, [loadDocument])

  // The share state is the artifact's, not the revision's. The control reports each answer of the server here,
  // so the document keeps it when the draft editor takes the control's place and gives it back later.
  const adoptShare = useCallback((artifactId: string, share: ArtifactShareState) => {
    if (shownRef.current.id !== artifactId) return
    lastShareAnswer.current = { id: artifactId, share }
    setLoadedDoc((current) => current !== null && current.artifact.id === artifactId
      ? { ...current, share: latestShare(current.share, share) }
      : current)
  }, [])

  useLayoutEffect(() => followShareRequests({ epoch, receive: adoptShare, reread: rereadShown }),
    [epoch, adoptShare, rereadShown])

  useLayoutEffect(() => {
    shownRef.current = { id: selectedId, revision: selectedRevision }
    lastShareAnswer.current = null
    setLoadedDoc(null)
    setHtmlHydration(null)
    return () => { docAbortRef.current?.abort() }
  }, [selectedId, selectedRevision, epoch])

  useEffect(() => {
    if (selectedId) rereadShown(selectedId)
  }, [selectedId, selectedRevision, epoch, rereadShown])

  const activeArtifact = doc?.artifact
    ?? (selectedId ? artifacts.find((a) => a.id === selectedId) ?? importedById[selectedId]?.artifact ?? null : null)
  const activeEditorId =
    canManageArtifacts
    && activeArtifact !== null
    && Boolean(editingDraftIds[activeArtifact.id])
    && activeArtifact.format === 'markdown'
      ? activeArtifact.id
      : null

  // The change may be to the document on screen: another revision, or its share state. One in the editor
  // is read when the editor closes, since a newer revision makes the editor open its draft again.
  const reread = (reason: FetchReason) => {
    if (selectedId !== null && activeEditorId === null) rereadShown(selectedId)
    return loadList(reason)
  }
  useFollowedReads(ARTIFACT_TAB_READS, () => { void reread('sse') })

  const htmlDocKey = doc && isHtmlFormat(doc.artifact.format)
    ? `${epoch}:${doc.artifact.id}:${doc.artifact.revision}:${doc.artifact.sha256}:${doc.content.length}`
    : null
  const needsHtmlMediaHydration = doc !== null
    && isHtmlFormat(doc.artifact.format)
    && containsWorkspaceMediaRef(doc.content)
  // The effect below reads the body, not the document: a new `doc` that holds the same body, as when
  // the share state changes, must not hydrate it again.
  const htmlContent = doc !== null && isHtmlFormat(doc.artifact.format) ? doc.content : null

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
          message: '산출물 내부 이미지를 인라인으로 불러오지 못했습니다.',
        })
      }
    })
    return () => {
      controller.abort()
    }
  }, [htmlContent, epoch, htmlDocKey, needsHtmlMediaHydration])

  const resolveCheckState = useCallback((item: PublishedArtifactItem): ArtifactCheckState | null => {
    if (!checksList || !item.sha256) return null
    return checksList.ok
      ? resolveArtifactCheck(item, checksList.value)
      : { kind: 'unknown', message: checksList.error }
  }, [checksList])
  const checksUnread = checksList === null ? null
    : !checksList.ok ? checksList.error
      : checksList.value.diagnostics.length > 0 ? `확인 기록 ${checksList.value.diagnostics.length}개를 읽지 못했습니다.`
        : null

  const toggleCheck = useCallback(async (item: PublishedArtifactItem) => {
    if (!canManageWorkspaceContent(authSession.peek()) || !checksList?.ok || !item.sha256) return
    if (togglingCheckIdsRef.current.has(item.id)) return
    const state = resolveArtifactCheck(item, checksList.value)
    if (state.kind !== 'known') {
      pushShellToast(state.message, 'warning')
      return
    }
    const startEpoch = currentSessionEpoch()
    const nextChecked = !(state.check?.checked ?? false)
    togglingCheckIdsRef.current.add(item.id)
    setTogglingCheckIds((prev) => new Set(prev).add(item.id))
    try {
      const updated = await setArtifactCheck(item, state.check, nextChecked)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setChecksList((prev) => {
        if (!prev?.ok) return prev
        const rest = prev.value.checks.filter((c) => !(c.id === updated.id && c.revision === updated.revision))
        return ok({ ...prev.value, checks: [...rest, updated] })
      })
      pushShellToast(updated.checked ? '문서를 확인 완료로 표시했습니다.' : '문서 확인 표시를 해제했습니다.', 'success')
    } catch (e) {
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      pushShellToast(e instanceof Error ? e.message : '확인 상태를 변경하지 못했습니다.', 'error')
    } finally {
      if (isEpochCurrent(startEpoch)) {
        togglingCheckIdsRef.current.delete(item.id)
        if (mountedRef.current) {
          setTogglingCheckIds((prev) => {
            if (!prev.has(item.id)) return prev
            const next = new Set(prev)
            next.delete(item.id)
            return next
          })
        }
      }
    }
  }, [checksList])

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase()
    return artifacts.filter((a) => {
      if (formatFilter !== 'all' && isHtmlFormat(a.format) !== (formatFilter === 'html')) return false
      if (q && !a.title.toLowerCase().includes(q) && !a.summary.toLowerCase().includes(q) && !a.id.toLowerCase().includes(q)) {
        return false
      }
      return true
    })
  }, [artifacts, formatFilter, query])
  filteredRef.current = filtered

  useShortcutHandler(
    'workspace',
    (event) => {
      const action = listNavDelta(event)
      if (action === null) return false
      const items = filteredRef.current
      if (items.length === 0) return false
      const selectedIdx = items.findIndex((item) => item.id === selectedIdRef.current)
      const currentIdx = kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < items.length
        ? kbdCursorRef.current
        : selectedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const item = items[targetIdx]
        if (!item) return false
        event.preventDefault()
        setKbdCursorIndex(targetIdx)
        openArtifactTab(item.id)
        return true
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
      artifactsListRef.current?.scrollToIndex(nextIdx)
      artifactsListRef.current?.focusIndex(nextIdx)
      return true
    },
    { id: 'knowledge:artifacts-nav', enabled: canListArtifacts },
  )

  const tabItems = useMemo<readonly DocumentTabItem[]>(() => {
    const byId = new Map(artifacts.map((a) => [a.id, a]))
    return openTabIds.map((id) => {
      const found = byId.get(id) ?? (doc?.artifact.id === id ? doc.artifact : importedById[id]?.artifact)
      return {
        id,
        kind: 'artifact' as const,
        title: found?.title ?? id.slice(0, 16),
        dirty: unsavedEdits.has(id),
        badge: found ? artifactFormatLabel(found.format) : undefined,
      }
    })
  }, [openTabIds, artifacts, doc, importedById, unsavedEdits])

  const closeArtifactTab = useCallback((id: string) => {
    forgetArtifactEdits(id)
    setEditingDraftIds((prev) => {
      if (!prev[id]) return prev
      const next = { ...prev }
      delete next[id]
      return next
    })
    const nextSelected = selectedIdRef.current === id
      ? nextActiveTabAfterClose(openTabIdsRef.current, id)
      : selectedIdRef.current
    setOpenTabIds((prev) => prev.filter((t) => t !== id))
    if (selectedIdRef.current === id) {
      setSelectedId(nextSelected)
      setSelectedRevision(null)
    }
  }, [setOpenTabIds])

  const copyText = async (text: string, label: string) => {
    const copied = await copyToClipboard(text)
    if (!mountedRef.current) return
    if (copied) {
      pushShellToast(`${label} 복사됨`, 'success')
    } else {
      pushShellToast(tCommon('clipboardUnsupported'), 'warning')
    }
  }

  const activeHtmlHydration = htmlDocKey && htmlHydration?.key === htmlDocKey ? htmlHydration : null
  const rawHtmlPreviewSource = doc !== null
    && isHtmlFormat(doc.artifact.format)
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
  // the stored bytes for reuse. A page that carries scripts is saved with them turned off.
  const downloadArtifact = (current: ArtifactDocumentData) => {
    if (typeof document === 'undefined' || typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function') return
    const isHtml = isHtmlFormat(current.artifact.format)
    const ext = isHtml ? 'html' : 'md'
    const mime = isHtml ? 'text/html;charset=utf-8' : 'text/markdown;charset=utf-8'
    const page = isHtml
      ? prepareArtifactHtmlPreview(rawHtmlPreviewSource ?? current.content, foundationTheme)
      : current.content
    const body = current.artifact.format === 'html_with_scripts' ? withoutScripts(page) : page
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
          산출물 이미지 불러오는 중…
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
    const title = `Sandboxed HTML Artifact: ${current.artifact.title}`
    const frameClass = preview.colorPreserving ? 'kn-artifact-frame kn-artifact-frame--author-colors' : 'kn-artifact-frame'
    // WebKit keeps the earlier page when srcdoc changes again before that page
    // has loaded, so each page gets a frame of its own.
    const still = html`
      <iframe
        key=${preview.html}
        className=${frameClass}
        sandbox=""
        srcDoc=${preview.html}
        title=${title}
      />
    `
    return html`
      ${warningParts.length > 0 && html`
        <div className="kn-notice kn-notice--warn" role="status" data-testid="artifact-media-warning">
          ${warningParts.join(' ')}
        </div>
      `}
      ${current.artifact.format === 'html_with_scripts' ? html`
        <${ScriptedArtifactPage}
          key=${`${current.artifact.id}-r${current.artifact.revision}`}
          title=${title}
          className=${frameClass}
          epoch=${epoch}
          page=${() => prepareArtifactHtmlPreview(rawHtmlPreviewSource ?? current.content, foundationTheme)}
        >${still}<//>
      ` : still}
    `
  }

  const openImportedArtifact = useCallback(
    (artifact: PublishedArtifactSummary, draft?: DraftFullView) => {
      const item = toPublishedArtifactItemFromImport(artifact)
      setImportedById((prev) => ({ ...prev, [item.id]: { artifact: item, draft } }))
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

  const executeImportByAttachmentId = useCallback(
    async (attachmentId: string, explicitTitle?: string) => {
      const trimmedId = attachmentId.trim()
      if (!trimmedId) {
        setImportNotice({ kind: 'error', message: '가져올 첨부 ID(att_...)를 입력하거나 문서 파일을 선택하세요.' })
        return
      }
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
    },
    [openImportedArtifact],
  )

  const runImportByAttachmentId = useCallback(
    async (attachmentId: string, explicitTitle?: string) => {
      const curSession = authSession.peek()
      if (!canManageWorkspaceContent(curSession)) return
      if (importingDocRef.current) return
      const trimmedId = attachmentId.trim()
      if (!trimmedId) {
        setImportNotice({ kind: 'error', message: '가져올 첨부 ID(att_...)를 입력하거나 문서 파일을 선택하세요.' })
        return
      }
      importingDocRef.current = true
      setImportingDoc(true)
      setImportNotice(null)
      try {
        await executeImportByAttachmentId(trimmedId, explicitTitle)
      } finally {
        importingDocRef.current = false
        if (mountedRef.current) setImportingDoc(false)
      }
    },
    [executeImportByAttachmentId],
  )

  const handleImportFileChange = useCallback(
    async (event: SyntheticEvent) => {
      const input = event.target as HTMLInputElement
      const file = input.files?.[0]
      input.value = ''
      if (!file) return
      const curSession = authSession.peek()
      if (!canManageWorkspaceContent(curSession)) return
      if (importingDocRef.current) return
      importingDocRef.current = true
      setImportingDoc(true)
      setImportNotice(null)
      try {
        const uploaded = await uploadAttachment(file, {
          filename: file.name,
          mimeType: 'application/octet-stream',
        })
        if (!mountedRef.current) return
        if (!uploaded.ok) {
          setImportNotice({ kind: 'error', message: `파일 업로드 실패: ${uploaded.error.message}` })
          pushShellToast(uploaded.error.message, 'error')
          return
        }
        const fallbackTitle = importTitle.trim() || file.name.replace(/\.[^.]+$/, '')
        await executeImportByAttachmentId(uploaded.value.attachment_id, fallbackTitle)
      } finally {
        importingDocRef.current = false
        if (mountedRef.current) setImportingDoc(false)
      }
    },
    [importTitle, executeImportByAttachmentId],
  )

  // Importing a document as a draft stays with a wide screen.
  const mobile = isMobileViewport.value
  const readState = html`
    <${ReadState}
      reads=${canListArtifacts
        ? [{ label: '산출물 목록', observation: listObs, late: listLate }]
        : []}
      onReread=${() => reread('manual')}
    />
  `
  const masterPane = html`
    <div ref=${artifactsMasterRef} className="kn-pane-col">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.artifacts)} (${list ? filtered.length : '—'})</h1>

      <div className="kn-filter-bar">
        <div className="list-head-row">
          <input
            ref=${searchInputRef}
            type="search"
            enterKeyHint="search"
            className="kn-input"
            data-shortcut-search="true"
            placeholder="산출물 검색"
            title="제목, 요약, ID에서 찾습니다"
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
            aria-label="산출물 검색"
          />
          ${!mobile && canImportDraft && html`
            <button
              type="button"
              className="btn-ghost"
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
        </div>
        <div className="kn-chips" role="group" aria-label="산출물 형식 필터">
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${formatFilter === 'all'} onClick=${() => setFormatFilter('all')}>
            All <span className="kn-count">${list ? artifacts.length : '—'}</span>
          </button>
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${formatFilter === 'html'} onClick=${() => setFormatFilter('html')}>
            HTML
          </button>
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${formatFilter === 'markdown'} onClick=${() => setFormatFilter('markdown')}>
            Markdown
          </button>
        </div>
      </div>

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
              placeholder="선택: 새 산출물 제목"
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

      ${!canListArtifacts && html`
        <div className="kn-notice kn-notice--info kn-inset" data-testid="artifacts-admin-locked" role="status">
          산출물 목록을 조회하려면 작업 공간 구성원(Worker 또는 Admin) 권한이 필요합니다.
        </div>
      `}
      ${diagnostics.length > 0 && html`
        <div className="kn-notice kn-notice--warn kn-inset">
          읽기 진단 경고 ${diagnostics.length}건
        </div>
      `}
      ${checksUnread && html`
        <div className="kn-notice kn-notice--warn kn-inset" role="status">
          ${checksUnread} 어느 문서를 확인했는지 지금은 알 수 없습니다.
        </div>
      `}

      <${VirtualList}
        navRef=${artifactsListRef}
        selectedKey=${selectedId}
        scrollParent=${isPhoneOnItsSide.value}
        items=${filtered}
        estimateSize=${76}
        height="100%"
        ariaLabel="발행된 산출물 목록"
        keyboardNavigation=${true}
        getItemKey=${(a: PublishedArtifactItem) => a.id}
        empty=${list && html`
          <div className="kn-detail-pad">
            <span className="dtable-absent">${artifacts.length > 0
              ? '조건에 맞는 산출물이 없습니다.'
              : '발행된 산출물이 없습니다.'}</span>
            ${artifacts.length > 0 && (query.trim() !== '' || formatFilter !== 'all') && html`
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  data-testid="artifacts-filter-reset"
                  onClick=${() => {
                    setQuery('')
                    setFormatFilter('all')
                    queueMicrotask(() => {
                      if (searchInputRef.current?.isConnected) searchInputRef.current.focus()
                    })
                  }}
                >
                  ${formatFilter === 'all' ? '검색어 지우기' : '필터 초기화'}
                </button>
              </div>
            `}
          </div>
        `}
        renderItem=${(a: PublishedArtifactItem, index: number) => {
          const checkState = resolveCheckState(a)
          const isChecked = checkState?.kind === 'known' && checkState.check?.checked === true
          return html`
            <button
              type="button"
              className="kn-row-btn"
              data-opens-detail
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
                <span className="kn-row-title" title=${a.title}>${mobile && unsavedEdits.has(a.id) && html`<${UnsavedRowMark} testId=${`row-dirty-${a.id}`} />`}${a.title}</span>
                <div className="kn-row-badges">
                  ${isChecked && html`
                    <span className="kn-badge kn-badge--ok" data-testid=${`artifact-row-checked-${a.id}`} title="확인됨">✓</span>
                  `}
                  <span className=${`kn-badge ${isHtmlFormat(a.format) ? 'kn-badge--info' : 'kn-badge--ok'}`}>
                    ${artifactFormatLabel(a.format)}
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
      ${readState}
    </div>
  `

  const activeCheckState = canManageArtifacts && doc ? resolveCheckState(doc.artifact) : null

  const handleEditorDirtyBlocksChange = useCallback((nextMap: DraftDirtyBlockMap, id: string) => {
    keepArtifactEdits(id, nextMap)
  }, [])

  /** The editor has the draft of the import from here on. The document stays open, listed or not. */
  const handleInitialDraftConsumed = useCallback((id: string) => {
    setImportedById((prev) => {
      const imported = prev[id]
      return imported?.draft === undefined ? prev : { ...prev, [id]: { artifact: imported.artifact } }
    })
  }, [])

  const refreshPublishedList = useCallback(() => {
    if (isEpochCurrent(epoch)) void loadList('manual')
  }, [epoch, loadList])

  const handleEditorPublished = useCallback((newRev: number) => {
    if (!activeEditorId || !mountedRef.current || !isEpochCurrent(epoch)
      || shownRef.current.id !== activeEditorId) return
    handleInitialDraftConsumed(activeEditorId)
    const published = String(newRev)
    // Selecting another revision starts the cancellable document read above.
    // An already-current publication keeps the selection and needs a reread.
    if (shownRef.current.revision === published) rereadShown(activeEditorId)
    else setSelectedRevision(published)
  }, [activeEditorId, epoch, handleInitialDraftConsumed, rereadShown])

  const handleEditorClose = useCallback(() => {
    if (!activeEditorId) return
    if (
      unsavedEdits.has(activeEditorId)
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
    handleInitialDraftConsumed(activeEditorId)
    forgetArtifactEdits(activeEditorId)
    rereadShown(activeEditorId)
  }, [activeEditorId, handleInitialDraftConsumed, unsavedEdits, rereadShown])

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
            initialDraft=${importedById[activeArtifact.id]?.draft}
            onInitialDraftConsumed=${handleInitialDraftConsumed}
            initialDirtyBlocks=${unsavedEdits.get(activeArtifact.id)}
            onDirtyBlocksChange=${handleEditorDirtyBlocksChange}
            onRefreshPublishedList=${refreshPublishedList}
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
                  <span className=${`kn-badge ${isHtmlFormat(doc.artifact.format) ? 'kn-badge--info' : 'kn-badge--ok'}`}>
                    ${artifactFormatLabel(doc.artifact.format)}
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
                  onShare=${reportShare}
                  onReread=${rereadShare}
                />
                ${canManageArtifacts && activeCheckState && activeCheckState.kind === 'known' && html`
                  <button
                    type="button"
                    className=${`kn-check-btn ${activeCheckState.check?.checked ? 'kn-check-btn--checked' : 'btn-ghost'}`}
                    aria-pressed=${activeCheckState.check?.checked ? 'true' : 'false'}
                    disabled=${togglingCheckIds.has(doc.artifact.id)}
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
                <${ArtifactExportMenu}
                  key=${`${doc.artifact.id}-r${doc.artifact.revision}`}
                  artifactId=${doc.artifact.id}
                  revision=${doc.artifact.revision}
                  format=${doc.artifact.format}
                />
                <${PopoverMenu}
                  align="right"
                  triggerLabel="⋯"
                  triggerClassName="btn-ghost"
                  triggerTestId="artifact-detail-actions"
                  popoverTestId="artifact-detail-actions-menu"
                  ariaLabel="산출물 추가 작업"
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

            ${isHtmlFormat(doc.artifact.format)
              ? renderHtmlPreview(doc)
              : html`
                  <article className="kn-md-panel">
                    <${MarkdownContent} text=${doc.content} document onNavigate=${props.onNavigate} />
                  </article>
                `}
          </div>
        `
      : docLoading
        ? html`<div className="kn-detail-pad"><span className="dtable-absent">산출물 본문 불러오는 중…</span></div>`
        : docError
          ? html`
              <div className="kn-detail-pad">
                ${linkedArtifactAbsent && html`<${LinkedItemAbsent} kind="산출물" id=${selectedId} class="kn-notice kn-notice--warn" />`}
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
            ariaLabel="열린 산출물 문서 탭"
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
      masterLabel="산출물 목록"
      detailLabel="산출물 미리보기"
      emptyDetail=${html`<div className="kn-detail-pad"><span className="dtable-absent">HTML 또는 Markdown 산출물을 선택해 미리보세요.</span></div>`}
    />
  `
}
