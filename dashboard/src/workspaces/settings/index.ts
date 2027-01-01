/**
 * The workspace settings: a page for each subject of runtime.toml (`settings-catalog.ts`), next to the pages
 * that connect services, share folders and edit the file itself. Accounts, models and orders are on the Models
 * screen, and the person's own theme is under Account. A page with an address under another menu
 * (`SettingsPageSpec.path`) is drawn there without the settings menu and search.
 *
 * An edit waits in the save bar, which saves it (POST /api/v1/config/patch) against the file that was read: a
 * file that changed meanwhile (409 conflict_cas) is read again first, and the edits stay. The bar can also show
 * what a save changes before it is made (`dry_run`). What came of either opens right above the bar.
 */

import '../../styles/features/settings-surface.css'
import { ChevronDown, ChevronRight } from 'lucide-react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import {
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent,
  type ReactNode,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import {
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  resourceCache,
  sessionEpoch,
} from '../../core'
import { useFollowedReads } from '../../core/followed-reads'
import { NAV_TRUNK_COPY, currentUiLang, resolveCopy } from '../../lib/copy'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ROUTE, RUNTIME_TOML_PATH, sharedStoragePath } from '../../routes/paths'
import { SETTINGS_MEMBER_PAGES, navigate } from '../../routes/router'
import { EmptyState, ErrorState, LoadingState } from '../../components/common/feedback-state'
import { extractCommandTrigger } from '../../components/primitives/command-search'
import { SettingsCategoryNav, type CategoryChoice } from './settings-category-nav'
import { ReadAgain } from '../../components/common/read-state'
import {
  filterSlashCommands,
  slashOptionId,
  SlashCommandMenu,
  type SlashCommandItem,
} from '../../components/primitives/slash-command-menu'
import { SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import {
  isConfigDraftRejection,
  patchOpForField,
  postConfigPatchApi,
  type ConfigFieldSpec as ConfigField,
  type ConfigPatchChange,
  type ConfigPatchResult,
  type ConfigSchemaData,
} from '../../api/config-schema'
import type { WorkspaceViewProps } from '../types'
import { ConnectorsPanel } from './connectors-panel'
import { SharedStoragePanel } from './shared-storage-panel'
import { isOff, switchOf } from './settings-switches'
import {
  SCREENS_OF_OTHER_MENUS, SETTINGS_PAGES, settingsGroupTitle, settingsPageOf, settingsPagePath, type SettingsPageId,
} from './settings-catalog'
import { type FieldDraft, forgetStagedEdits, type StagedEdits, stagedEdits, updateStagedEdits } from './settings-drafts'
import { revertButtonId, SettingsFieldRow } from './settings-field-row'
import { isChanged, isDotKeyQuery } from './settings-field-state'
import { placeSettings, type SettingsSection } from './settings-places'
import { useConfigActionFocus } from './use-config-action-focus'
import { useCopyConfigKey } from './use-copy-config-key'
import { ChangeCards, changeValueText, fieldChanges, ReloadPill } from './settings-change-preview'
import { SettingsExportPanel } from './settings-export-panel'
import { SettingsImportPanel } from './settings-import-panel'
import { WorkflowPanel } from './workflow-panel'
import { sayWhenEditsApply, SettingsSaveBar, whenASaveApplies, whenEditsApply, type EditNotice } from './settings-save-bar'
import { SaveDock, SavePreview } from './settings-save-dock'
import { besideSearchOrder, rowShowing } from './settings-search-order'
import { SettingsHome } from './settings-summary'
import type { TypedNumber } from './settings-number-input'
import './settings-fields.css'
import { announceRuntimeTomlWritten } from '../../lib/runtime-toml-source-generation'
import { wordsFound, wordsOf } from '../../lib/match-words'
import { ReposTab } from '../infra/repos-tab'
import { GraphqlHivePanel } from '../runtime/graphql-hive-status-card'
import { loadGraphqlHiveStatus, readGraphqlHiveStatus } from '../runtime/graphql-hive-status-read'
import { PresetsTab } from '../runtime/presets-tab'
import { PromptsTab } from '../runtime/prompts-tab'
import { RuntimeConfigTab } from '../runtime/runtime-config-tab'
import { loadRuntimeSettings, RUNTIME_SETTINGS_KEY, RUNTIME_TARGET, SETTINGS_READS } from './runtime-settings'

const HOME_ID = 'home'
const HOME_TITLE = '한눈에 보기'

/** Pages that list no setting of runtime.toml, so they wait for none. */
const PAGES_WITHOUT_FIELDS: ReadonlySet<SettingsPageId | null> = new Set(['storage', 'prompts', 'presets', 'workflow', 'file'])
/** Pages that hold more than settings: cards, lists or an editor of their own. */
const PAGES_WITH_A_PANEL: ReadonlySet<SettingsPageId> = new Set(['connectors', 'storage', 'repositories', 'prompts', 'presets', 'workflow', 'file'])

function memberPage(id: string) {
  return SETTINGS_MEMBER_PAGES.find((page) => page.subroute === id)
}

function addressOfPage(id: string): string {
  switch (id) {
    case HOME_ID: return ROUTE.settings
    case 'storage': return sharedStoragePath()
    case 'file': return RUNTIME_TOML_PATH
    default: {
      const page = SETTINGS_PAGES.find((spec) => spec.id === id)
      if (page !== undefined) return memberPage(id)?.path ?? settingsPagePath(page.id)
      return SCREENS_OF_OTHER_MENUS.find((screen) => screen.id === id)?.path ?? ROUTE.settings
    }
  }
}

function sameValue(a: unknown, b: unknown): boolean {
  return JSON.stringify(a) === JSON.stringify(b)
}

/** The change writes the value the field already has. A secret never says what it has, and under a variable the file
 *  may hold another value. */
function changesNothing(field: ConfigField, change: ConfigPatchChange): boolean {
  return change.op !== 'remove' && !field.secret && field.provenance !== 'env_override' && sameValue(change.value, field.current_value)
}

interface ConfigPreview {
  readonly sha256: string
  readonly changes: readonly ConfigPatchChange[]
  readonly result: ConfigPatchResult
}

export function SettingsWorkspace(props: WorkspaceViewProps) {
  const uiLang = currentUiLang()
  const session = authSession.value
  const epoch = sessionEpoch.value
  const adminLocked = !canAccessAdmin(session)

  const schemaObs = resourceCache.observe<ConfigSchemaData>(RUNTIME_SETTINGS_KEY).value
  const routeQuery = props.route.query
  const pageId = settingsPageOf(props.route)?.id ?? null
  // Under the Models menu a page has neither the menu nor the search of the settings beside it.
  const isUnderModels = props.route.workspace === 'models'

  // What is typed belongs to the page it was typed on, so another page starts with an empty box.
  // An address may carry the words of a search. It speaks until a person types, and its words leave with it: the way
  // back to an address without them clears the box, where typed words stay. Only an admin has the box.
  const asked = adminLocked || isUnderModels ? '' : routeQuery.q ?? ''
  const [search, setSearch] = useState<{ readonly page: SettingsPageId | null; readonly text: string }>({ page: pageId, text: asked })
  const [lastAsked, setLastAsked] = useState(asked)
  if (lastAsked !== asked) {
    setLastAsked(asked)
    if (asked !== '' || search.text === lastAsked) setSearch({ page: pageId, text: asked })
  }
  const searchQuery = search.page === pageId ? search.text : ''
  const setSearchQuery = (text: string) => {
    setSearch({ page: pageId, text })
    if (asked !== '') navigate(addressOfPage(pageId ?? HOME_ID), { replace: true })
  }
  const [showKeyPaths, setShowKeyPaths] = useState<boolean>(false)
  const { copiedKey, copyConfigKey } = useCopyConfigKey()
  // Sections a person opened or closed, by page and section.
  const [toggled, setToggled] = useState<Readonly<Record<string, boolean>>>({})
  const [slashIndex, setSlashIndex] = useState<number>(0)
  const [slashDismissed, setSlashDismissed] = useState<boolean>(false)
  const slashMenuId = useId()
  const pageHeading = useRef<HTMLHeadingElement>(null)
  /** The page whose heading takes the focus once it is drawn. */
  const toHeading = useRef<string | null>(null)
  useLayoutEffect(() => {
    if (toHeading.current !== (pageId ?? HOME_ID)) return
    toHeading.current = null
    pageHeading.current?.focus()
  }, [pageId, search])

  // A control to focus once its page draws it. The page of an address is drawn a moment after the address moves.
  const pendingFocus = useRef<{ readonly page: SettingsPageId | null; readonly id: string } | null>(null)
  const { onNavigate } = props
  const selectPage = useCallback((id: string) => {
    pendingFocus.current = null
    setSearch({ page: null, text: '' })
    onNavigate(addressOfPage(id))
  }, [onNavigate])
  // The setting a link named. It is drawn even while its switch is off.
  const [linked, setLinked] = useState<string | null>(null)
  // What was pressed goes away with the page it stood on: a command with the search box, the front page's list, the menu
  // on the way to the front page. The heading of the page it opens takes the focus.
  const openAtHeading = useCallback((id: string) => {
    pendingFocus.current = null
    setSearch({ page: null, text: '' })
    toHeading.current = id
    onNavigate(addressOfPage(id))
  }, [onNavigate])

  // Kept outside this component, so another screen and back finds the edits.
  const staged = stagedEdits()
  // What the save bar took out. One press puts it back until the next save.
  const [dropped, setDropped] = useState<StagedEdits | null>(null)
  const [preview, setPreview] = useState<ConfigPreview | null>(null)
  const [applyResult, setApplyResult] = useState<ConfigPatchResult | null>(null)
  const [casConflict, setCasConflict] = useState(false)
  const [failure, setFailure] = useState<{ message: string; changes?: readonly ConfigPatchChange[] } | null>(null)
  const [busy, setBusy] = useState<'preview' | 'apply' | null>(null)
  const busyRef = useRef<'preview' | 'apply' | null>(null)
  const previewPanelId = useId()
  const { rememberSubmitter, resultRef, errorRef } = useConfigActionFocus(busy !== null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const loadSchema = (reason: 'mount' | 'manual' = 'mount') => {
    if (!canAccessAdmin(authSession.peek())) return Promise.resolve()
    return loadRuntimeSettings(reason)
  }

  // Another session or admin state starts with no preview, receipt or banner. Reset while rendering, as
  // react.dev ("Adjusting some state when a prop changes") shows: an effect would draw the old banner once.
  const [shownScope, setShownScope] = useState({ epoch, adminLocked })
  if (shownScope.epoch !== epoch || shownScope.adminLocked !== adminLocked) {
    setShownScope({ epoch, adminLocked })
    setPreview(null)
    setApplyResult(null)
    setCasConflict(false)
    setFailure(null)
    setBusy(null)
    setDropped(null)
  }

  useEffect(() => {
    busyRef.current = null
    if (!adminLocked) void loadSchema('mount')
  }, [epoch, adminLocked])
  // A save of this screen reads the file itself once it is answered.
  useFollowedReads(SETTINGS_READS, () => { if (busy !== 'apply') void loadSchema('mount') })

  const schemaData = schemaObs.kind === 'value' ? schemaObs.data : null

  const pages = useMemo(() => {
    const placed = placeSettings(schemaData?.categories ?? [], uiLang)
    return adminLocked ? placed.filter((page) => memberPage(page.id) !== undefined) : placed
  }, [schemaData, uiLang, adminLocked])
  const elsewhere = useMemo(() => adminLocked ? [] : SCREENS_OF_OTHER_MENUS.map(({ id, path, title, about }) => ({
    id,
    title: resolveCopy(title, uiLang),
    about: resolveCopy(about, uiLang),
    group: resolveCopy(settingsGroupTitle('elsewhere')!, uiLang),
    href: `#${path}`,
    fields: [],
  })), [uiLang, adminLocked])
  const allFields = useMemo(() => pages.flatMap((page) => page.fields), [pages])
  const fieldOf = (fullKey: string) => allFields.find((field) => field.full_key === fullKey)

  const drafts = useMemo(() => Object.values(staged).map(({ draft }) => draft), [staged])
  // Edits wait across visits, and the file can change under them. The save bar names an edit whose setting is gone,
  // which no field is left to undo, and one whose value somebody else changed.
  const editNotices = useMemo<readonly EditNotice[]>(() => {
    if (!schemaData) return []
    const byKey = new Map(allFields.map((field) => [field.full_key, field]))
    return Object.entries(staged).flatMap(([key, { draft, from }]): EditNotice[] => {
      const field = byKey.get(key)
      if (field === undefined) return [{ key, name: key, text: '목록에서 사라진 설정입니다. 저장하면 파일에 다시 씁니다.' }]
      if (sameValue(from, field.current_value)) return []
      const after = draft.op === 'remove' ? field.default_value : draft.value
      return [{
        key,
        name: field.label || field.key,
        text: `고치는 사이 파일의 값이 바뀌었습니다: ${changeValueText(field, from)} → ${changeValueText(field, field.current_value)}. 저장하면: ${changeValueText(field, after)}`,
      }]
    })
  }, [schemaData, allFields, staged])
  const hasInvalidNumber = drafts.some((draft) => draft.op === 'invalid_number')
  const stagedList = useMemo(() => drafts.filter((draft) => draft.op !== 'invalid_number'), [drafts])
  const previewChanges = useMemo(() => {
    const changes: Record<string, ConfigPatchChange> = {}
    for (const [fullKey, { draft }] of Object.entries(staged)) {
      if (draft.op !== 'invalid_number') changes[fullKey] = draft
    }
    return fieldChanges(allFields, changes)
  }, [staged, allFields])
  // Null while one of the edits cannot be saved or is no longer a known setting.
  const editsApply = previewChanges.length === drafts.length ? whenEditsApply(previewChanges) : null
  const errorBanner = !failure?.changes || failure.changes === stagedList ? failure?.message : null
  const stagedCount = stagedList.length
  const dryRunResult = preview && !hasInvalidNumber && preview.changes === stagedList
    && preview.sha256 === schemaData?.file_sha256
    ? preview.result : null

  const activePage = pages.find((page) => page.id === pageId) ?? null
  const readsFields = !PAGES_WITHOUT_FIELDS.has(pageId)

  const slashTrigger = useMemo(
    () => extractCommandTrigger(searchQuery, searchQuery.length, ['/']),
    [searchQuery],
  )
  const isSlashMode = slashTrigger !== null && slashTrigger.start === 0
  const effectiveSearchQuery = isSlashMode ? '' : searchQuery.trim()
  const keyPathsVisible = showKeyPaths || isDotKeyQuery(effectiveSearchQuery)

  // A search reaches every field, still under the name of its page and section.
  // A setting whose switch is off changes nothing, so the page leaves it out and its switch says how many wait.
  // One a person is editing stays, and a search finds every one of them.
  const sleeping = useMemo<ReadonlyMap<string, string>>(() => {
    const byKey = new Map((activePage?.fields ?? []).map((field) => [field.full_key, field]))
    const valueNow = (field: ConfigField) => {
      const draft = staged[field.full_key]?.draft
      if (draft === undefined || draft.op === 'invalid_number') return field.current_value
      return draft.op === 'remove' ? field.default_value : draft.value
    }
    const switchOff = (field: ConfigField): string | null => {
      const governing = byKey.get(switchOf(field) ?? '')
      if (governing === undefined) return null
      return isOff(valueNow(governing)) ? governing.full_key : switchOff(governing)
    }
    return new Map([...byKey.values()].flatMap((field): [string, string][] => {
      const off = field.full_key in staged || field.full_key === linked ? null : switchOff(field)
      return off === null ? [] : [[field.full_key, off]]
    }))
  }, [activePage, staged, linked])
  // A search shows what holds the most of its words: a person seldom types the exact words of a row.
  // What a panel holds is not searched, so its page is found by its name and by what it says of itself.
  const found = useMemo(() => {
    const words = wordsOf(effectiveSearchQuery)
    const byName = (page: { readonly id: string; readonly title: string; readonly about: string }) =>
      ({ id: page.id, count: wordsFound(words, [page.title, page.about]) })
    const rows = [...elsewhere.map(byName), ...pages.flatMap((page) => [
      ...(PAGES_WITH_A_PANEL.has(page.id) ? [byName(page)] : []),
      ...page.sections.flatMap((section) => section.fields.map((field) => ({
        id: field.full_key,
        // A key also matches with spaces between its words, as the server writes it in English.
        count: wordsFound(words, [field.full_key, field.key.replace(/[_-]/g, ' '), field.label, field.description, page.title, section.title]),
      }))),
    ])]
    const most = Math.max(0, ...rows.map((row) => row.count))
    return {
      ids: new Set(rows.filter((row) => row.count > 0 && row.count === most).map((row) => row.id)),
      isNear: most > 0 && most < words.length,
    }
  }, [pages, elsewhere, effectiveSearchQuery])
  const shownSections = useMemo<readonly (SettingsSection & { readonly key: string })[]>(() => {
    if (effectiveSearchQuery === '') {
      return (activePage?.sections ?? []).map((section) => ({
        ...section,
        key: `${activePage!.id}/${section.id}`,
        fields: besideSearchOrder(section.fields).filter((field) => !sleeping.has(field.full_key)),
      })).filter((section) => section.fields.length > 0)
    }
    return pages.flatMap((page) => page.sections.map((section) => {
      const title = `${page.title} · ${section.title}`
      return {
        ...section,
        key: `${page.id}/${section.id}`,
        title,
        fields: besideSearchOrder(section.fields.filter((field) => found.ids.has(field.full_key))),
      }
    })).filter((section) => section.fields.length > 0)
  }, [pages, activePage, effectiveSearchQuery, found, sleeping])
  const shownCount = [...pages, ...elsewhere].filter((page) => found.ids.has(page.id)).length + shownSections.reduce((count, section) => count + section.fields.length, 0)
  // The section the address names.
  const linkedSection = shownSections.find((section) => section.id === routeQuery.open)?.key
  // A closed section opens by itself while a link names it or it holds a changed value or an edit.
  const isSectionOpen = (section: SettingsSection & { readonly key: string }) => effectiveSearchQuery !== ''
    || (toggled[section.key] ?? (!section.closed || section.key === linkedSection || section.fields.some((field) => isChanged(field) || field.full_key in staged)))
  const openFields = shownSections.filter(isSectionOpen).flatMap((section) => section.fields)
  // The save bar says when a save applies. Where that is at once for all that is shown, no row says it again.
  const isAllAtOnce = openFields.every((field) => !field.writable || field.reload_scope === 'hot_reload')

  const fieldsRef = useRef<HTMLDivElement>(null)
  const searchRef = useRef<HTMLInputElement>(null)
  const fieldPrefix = useId()
  const fieldId = (key: string) => `${fieldPrefix}-${encodeURIComponent(key)}`
  useLayoutEffect(() => {
    if (pendingFocus.current === null || pendingFocus.current.page !== pageId) return
    const { id } = pendingFocus.current
    pendingFocus.current = null
    // A read-only control cannot take focus; the field list takes it so
    // focus does not fall back to the page.
    const control = document.getElementById(id)
    if (control && !control.matches(':disabled')) control.focus()
    else fieldsRef.current?.focus()
  }, [staged, shownSections, toggled, pageId])

  // The address moves the page once. A search hides and shows the section again, and typing must stay in its box.
  const movedTo = useRef<string | null>(null)
  useLayoutEffect(() => {
    if (routeQuery.open === undefined) movedTo.current = null
    if (linkedSection === undefined || movedTo.current === linkedSection) return
    movedTo.current = linkedSection
    const section = fieldsRef.current?.querySelector<HTMLElement>(`[data-section="${CSS.escape(linkedSection)}"]`)
    section?.scrollIntoView({ block: 'start' })
    section?.querySelector<HTMLElement>('.set-section-toggle')?.focus({ preventScroll: true })
  }, [linkedSection, routeQuery.open])

  const invalidFields = hasInvalidNumber
    ? allFields.filter((field) => staged[field.full_key]?.draft.op === 'invalid_number')
    : []

  // The section opens even where the person closed it, so the field is drawn once the page opens.
  const openField = (id: SettingsPageId, fullKey: string) => {
    selectPage(id)
    setLinked(fullKey)
    const section = pages.find((page) => page.id === id)?.sections
      .find((entry) => entry.fields.some((field) => field.full_key === fullKey))
    pendingFocus.current = { page: id, id: fieldId(section ? rowShowing(fullKey, section.fields) : fullKey) }
    if (section) setToggled((prev) => ({ ...prev, [`${id}/${section.id}`]: true }))
  }

  const focusInvalid = (key: string) => {
    const current = document.getElementById(fieldId(key))
    if (current) current.focus()
    else {
      const page = pages.find((entry) => entry.fields.some((field) => field.full_key === key))
      if (page) openField(page.id, key)
    }
  }

  const stageDraft = (field: ConfigField, draft: FieldDraft) => {
    updateStagedEdits((prev) => {
      const waiting = prev[field.full_key]
      return { ...prev, [field.full_key]: { draft, from: waiting ? waiting.from : field.current_value } }
    })
    setPreview(null)
    setApplyResult(null)
  }

  const dropDraft = (fullKey: string) => {
    updateStagedEdits((prev) => {
      const next = { ...prev }
      delete next[fullKey]
      return next
    })
    setPreview(null)
  }

  const stageFieldChange = (field: ConfigField, nextValue: unknown, remove = false) => {
    const change = patchOpForField(field, nextValue, remove)
    if (change && changesNothing(field, change)) {
      dropDraft(field.full_key)
      return
    }
    // The pressed 「기본값 복원」 leaves with the control; the way back takes focus.
    if (remove) pendingFocus.current = { page: pageId, id: revertButtonId(fieldId(field.full_key)) }
    stageDraft(field, change ?? { op: 'invalid_number', value: String(nextValue ?? ''), scale: null })
  }

  // A number typed in a picked unit passes the same check as any other. Text
  // it makes no number from keeps the unit it was typed in.
  const stageTypedNumber = (field: ConfigField, typed: TypedNumber) => {
    const change = typed.stored === null ? null : patchOpForField(field, typed.stored)
    if (change && changesNothing(field, change)) {
      dropDraft(field.full_key)
      return
    }
    stageDraft(field, change ?? { op: 'invalid_number', value: typed.text, scale: typed.scale })
  }

  const unstageField = (fullKey: string, focus?: 'stays') => {
    if (focus === undefined) pendingFocus.current = { page: pageId, id: fieldId(fullKey) }
    dropDraft(fullKey)
  }

  const handlePreviewDiff = async () => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!schemaData || hasInvalidNumber || stagedList.length === 0 || busyRef.current !== null) return
    const startEpoch = currentSessionEpoch()
    busyRef.current = 'preview'
    setBusy('preview')
    setPreview(null)
    setFailure(null)
    setCasConflict(false)
    setApplyResult(null)
    try {
      const res = await postConfigPatchApi({
        target: RUNTIME_TARGET,
        expectedSha256: schemaData.file_sha256,
        dryRun: true,
        changes: stagedList,
      })
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return

      if (!res.ok) {
        if (res.error.kind === 'conflict_cas') {
          setCasConflict(true)
        } else {
          setFailure({
            message: `바뀌는 것을 확인하지 못했습니다 · ${res.error.message}`,
            changes: isConfigDraftRejection(res.error) ? stagedList : undefined,
          })
        }
        return
      }
      setPreview({
        sha256: schemaData.file_sha256,
        changes: stagedList,
        result: res.value,
      })
    } finally {
      if (isEpochCurrent(startEpoch)) {
        busyRef.current = null
        if (mountedRef.current) setBusy(null)
      }
    }
  }

  const handleSave = async () => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!schemaData || hasInvalidNumber || stagedList.length === 0 || busyRef.current !== null) return
    const startEpoch = currentSessionEpoch()
    // The drafts this save writes, by identity: an edit made while it runs
    // (after leaving and coming back) is a new draft and keeps waiting.
    const sent = new Set<FieldDraft>(stagedList)
    busyRef.current = 'apply'
    setBusy('apply')
    setDropped(null)
    setFailure(null)
    setCasConflict(false)
    setApplyResult(null)
    try {
      const res = await postConfigPatchApi({
        target: RUNTIME_TARGET,
        expectedSha256: schemaData.file_sha256,
        dryRun: false,
        changes: stagedList,
      })
      // The written edits stop waiting even when this screen has gone: they
      // are in the file now, and coming back must not offer them again.
      if (res.ok && isEpochCurrent(startEpoch)) {
        updateStagedEdits((prev) =>
          Object.fromEntries(Object.entries(prev).filter(([, { draft }]) => !sent.has(draft))))
      }
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return

      if (!res.ok) {
        // Somebody else's save was not read while this one ran.
        void loadSchema('mount')
        if (res.error.kind === 'conflict_cas') {
          setCasConflict(true)
        } else {
          setFailure({
            message: `저장하지 못했습니다 · ${res.error.message}`,
            changes: isConfigDraftRejection(res.error) ? stagedList : undefined,
          })
        }
        return
      }

      // A runtime.toml commit makes every base read of it old, such as the
      // text open in the raw editor.
      announceRuntimeTomlWritten()
      setApplyResult(res.value)
      setPreview(null)
      // The next save is checked against the file this one wrote, so it waits for that to be read.
      await loadSchema('manual')
    } finally {
      if (isEpochCurrent(startEpoch)) {
        busyRef.current = null
        if (mountedRef.current) setBusy(null)
      }
    }
  }

  const handleReloadAfterConflict = () => {
    setCasConflict(false)
    setPreview(null)
    setFailure(null)
    void loadSchema('manual')
  }

  // A file made while a save is on its way could hold either side of it.
  const openSettingsExport = () => {
    if (busy !== null) return
    props.onInspect({
      title: '설정 내보내기',
      kind: 'settings_export',
      render: () => html`<${SettingsExportPanel} />`,
    })
  }

  const openSettingsImport = () => {
    if (busy !== null) return
    props.onInspect({
      title: '설정 들여오기',
      kind: 'settings_import',
      render: () => html`<${SettingsImportPanel} />`,
    })
  }

  const handlePreviewDiffRef = useRef(handlePreviewDiff)
  handlePreviewDiffRef.current = handlePreviewDiff
  const openSettingsExportRef = useRef(openSettingsExport)
  openSettingsExportRef.current = openSettingsExport
  const openSettingsImportRef = useRef(openSettingsImport)
  openSettingsImportRef.current = openSettingsImport

  const slashItems = useMemo<readonly SlashCommandItem[]>(() => {
    const navItems: SlashCommandItem[] = [
      { id: HOME_ID, title: HOME_TITLE },
      ...pages,
    ].map((page) => ({
      id: `page:${page.id}`,
      label: `/${page.id}`,
      description: page.title,
      category: 'Pages',
      keywords: [page.title, ...(page.id === 'file' ? ['toml', 'runtime.toml', '원문'] : memberPage(page.id)?.keywords ?? [])],
      onSelect: () => openAtHeading(page.id),
    }))
    const actionItems: SlashCommandItem[] = [
      {
        id: 'action:keys',
        label: '/keys',
        description: showKeyPaths ? '키 경로 숨기기' : '키 경로 표시',
        category: 'Actions',
        keywords: ['key', 'path', 'dot', '키', '경로'],
        onSelect: () => {
          setShowKeyPaths((v) => !v)
          setSearchQuery('')
        },
      },
      {
        id: 'action:diff',
        label: '/diff',
        description: '저장하면 바뀌는 것 보기',
        category: 'Actions',
        keywords: ['preview', 'diff', '미리보기'],
        disabled: stagedCount === 0 || hasInvalidNumber || busy !== null || !schemaData,
        onSelect: () => {
          setSearchQuery('')
          void handlePreviewDiffRef.current()
        },
      },
    ]
    if (!adminLocked) {
      actionItems.push({
        id: 'action:export',
        label: '/export',
        description: '설정 내보내기',
        category: 'Actions',
        keywords: ['export', 'json', '내보내기', '이전'],
        disabled: busy !== null,
        onSelect: () => {
          setSearchQuery('')
          openSettingsExportRef.current()
        },
      }, {
        id: 'action:import',
        label: '/import',
        description: '설정 들여오기',
        category: 'Actions',
        keywords: ['import', 'json', '들여오기', '가져오기', '이전'],
        disabled: busy !== null,
        onSelect: () => {
          setSearchQuery('')
          openSettingsImportRef.current()
        },
      })
    }
    return [...navItems, ...actionItems]
  }, [pages, stagedCount, hasInvalidNumber, busy, schemaData, openAtHeading, adminLocked, showKeyPaths])

  const slashOpen = isSlashMode && !slashDismissed
  const slashMatches = useMemo(
    () => (slashOpen ? filterSlashCommands(slashItems, slashTrigger?.query ?? '') : []),
    [slashOpen, slashItems, slashTrigger?.query],
  )

  const activeSlashIndex = Math.min(slashIndex, slashMatches.length - 1)
  const listedPages = useMemo(() => pages.map((page) => ({
    ...page,
    href: `#${addressOfPage(page.id)}`,
    edited: page.fields.filter((field) => field.full_key in staged).length,
  })), [pages, staged])
  const pageChoices = useMemo<readonly CategoryChoice[]>(() => [
    { id: HOME_ID, label: HOME_TITLE, href: `#${ROUTE.settings}`, group: null },
    ...listedPages.map(({ id, title, href, edited, group }) => ({ id, label: title, href, edited, group })),
  ], [listedPages])
  const foundPages = [...listedPages, ...elsewhere].filter((page) => found.ids.has(page.id)).map((page) => ({ ...page, group: null, fields: [] }))

  const renderField = (field: ConfigField, reloadOnHeading: boolean): ReactNode => html`
    <${SettingsFieldRow}
      key=${field.full_key}
      id=${fieldId(field.full_key)}
      field=${field}
      draft=${staged[field.full_key]?.draft}
      showKey=${keyPathsVisible}
      reloadOnHeading=${reloadOnHeading}
      copied=${copiedKey === field.full_key}
      saving=${busy === 'apply'}
      fieldOf=${fieldOf}
      rowOf=${(fullKey: string) => {
        const other = fieldOf(fullKey)
        return other === undefined ? null : renderField(other, reloadOnHeading)
      }}
      wakes=${effectiveSearchQuery === '' ? [...sleeping.values()].filter((key) => key === field.full_key).length : 0}
      onCopyKey=${(fullKey: string) => void copyConfigKey(fullKey)}
      onChange=${stageFieldChange}
      onTypedNumber=${stageTypedNumber}
      onRevert=${unstageField}
    />
  `

  const renderSection = (section: SettingsSection & { readonly key: string }) => {
    const open = isSectionOpen(section)
    const Chevron = open ? ChevronDown : ChevronRight
    const headingId = `${fieldPrefix}-section-${encodeURIComponent(section.key)}`
    // Rows that all apply at the same moment say it once, beside their heading.
    const [first, ...rest] = section.fields
    const sharedReload = first !== undefined && first.reload_scope !== 'restart_required'
      && rest.length > 0 && rest.every((field) => field.reload_scope === first.reload_scope)
      ? first.reload_scope
      : null
    return html`
      <section key=${section.key} className=${`set-section${section.closed && effectiveSearchQuery === '' ? ' is-closing' : ''}`} aria-labelledby=${headingId} data-section=${section.key}>
        <div className="set-section-head">
          <h3 id=${headingId}>
            ${section.closed && effectiveSearchQuery === ''
              ? html`
                <button type="button" className="set-section-toggle" aria-expanded=${open ? 'true' : 'false'}
                  onClick=${() => setToggled((prev) => ({ ...prev, [section.key]: !open }))}>
                  <${Chevron} size=${14} aria-hidden="true" />
                  <span>${section.title}</span>
                  <span className="tnum set-section-count">설정 ${section.fields.length}개</span>
                </button>
              `
              : section.title}
          </h3>
          ${open && !isAllAtOnce && sharedReload !== null && html`<${ReloadPill} scope=${sharedReload} />`}
        </div>
        ${open && section.note !== null && html`<div className="set-field-desc set-section-note"><${MarkdownContent} text=${section.note} /></div>`}
        ${open && section.fields.map((field) => renderField(field, isAllAtOnce || sharedReload !== null))}
      </section>
    `
  }

  const onSearchKeyDown = (event: ReactKeyboardEvent) => {
    if (!isUnmodifiedKeyDown(event)) return
    if (!slashOpen) {
      if (isSlashMode && event.key === 'ArrowDown') {
        event.preventDefault()
        setSlashDismissed(false)
      }
      return
    }
    if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      event.nativeEvent.stopPropagation()
      setSlashDismissed(true)
      return
    }
    if (slashMatches.length === 0) return
    if (event.key === 'ArrowDown') {
      event.preventDefault()
      setSlashIndex((idx) => (idx + 1) % slashMatches.length)
      return
    }
    if (event.key === 'ArrowUp') {
      event.preventDefault()
      setSlashIndex((idx) => (idx - 1 + slashMatches.length) % slashMatches.length)
      return
    }
    if (event.key === 'Enter') {
      const active = slashMatches[activeSlashIndex]
      if (active && !active.item.disabled) {
        event.preventDefault()
        active.item.onSelect()
      }
    }
  }

  const shellRef = useRef<HTMLDivElement>(null)
  const { size: navWidth, setSize: setNavWidth } = useSplitSize({
    id: 'settings-nav',
    defaultSize: 220,
    min: 180,
    max: 360,
  })

  const searching = effectiveSearchQuery !== ''
  const Heading = isUnderModels ? 'h1' : 'h2'
  const heading = (text: string, shown: boolean) => html`<${Heading} ref=${shown ? pageHeading : undefined} tabIndex=${-1}>${text}<//>`
  const pageTitle = heading(activePage?.title ?? HOME_TITLE, !searching)
  const keyPathToggle = html`
    <button
      type="button"
      className="btn-ghost btn-sm set-key-path-toggle"
      aria-pressed=${showKeyPaths ? 'true' : 'false'}
      data-testid="settings-toggle-key-paths"
      title="각 설정이 runtime.toml에 적히는 이름을 함께 보여 줍니다."
      onClick=${() => setShowKeyPaths((v) => !v)}
    >
      설정 파일의 키 이름 보기
    </button>
  `
  // A list beside what is picked from it, as tall as the window.
  const fillsWindow = pageId === 'prompts' || pageId === 'presets'
  // These draw the heading themselves and have a search of their own.
  const ownsHead = pageId === 'repositories' || fillsWindow
  // Hive is one more place records go to. Its settings are written in the file alone, and this says how it goes.
  const showsHive = pageId === 'records' && !searching && !adminLocked
  // A file carries the settings of every page, so it stands only where all of them are looked at.
  const wholeSettings = pageId === null || pageId === 'file'
  // The front page lists every page itself, with what each one holds.
  const isFront = pageId === null
  const hasMenu = !isFront && !isUnderModels
  // The reads this page draws. One that fails is offered again beside the heading.
  const reads = [...(readsFields || searching ? [schemaObs] : []), ...(showsHive ? [readGraphqlHiveStatus()] : [])]
  const showsKeys = searching || openFields.length > 0 || (isFront && allFields.some(isChanged))
  const linkedRepoLocation = routeQuery.repo || routeQuery.path
    ? {
        repo: routeQuery.repo,
        path: routeQuery.path,
        line: routeQuery.line,
        memo: routeQuery.memo,
      }
    : undefined
  const panel = pageId === 'repositories' ? html`
      <${ReposTab} title=${pageTitle} actions=${openFields.length > 0 && !searching && keyPathToggle}
        linkedLocation=${linkedRepoLocation}
        onRefresh=${() => loadSchema('manual')} onInspect=${props.onInspect} />`
    : pageId === 'prompts' ? html`
        <${PromptsTab} key=${routeQuery.prompt ?? ''} title=${pageTitle} linkedPrompt=${routeQuery.prompt} />
      `
    : pageId === 'presets' ? html`<${PresetsTab} title=${pageTitle} />`
      : pageId === 'connectors' ? html`
        <${ConnectorsPanel}
          connector=${routeQuery.connector}
          keeper=${routeQuery.keeper}
          onNavigate=${props.onNavigate}
        />`
        : pageId === 'storage' ? html`<${SharedStoragePanel} keeper=${routeQuery.keeper} />`
          : pageId === 'workflow' && !adminLocked ? html`<${WorkflowPanel} key=${epoch} />`
          : pageId === 'file' ? html`
            <div className="set-card-b" data-testid="settings-file-panel">
              <${RuntimeConfigTab} />
            </div>` : null

  return html`
    <div
      ref=${shellRef}
      className="set-shell"
      data-fill=${!searching && fillsWindow ? 'true' : undefined}
      data-testid="settings-workspace"
      data-resizable=${hasMenu ? 'true' : undefined}
      data-alone=${isUnderModels ? 'true' : undefined}
      data-front=${isFront ? 'true' : undefined}
      style=${{ '--set-nav-w': `${navWidth}px` }}
    >
      ${!isUnderModels && html`<header className="ov-head set-full">
        <h1>${resolveCopy(NAV_TRUNK_COPY.settings, uiLang)}</h1>
        ${!adminLocked && html`
        <div className="set-head-actions">
          <div className="set-search-wrap">
            <input
              ref=${searchRef}
              type="search"
              enterKeyHint="search"
              role="combobox"
              data-shortcut-search=${ownsHead && !searching ? undefined : 'true'}
              className="ap-input set-search"
              aria-label="설정 찾기"
              aria-autocomplete="list"
              aria-haspopup="listbox"
              aria-controls=${slashOpen ? slashMenuId : undefined}
              aria-activedescendant=${activeSlashIndex >= 0 ? slashOptionId(slashMenuId, activeSlashIndex) : undefined}
              aria-expanded=${slashOpen ? 'true' : 'false'}
              placeholder="설정 찾기 또는 /명령…"
              value=${searchQuery}
              onInput=${(e: SyntheticEvent) => {
                setSearchQuery((e.target as HTMLInputElement).value)
                setSlashIndex(0)
                setSlashDismissed(false)
              }}
              onBlur=${() => setSlashDismissed(true)}
              onKeyDown=${onSearchKeyDown}
            />
            <${SlashCommandMenu}
              id=${slashMenuId}
              items=${slashItems}
              query=${slashTrigger?.query ?? ''}
              open=${slashOpen}
              activeIndex=${activeSlashIndex}
              onActiveIndexChange=${setSlashIndex}
              ariaLabel="설정 빠른 명령"
              testId="settings-slash-menu"
            />
          </div>
          ${wholeSettings && html`
            <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${openSettingsExport}>
              설정 내보내기
            </button>
            <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${openSettingsImport}>
              설정 들여오기
            </button>
          `}
        </div>
        `}
      </header>`}

      ${invalidFields.length > 0 && html`
        <div className="set-full set-invalid-fields">
          <span>숫자 입력을 확인하세요.</span>
          ${invalidFields.map((field) => html`
            <button className="btn-ghost" key=${field.full_key} type="button" onClick=${() => focusInvalid(field.full_key)}>
              ${field.label || field.key} (${field.full_key}) 수정
            </button>
          `)}
        </div>
      `}

      ${hasMenu && html`
        <${SettingsCategoryNav}
          items=${pageChoices}
          current=${effectiveSearchQuery ? '' : pageId}
          onSelect=${(id: string) => id === HOME_ID ? openAtHeading(id) : selectPage(id)}
        />
        <${SplitHandle}
          id="settings-nav"
          orientation="vertical"
          value=${navWidth}
          defaultSize=${220}
          min=${180}
          max=${360}
          cssVar="--set-nav-w"
          targetRef=${shellRef}
          onChange=${setNavWidth}
          label="설정 메뉴 너비 조절"
          className="set-split-handle"
          testId="settings-split-handle"
        />
      `}

      <div className="set-page" data-page=${pageId ?? HOME_ID}>
        ${(searching || !ownsHead) && html`<div className="set-page-head">
          ${searching ? heading(`「${effectiveSearchQuery}」${schemaData === null ? ' 찾기' : `${found.isNear ? '에 가까운 것' : ''} ${shownCount}개`}`, true) : pageTitle}
          ${!adminLocked && html`
            <div className="set-page-actions">
              <${ReadAgain} reads=${reads}
                onReread=${() => Promise.all([loadSchema('manual'), showsHive ? loadGraphqlHiveStatus('manual') : null])} />
              ${showsKeys && keyPathToggle}
            </div>
          `}
        </div>`}

        ${pageId === 'sandbox' && !searching && !adminLocked && html`
          <div className="set-card-b">
            <button type="button" className="btn-ghost" onClick=${() => navigate(ROUTE.infraSandboxes)}>
              ${uiLang === 'en' ? 'Firecracker setup and resource monitor →' : 'Firecracker 설정과 자원 모니터 열기 →'}
            </button>
          </div>`}

        ${/* A search hides the panel and keeps it: what was typed in it and what it waits for stay. */
        panel !== null && html`<div key=${pageId} className="set-panel" hidden=${searching}>${panel}</div>`}

        ${!adminLocked && readsFields && schemaObs.kind === 'loading' && html`<${LoadingState}>설정을 읽는 중…<//>`}
        ${!adminLocked && readsFields && schemaObs.kind === 'failed' && html`
          <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <${ErrorState}
              class="ap-feedback-grow"
              message=${schemaObs.error.kind === 'forbidden'
                ? '관리자만 이 설정을 볼 수 있습니다 (HTTP 403).'
                : `설정을 읽지 못했습니다 · ${readFailureMessage(schemaObs.error)}`}
            />
            ${schemaObs.error.kind !== 'forbidden' && html`
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => void loadSchema('manual')}
              >
                다시 시도
              </button>
            `}
          </div>
        `}

        ${!effectiveSearchQuery && pageId === null && html`
          <${SettingsHome} pages=${[...listedPages, ...elsewhere]} onOpenPage=${openAtHeading} onOpenField=${openField} showKeyPath=${keyPathsVisible} />
        `}

        ${schemaData !== null && foundPages.length > 0 && html`
          <${SettingsHome} pages=${foundPages} onOpenPage=${openAtHeading} onOpenField=${openField} />
        `}

        ${effectiveSearchQuery && schemaObs.kind === 'value' && shownCount === 0 && html`
          <${EmptyState}
            compact
            message="찾는 설정이 없습니다."
            action=${html`
              <button
                type="button"
                className="btn-ghost btn-compact"
                onClick=${() => {
                  setSearchQuery('')
                  searchRef.current?.focus()
                }}
              >
                검색어 지우기
              </button>
            `}
          />
        `}

        ${shownSections.length > 0 && html`
          <div className="set-sections" ref=${fieldsRef} role="group" aria-label="설정 항목" tabIndex=${-1}>
            ${shownSections.map(renderSection)}
          </div>
        `}
        ${showsHive && html`<${GraphqlHivePanel} />`}

        <${SaveDock}
          isStale=${casConflict}
          onReadAgain=${handleReloadAfterConflict}
          error=${errorBanner}
          saved=${applyResult}
          previewWarnings=${dryRunResult?.validation_warnings ?? []}
          onCloseSaved=${() => setApplyResult(null)}
          errorRef=${errorRef}
          resultRef=${resultRef}
        >
          ${dryRunResult && html`
            <${SavePreview} id=${previewPanelId} result=${dryRunResult} resultRef=${resultRef}>
              <${ChangeCards} changes=${previewChanges} />
            <//>
          `}
          <${SettingsSaveBar}
            count=${adminLocked ? 0 : drafts.length}
            resting=${/* A page with a panel of its own saves there, and at other times than its fields. */ adminLocked || (panel !== null && !searching) ? null : whenASaveApplies(openFields)}
            applies=${editsApply && sayWhenEditsApply(editsApply)}
            notices=${editNotices}
            onDrop=${(fullKey: string) => {
              setDropped((before) => ({ ...before, [fullKey]: staged[fullKey]! }))
              dropDraft(fullKey)
            }}
            busy=${busy}
            blocked=${stagedCount === 0 || hasInvalidNumber || !schemaData}
            previewId=${dryRunResult ? previewPanelId : null}
            onDiscard=${() => {
              setDropped((before) => ({ ...before, ...staged }))
              forgetStagedEdits()
              setPreview(null)
            }}
            onPutBack=${dropped && (() => {
              updateStagedEdits((now) => ({ ...dropped, ...now }))
              setDropped(null)
            })}
            onPreview=${(event: MouseEvent<HTMLButtonElement>) => {
              if (dryRunResult) {
                setPreview(null)
                return
              }
              rememberSubmitter(event)
              void handlePreviewDiff()
            }}
            onSave=${(event: MouseEvent<HTMLButtonElement>) => {
              rememberSubmitter(event)
              void handleSave()
            }}
          />
        <//>
      </div>
    </div>
  `
}
