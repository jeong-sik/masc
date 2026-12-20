/**
 * Settings Workspace — Schema-Driven 2-Pane Tree + Property Inspector
 *
 * - Fetches GET /api/v1/config/schema?target=runtime (V2Envelope per #36).
 * - Renders TUI's 7 Categories (General & UI, Providers & Models, Routing & Failover,
 *   Keepers & Companies, Sandbox & SSH, Voice & Integrations, Board, Memory & Candle),
 *   provenance pills (default|global|project|keeper|env_override, or unknown when the
 *   server names none), secret redaction, inline descriptions.
 * - Embeds AppearancePanel under General & UI and the host provider keys
 *   (HostProvidersPanel) under Providers & Models. The host's shared folder
 *   inventory has its own route, independent of the runtime schema.
 * - Supports Cards & compact Table views (`SegmentedControl`), responsive mobile
 *   category picker, `/` `SlashCommandMenu` quick-jump commands, and
 *   inline validation (`aria-invalid` + `aria-describedby`).
 * - Safe CAS Dry-Run Diff Flow:
 *   Local staging -> the save bar's preview (POST /api/v1/config/patch dry_run:true
 *   + expected_sha256) -> before/after cards with reload timing, the unified diff
 *   folded -> explicit save (dry_run:false) showing the resulting snapshot_id +
 *   explicit 409 conflict_cas reload handling.
 * - Export World Config (GET /api/v1/world/configuration/export).
 */

import { Check, ChevronDown, ChevronRight, Copy, Lock, Plus } from 'lucide-react'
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
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import {
  apiGet,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  resourceCache,
  sessionEpoch,
} from '../../core'
import { currentUiLang, tCommon } from '../../lib/copy'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ROUTE, settingsConnectorsPath, sharedStoragePath } from '../../routes/paths'
import { SETTINGS_CONNECTORS, type ResolvedRoute } from '../../routes/router'
import { EmptyState, ErrorState, LoadingState } from '../../components/common/feedback-state'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { extractCommandTrigger } from '../../components/primitives/command-search'
import { SettingsCategoryNav, type CategoryChoice } from './settings-category-nav'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import {
  filterSlashCommands,
  slashOptionId,
  SlashCommandMenu,
  type SlashCommandItem,
} from '../../components/primitives/slash-command-menu'
import { SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import {
  fetchConfigSchemaApi,
  isConfigDraftRejection,
  postConfigPatchApi,
  type ConfigFieldSpec as ConfigField,
  type ConfigPatchChange,
  type ConfigPatchResult,
  type ConfigSchemaData,
} from '../../api/config-schema'
import type { WorkspaceViewProps } from '../types'
import { AppearancePanel } from './appearance-panel'
import { ConnectorsPanel } from './connectors-panel'
import { HostProvidersPanel } from './host-providers-panel'
import { SharedStoragePanel } from './shared-storage-panel'
import { type FieldDraft, forgetSettingsDrafts, settingsDrafts, updateSettingsDrafts } from './settings-drafts'
import { useConfigActionFocus } from './use-config-action-focus'
import {
  PRIMARY_FIELD_GROUP_ORDER,
  changedFieldCount,
  fieldGroupOf,
  fieldGroupOpensFirst,
  fieldGroupTitle,
  groupFields,
  isDotKeyQuery,
  type FieldGroupId,
} from './settings-field-groups'
import {
  ChangeCards, fieldChanges, numberAfterSave, reloadScopeIcon, secretValueText, variableAfterSave,
} from './settings-change-preview'
import { SettingsSaveBar } from './settings-save-bar'
import { SettingsSummary } from './settings-summary'
import { catalogKeyOf, type CatalogKey, SettingsCatalog } from './settings-catalog'
import { scalesOf, unitWord } from './settings-number-format'
import { invalidNumberText, NumberInScale, type TypedNumber } from './settings-number-input'
import { NumberPicture, NumberUnitSuffix } from './settings-number-units'
import './settings-fields.css'
import { announceRuntimeTomlWritten } from '../../lib/runtime-toml-source-generation'
import { NO_RUNTIME_ASSIGNMENT_LABEL, RuntimeTargetSelect } from '../runtime/runtime-target-select'
import { RuntimeConfigTab } from '../runtime/runtime-config-tab'
import {
  CANONICAL_SETTINGS_CATEGORIES,
  organizeCategoriesIntoSeven,
  patchOpForField,
  reloadScopeNotice,
  settingsCategoryLabel,
  type WorldConfigExportResponse,
} from './types'

export {
  CANONICAL_SETTINGS_CATEGORIES,
  organizeCategoriesIntoSeven,
  patchOpForField,
  reloadScopeNotice,
}
export type { WorkspaceInspectPayload } from '../types'
export type { ConfigSchemaData } from '../../api/config-schema'

type SettingsViewMode = 'cards' | 'table'

const connectorsTab = {
  id: SETTINGS_CONNECTORS.subroute, label: SETTINGS_CONNECTORS.label, href: '#' + SETTINGS_CONNECTORS.path,
} as const
const storageTab = { id: 'storage', label: 'Storage · 공유 폴더', href: `#${sharedStoragePath()}` } as const
const ADVANCED_SECTION_ID = 'toml'
const PARAMS_SECTION_ID = 'params'
const advancedTab: CategoryChoice = {
  id: ADVANCED_SECTION_ID,
  label: '고급 · TOML / 실시간 파라미터',
  title: 'runtime.toml 편집 및 실시간 파라미터',
  dividerBefore: true,
}

interface ConfigPreview {
  readonly target: string
  readonly sha256: string
  readonly changes: readonly ConfigPatchChange[]
  readonly result: ConfigPatchResult
}

function formatFieldDisplayValue(field: ConfigField): string {
  if (field.secret) return secretValueText(field.current_value)
  if (field.current_value === null || field.current_value === undefined) return ''
  if (Array.isArray(field.current_value)) return field.current_value.join('\n')
  if (typeof field.current_value === 'object') return JSON.stringify(field.current_value)
  return String(field.current_value)
}

function renderUnifiedDiff(diffText: string) {
  return html`<${UnifiedDiffView} diffText=${diffText} testId="settings-unified-diff" />`
}

// The runtime file's home page: what differs from the defaults, the lanes,
// and when a save applies. A Keeper file has no home page.
const SETTINGS_SUMMARY_ID = 'summary'

function mapSectionToCategoryId(rawSection: string | undefined): string | null {
  const s = (rawSection ?? '').trim().toLowerCase()
  if (!s) return null
  if (s === 'general' || s === 'ui') return 'general'
  if (s === 'provider' || s === 'providers' || s === 'model' || s === 'models') return 'providers'
  if (s === 'routing' || s === 'route' || s === 'lane' || s === 'lanes' || s === 'failover') return 'routing'
  if (s === 'keeper' || s === 'keepers' || s === 'company' || s === 'companies') return 'keepers'
  if (s === 'sandbox' || s === 'ssh' || s === 'docker') return 'sandbox'
  if (s === 'voice' || s === 'integrations' || s === 'gate') return 'voice'
  if (s === 'board' || s === 'memory' || s === 'candle' || s === 'board_memory_candle') return 'board_memory_candle'
  if (s === 'toml' || s === 'runtime.toml' || s === 'config') return ADVANCED_SECTION_ID
  if (s === 'params' || s === 'parameters') return PARAMS_SECTION_ID
  return s
}

function resolveInitialSearchKey(routeKey: string | undefined): string {
  if (routeKey) return routeKey
  if (typeof window === 'undefined') return ''
  return new URLSearchParams(window.location.search).get('key') ?? ''
}

function resolveInitialCategoryId(rawRouteSection: string | undefined): string {
  const routeSection = mapSectionToCategoryId(rawRouteSection)
  if (routeSection) return routeSection
  if (typeof window !== 'undefined') {
    const winSection = mapSectionToCategoryId(new URLSearchParams(window.location.search).get('section') ?? undefined)
    if (winSection) return winSection
  }
  return SETTINGS_SUMMARY_ID
}

export function SettingsWorkspace(props: WorkspaceViewProps) {
  const uiLang = currentUiLang()
  const session = authSession.value
  const epoch = sessionEpoch.value
  const adminLocked = !canAccessAdmin(session)
  const canExportWorldConfig = canAccessAdmin(session)

  const target = props.entityId ? `keeper:${props.entityId}` : 'runtime'
  const schemaCacheKey = `settings:schema:${target}`
  const schemaObs = resourceCache.observe<ConfigSchemaData>(schemaCacheKey).value
  const routeQuery = props.route.query
  const canInspectConnectors = canAccessMemberWorkspace(session) && target === 'runtime'
  const connectorsSelected = canInspectConnectors
    && (props.subroute === connectorsTab.id || routeQuery.section === connectorsTab.id)
  const canInspectStorage = !adminLocked && target === 'runtime'
  const storageSelected = canInspectStorage
    && (props.subroute === storageTab.id || routeQuery.section === storageTab.id)

  const [activeCategoryId, setActiveCategoryId] = useState<string>(() => resolveInitialCategoryId(routeQuery.section))
  const [searchQuery, setSearchQuery] = useState<string>(() => resolveInitialSearchKey(routeQuery.key))
  const [viewMode, setViewMode] = useState<SettingsViewMode>('cards')
  const [showKeyPaths, setShowKeyPaths] = useState<boolean>(false)
  const [copiedKey, setCopiedKey] = useState<string | null>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const [optionalOpenByCat, setOptionalOpenByCat] = useState<Readonly<Record<string, boolean>>>({})
  const [optionalQueryByCat, setOptionalQueryByCat] = useState<Readonly<Record<string, string>>>({})
  // Keyed by target, category and group, so opening a group on one page
  // does not open it on every page.
  const [openGroups, setOpenGroups] = useState<Readonly<Record<string, boolean>>>({})
  // The open catalog row belongs to one target and category, so another
  // page never opens with a drawer from this one.
  const [catalogOpen, setCatalogOpen] = useState<{ readonly scope: string; readonly key: CatalogKey } | null>(null)
  const [slashIndex, setSlashIndex] = useState<number>(0)
  const [slashDismissed, setSlashDismissed] = useState<boolean>(false)
  const slashMenuId = useId()
  const connectorsHeading = useRef<HTMLHeadingElement>(null)
  const storageHeading = useRef<HTMLHeadingElement>(null)
  const fromCommand = useRef(false)
  useLayoutEffect(() => {
    if ((!storageSelected && !connectorsSelected) || !fromCommand.current) return
    fromCommand.current = false
    if (document.activeElement === document.body) {
      if (connectorsSelected) connectorsHeading.current?.focus()
      else storageHeading.current?.focus()
    }
  }, [connectorsSelected, storageSelected])

  const { onNavigate } = props
  const selectCategory = useCallback((id: string) => {
    setSearchQuery('')
    if (id === connectorsTab.id) {
      onNavigate(settingsConnectorsPath())
      return
    }
    if (id === storageTab.id) {
      onNavigate(sharedStoragePath())
      return
    }
    setActiveCategoryId(id)
    if (target === 'runtime') onNavigate(`${ROUTE.settings}?section=${encodeURIComponent(id)}`)
  }, [onNavigate, target])

  useEffect(() => {
    if (storageSelected || connectorsSelected) return
    const section = routeQuery.section ?? (props.subroute !== 'runtime' ? props.subroute : undefined)
    setSearchQuery(routeQuery.key ?? (section ? '' : resolveInitialSearchKey(routeQuery.key)))
    setActiveCategoryId(mapSectionToCategoryId(section) ?? resolveInitialCategoryId(routeQuery.section))
  }, [routeQuery.key, routeQuery.section, props.subroute, storageSelected, connectorsSelected])

  // Kept per target outside this component, so another screen and back, or
  // the workspace and a Keeper, each find their own edits.
  const staged = settingsDrafts(target)
  const [preview, setPreview] = useState<ConfigPreview | null>(null)
  const [applyResult, setApplyResult] = useState<ConfigPatchResult | null>(null)
  const [casConflict, setCasConflict] = useState<string | null>(null)
  const [failure, setFailure] = useState<{ message: string; changes?: readonly ConfigPatchChange[] } | null>(null)
  const [busy, setBusy] = useState<'preview' | 'apply' | 'export' | null>(null)
  const previewButton = useRef<HTMLButtonElement>(null)
  const { rememberSubmitter, resultRef, errorRef } = useConfigActionFocus(busy !== null)
  const mountedRef = useRef(true)
  const activeTargetRef = useRef(target)
  activeTargetRef.current = target

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    }
  }, [])

  const copyFieldKey = (fullKey: string) => {
    void navigator.clipboard?.writeText(fullKey).catch(() => {})
    setCopiedKey(fullKey)
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => setCopiedKey(null), 1500)
  }

  const loadSchema = (reason: 'mount' | 'manual' = 'mount') => {
    if (!canAccessAdmin(authSession.peek())) return Promise.resolve()
    return resourceCache.fetch<ConfigSchemaData>(
      schemaCacheKey,
      (signal) => fetchConfigSchemaApi(target, signal),
      { ttlMs: 15_000, topics: ['config'], reason },
    )
  }

  // Another target, session or admin state starts with no preview, receipt
  // or banner. Reset while rendering, as react.dev ("Adjusting some state
  // when a prop changes") shows: an effect would draw the old target's banner
  // once next to the new target's edits.
  const [shownScope, setShownScope] = useState({ target, epoch, adminLocked })
  if (shownScope.target !== target || shownScope.epoch !== epoch || shownScope.adminLocked !== adminLocked) {
    setShownScope({ target, epoch, adminLocked })
    setPreview(null)
    setApplyResult(null)
    setCasConflict(null)
    setFailure(null)
    setBusy(null)
  }

  useEffect(() => {
    if (!adminLocked && !storageSelected && !connectorsSelected) void loadSchema('mount')
  }, [target, epoch, adminLocked, storageSelected, connectorsSelected])

  const schemaData = schemaObs.kind === 'value' ? schemaObs.data : null

  const categories = useMemo(
    () => organizeCategoriesIntoSeven(schemaData?.categories ?? []),
    [schemaData],
  )

  const drafts = useMemo(() => Object.values(staged), [staged])
  // Edits wait across visits, and the file can lose a key meanwhile, such as a
  // binding table removed elsewhere. Every draft is made on a schema field, so
  // such a draft has no field left to undo it on: the save bar lists it.
  const missingDrafts = useMemo(() => {
    if (!schemaData) return []
    const known = new Set(categories.flatMap((category) => category.fields.map((field) => field.full_key)))
    return Object.keys(staged).filter((fullKey) => !known.has(fullKey))
  }, [schemaData, categories, staged])
  const hasInvalidNumber = drafts.some((draft) => draft.op === 'invalid_number')
  const stagedList = useMemo(() => drafts.filter((draft) => draft.op !== 'invalid_number'), [drafts])
  const previewChanges = useMemo(() => {
    const changes: Record<string, ConfigPatchChange> = {}
    for (const [fullKey, draft] of Object.entries(staged)) {
      if (draft.op !== 'invalid_number') changes[fullKey] = draft
    }
    return fieldChanges(categories.flatMap((category) => category.fields), changes)
  }, [staged, categories])
  const errorBanner = !failure?.changes || failure.changes === stagedList ? failure?.message : null
  const stagedCount = stagedList.length
  const dryRunResult = preview && !hasInvalidNumber && preview.changes === stagedList
    && preview.target === schemaData?.target && preview.sha256 === schemaData.file_sha256
    ? preview.result : null

  const summaryOpen = target === 'runtime' && activeCategoryId === SETTINGS_SUMMARY_ID
  const activeCategory = summaryOpen
    ? null
    : categories.find((c) => c.id === activeCategoryId) ?? categories[0] ?? null
  const summaryCategories = useMemo(
    () => categories.map((cat) => ({
      id: cat.id,
      label: settingsCategoryLabel(cat.id, cat.title, uiLang),
      fields: cat.fields,
    })),
    [categories, uiLang],
  )

  const slashTrigger = useMemo(
    () => extractCommandTrigger(searchQuery, searchQuery.length, ['/']),
    [searchQuery],
  )
  const isSlashMode = slashTrigger !== null && slashTrigger.start === 0
  const effectiveSearchQuery = isSlashMode ? '' : searchQuery.trim()
  const keyPathsVisible = showKeyPaths || isDotKeyQuery(effectiveSearchQuery)
  const advancedSelected = !adminLocked
    && target === 'runtime'
    && (activeCategoryId === ADVANCED_SECTION_ID || activeCategoryId === PARAMS_SECTION_ID)
    && !effectiveSearchQuery
  const runtimeConfigRoute = useMemo<ResolvedRoute>(() => ({
    ...props.route,
    query: { ...routeQuery, section: activeCategoryId === PARAMS_SECTION_ID ? 'params' : 'toml' },
  }), [props.route, routeQuery, activeCategoryId])

  const visibleFields = useMemo(() => {
    const q = effectiveSearchQuery.toLowerCase()
    if (q) {
      const matched: ConfigField[] = []
      for (const cat of categories) {
        for (const f of cat.fields) {
          const hay = `${f.full_key} ${f.label ?? ''} ${f.description}`.toLowerCase()
          if (hay.includes(q)) matched.push(f)
        }
      }
      return matched
    }
    return activeCategory?.fields ?? []
  }, [categories, activeCategory, effectiveSearchQuery])
  // Search reaches every field flat. A category page shows what differs
  // first; provider, model and binding fields become catalog rows instead.
  const catalogFields = useMemo(
    () => (effectiveSearchQuery ? [] : visibleFields.filter((field) => catalogKeyOf(field) !== null)),
    [visibleFields, effectiveSearchQuery],
  )
  const fieldGroups = useMemo(
    () => (effectiveSearchQuery ? null : groupFields(visibleFields.filter((field) => catalogKeyOf(field) === null))),
    [visibleFields, effectiveSearchQuery],
  )
  const stagedKeys = useMemo(() => new Set(Object.keys(staged)), [staged])
  const groupKeyOf = (categoryId: string | null, id: FieldGroupId) => JSON.stringify([target, categoryId, id])
  const catalogScopeOf = (categoryId: string | null) => JSON.stringify([target, categoryId])
  const catalogScope = catalogScopeOf(activeCategory?.id ?? null)
  const openCatalogKey = catalogOpen?.scope === catalogScope ? catalogOpen.key : null
  const openCatalog = (key: CatalogKey | null) =>
    setCatalogOpen(key === null ? null : { scope: catalogScope, key })
  const groupStateKey = (id: FieldGroupId) => groupKeyOf(activeCategory?.id ?? null, id)
  const isGroupOpen = (id: FieldGroupId) => openGroups[groupStateKey(id)] ?? fieldGroupOpensFirst(id, target)

  const fieldsRef = useRef<HTMLDivElement>(null)
  const searchRef = useRef<HTMLInputElement>(null)
  const fieldPrefix = useId()
  const fieldId = (key: string) => `${fieldPrefix}-${encodeURIComponent(key)}`
  const pendingField = useRef<string | null>(null)
  useLayoutEffect(() => {
    const id = pendingField.current
    if (!id) return
    pendingField.current = null
    // A read-only control cannot take focus; the field list takes it so
    // focus does not fall back to the page.
    const control = document.getElementById(id)
    if (control && !control.matches(':disabled')) control.focus()
    else fieldsRef.current?.focus()
  }, [staged, visibleFields, catalogOpen])

  const invalidFields = hasInvalidNumber
    ? categories.flatMap((cat) => cat.fields.filter((field) => staged[field.full_key]?.op === 'invalid_number'))
    : []

  // The field sits in its page's "changed" group, or in its catalog row's
  // drawer. Either opens here, so the field is drawn once the page opens.
  const openChangedField = (categoryId: string, fullKey: string) => {
    pendingField.current = fieldId(fullKey)
    const field = categories.find((cat) => cat.id === categoryId)?.fields.find((f) => f.full_key === fullKey)
    const catalogKey = field ? catalogKeyOf(field) : null
    if (catalogKey !== null) setCatalogOpen({ scope: catalogScopeOf(categoryId), key: catalogKey })
    else setOpenGroups((prev) => ({ ...prev, [groupKeyOf(categoryId, 'changed')]: true }))
    selectCategory(categoryId)
  }

  const focusInvalid = (key: string) => {
    const current = document.getElementById(fieldId(key))
    if (current) current.focus()
    else {
      pendingField.current = fieldId(key)
      setSearchQuery(key)
    }
  }

  const stageDraft = (field: ConfigField, draft: FieldDraft) => {
    updateSettingsDrafts(target, (prev) => ({ ...prev, [field.full_key]: draft }))
    setPreview(null)
  }

  const stageFieldChange = (field: ConfigField, nextValue: unknown, remove = false) => {
    stageDraft(field, patchOpForField(field, nextValue, remove)
      ?? { op: 'invalid_number', value: String(nextValue ?? ''), scale: null })
  }

  // A number typed in a picked unit passes the same check as any other. Text
  // it makes no number from keeps the unit it was typed in.
  const stageTypedNumber = (field: ConfigField, typed: TypedNumber) => {
    const change = typed.stored === null ? null : patchOpForField(field, typed.stored)
    stageDraft(field, change ?? { op: 'invalid_number', value: typed.text, scale: typed.scale })
  }

  // A draft whose setting is gone has no control to take focus back. The
  // save bar moves focus inside itself first; when this was the last edit the
  // bar leaves, and focus goes where 「모두 취소」 sends it.
  const dropMissingDraft = (fullKey: string) => {
    if (drafts.length === 1) (fieldsRef.current ?? searchRef.current)?.focus()
    updateSettingsDrafts(target, (prev) => {
      const next = { ...prev }
      delete next[fullKey]
      return next
    })
    setPreview(null)
  }

  const unstageField = (fullKey: string) => {
    pendingField.current = fieldId(fullKey)
    updateSettingsDrafts(target, (prev) => {
      const next = { ...prev }
      delete next[fullKey]
      return next
    })
    setPreview(null)
  }

  const handlePreviewDiff = async () => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!schemaData || hasInvalidNumber || stagedList.length === 0 || busy) return
    const startEpoch = currentSessionEpoch()
    const requestTarget = schemaData.target
    setBusy('preview')
    setPreview(null)
    setFailure(null)
    setCasConflict(null)
    setApplyResult(null)

    const res = await postConfigPatchApi({
      target: requestTarget,
      expectedSha256: schemaData.file_sha256,
      dryRun: true,
      changes: stagedList,
    })
    if (!mountedRef.current || activeTargetRef.current !== requestTarget || !isEpochCurrent(startEpoch)) return
    setBusy(null)

    if (!res.ok) {
      if (res.error.kind === 'conflict_cas') {
        setCasConflict(res.error.message || '설정 파일이 외부에서 변경되었습니다 (409 conflict_cas).')
      } else {
        setFailure({
          message: `Dry-Run 미리보기 실패: ${res.error.message}`,
          changes: isConfigDraftRejection(res.error) ? stagedList : undefined,
        })
      }
      return
    }
    setPreview({
      target: requestTarget,
      sha256: schemaData.file_sha256,
      changes: stagedList,
      result: res.value,
    })
  }

  const handleApplyPatch = async () => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!preview || !dryRunResult?.changed || busy) return
    const startEpoch = currentSessionEpoch()
    const requestTarget = preview.target
    // The drafts this save writes, by identity: an edit made while it runs
    // (after leaving and coming back) is a new draft and keeps waiting.
    const sent = new Set<FieldDraft>(preview.changes)
    setBusy('apply')
    setFailure(null)
    setCasConflict(null)

    const res = await postConfigPatchApi({
      target: requestTarget,
      expectedSha256: preview.sha256,
      dryRun: false,
      changes: preview.changes,
    })
    // The written edits stop waiting even when this screen has gone: they
    // are in the file now, and coming back must not offer them again.
    if (res.ok && isEpochCurrent(startEpoch)) {
      updateSettingsDrafts(requestTarget, (prev) =>
        Object.fromEntries(Object.entries(prev).filter(([, draft]) => !sent.has(draft))))
    }
    if (!mountedRef.current || activeTargetRef.current !== requestTarget || !isEpochCurrent(startEpoch)) return
    setBusy(null)

    if (!res.ok) {
      if (res.error.kind === 'conflict_cas') {
        setCasConflict(res.error.message || 'CAS 충돌 (409): 설정 파일 SHA-256이 변경되었습니다.')
      } else {
        setFailure({ message: `패치 적용 실패: ${res.error.message}` })
      }
      return
    }

    // A runtime.toml commit makes every base read of it old, such as the
    // host key form's revision next to this list.
    if (requestTarget === 'runtime') announceRuntimeTomlWritten()
    setApplyResult(res.value)
    setPreview(null)
    void loadSchema('manual')
  }

  const handleReloadAfterConflict = () => {
    setCasConflict(null)
    setPreview(null)
    setFailure(null)
    void loadSchema('manual')
  }

  const handleExportWorldConfig = async () => {
    if (busy !== null || !canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const requestTarget = target
    setBusy('export')
    setFailure(null)
    const res = await apiGet<WorldConfigExportResponse>('/api/v1/world/configuration/export')
    if (!mountedRef.current || activeTargetRef.current !== requestTarget || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (!res.ok) {
      setFailure({ message: `월드 설정 내보내기 실패: ${res.error.message}` })
      return
    }
    const payload = res.value
    const jsonText = JSON.stringify(payload, null, 2)
    props.onInspect({
      title: 'World Configuration Export',
      subtitle: `${payload.scope ?? 'authored_configuration_documents'} · 경고 ${payload.lock_warnings?.length ?? 0}건`,
      kind: 'world_config_export',
      data: payload,
      render: () => html`
        <div className="set-export-wrap">
          <div className="set-export-actions">
            <button
              type="button"
              className="btn-primary"
              onClick=${() => {
                try {
                  const blob = new Blob([jsonText], { type: 'application/json' })
                  const url = URL.createObjectURL(blob)
                  const a = document.createElement('a')
                  a.href = url
                  a.download = `masc-world-config-${new Date().toISOString().slice(0, 10)}.json`
                  a.click()
                  URL.revokeObjectURL(url)
                } catch { /* non-browser test env */ }
              }}
            >
              JSON 다운로드
            </button>
          </div>
          <${StructuredPayloadView}
            value=${payload}
            label="월드 설정 JSON"
            defaultCollapsed=${false}
            testId="settings-world-export-payload"
          />
        </div>
      `,
    })
  }

  const handlePreviewDiffRef = useRef(handlePreviewDiff)
  handlePreviewDiffRef.current = handlePreviewDiff
  const handleExportWorldConfigRef = useRef(handleExportWorldConfig)
  handleExportWorldConfigRef.current = handleExportWorldConfig

  const slashItems = useMemo<readonly SlashCommandItem[]>(() => {
    const navItems: SlashCommandItem[] = categories.map((cat) => ({
      id: `cat:${cat.id}`,
      label: `/${cat.id}`,
      description: settingsCategoryLabel(cat.id, cat.title),
      category: 'Categories',
      keywords: [cat.title, settingsCategoryLabel(cat.id, cat.title), cat.id],
      onSelect: () => selectCategory(cat.id),
    }))
    if (target === 'runtime') navItems.unshift({
      id: `cat:${SETTINGS_SUMMARY_ID}`,
      label: `/${SETTINGS_SUMMARY_ID}`,
      description: '요약',
      category: 'Categories',
      keywords: ['요약', 'summary', 'home'],
      onSelect: () => selectCategory(SETTINGS_SUMMARY_ID),
    })
    if (canInspectStorage) navItems.unshift({
      id: 'cat:storage',
      label: '/storage',
      description: storageTab.label,
      category: 'Categories',
      keywords: ['공유', '폴더', 'dropbox', 'google drive', 'icloud'],
      onSelect: () => {
        fromCommand.current = true
        selectCategory(storageTab.id)
      },
    })
    if (!adminLocked && target === 'runtime') {
      navItems.push(
        {
          id: 'cat:toml',
          label: '/toml',
          description: '고급 · runtime.toml 원문 편집',
          category: 'Categories',
          keywords: ['toml', 'runtime.toml', '고급', '원문'],
          onSelect: () => selectCategory(ADVANCED_SECTION_ID),
        },
        {
          id: 'cat:params',
          label: '/params',
          description: '고급 · 실시간 파라미터',
          category: 'Categories',
          keywords: ['params', 'parameters', '실시간', '파라미터'],
          onSelect: () => selectCategory(PARAMS_SECTION_ID),
        },
      )
    }
    if (canInspectConnectors) navItems.unshift({
      id: 'cat:connectors',
      label: '/connectors',
      description: connectorsTab.label,
      category: 'Categories',
      keywords: SETTINGS_CONNECTORS.keywords,
      onSelect: () => {
        fromCommand.current = true
        selectCategory(connectorsTab.id)
      },
    })
    const actionItems: SlashCommandItem[] = [
      {
        id: 'view:table',
        label: '/table',
        description: `${tCommon('viewTable')} 보기로 전환`,
        category: 'Actions',
        keywords: ['table', '테이블', 'compact'],
        onSelect: () => {
          setViewMode('table')
          setSearchQuery('')
        },
      },
      {
        id: 'view:cards',
        label: '/cards',
        description: `${tCommon('viewCards')} 보기로 전환`,
        category: 'Actions',
        keywords: ['cards', '카드'],
        onSelect: () => {
          setViewMode('cards')
          setSearchQuery('')
        },
      },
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
    if (canExportWorldConfig) {
      actionItems.push({
        id: 'action:export',
        label: '/export',
        description: 'Export World Config',
        category: 'Actions',
        keywords: ['export', 'world', 'json', '내보내기'],
        disabled: busy !== null,
        onSelect: () => {
          setSearchQuery('')
          void handleExportWorldConfigRef.current()
        },
      })
    }
    return [...navItems, ...actionItems]
  }, [categories, staged, stagedCount, hasInvalidNumber, busy, schemaData, canExportWorldConfig, uiLang,
    canInspectConnectors, canInspectStorage, selectCategory, target, adminLocked, showKeyPaths])

  const slashOpen = isSlashMode && !slashDismissed
  const slashMatches = useMemo(
    () => (slashOpen ? filterSlashCommands(slashItems, slashTrigger?.query ?? '') : []),
    [slashOpen, slashItems, slashTrigger?.query],
  )

  const activeSlashIndex = Math.min(slashIndex, slashMatches.length - 1)
  const categoryChoices = useMemo<readonly CategoryChoice[]>(() => {
    if (adminLocked) {
      return canInspectConnectors ? [connectorsTab] : []
    }
    const summary: CategoryChoice[] = target === 'runtime'
      ? [{ id: SETTINGS_SUMMARY_ID, label: '요약' }]
      : []
    const choices = categories.map((cat) => ({
      id: cat.id,
      title: cat.title,
      label: settingsCategoryLabel(cat.id, cat.title, uiLang),
      edited: cat.fields.filter((field) => field.full_key in staged).length,
      changed: changedFieldCount(cat.fields),
    }))
    const topTabs: CategoryChoice[] = []
    if (canInspectConnectors) topTabs.push(connectorsTab)
    if (canInspectStorage) topTabs.push(storageTab)
    const bottomTabs: CategoryChoice[] = !adminLocked && target === 'runtime' ? [advancedTab] : []
    return [...topTabs, ...summary, ...choices, ...bottomTabs]
  }, [adminLocked, categories, staged, uiLang, canInspectConnectors, canInspectStorage, target])

  const fieldIdentity = (field: ConfigField) => {
    const id = fieldId(field.full_key)
    const hasControl = staged[field.full_key]?.op !== 'remove'
    const title = field.label || field.key
    const showKey = keyPathsVisible && title !== field.full_key
    const srKey = !showKey && title !== field.full_key
    const copied = copiedKey === field.full_key
    return html`
      <div className="set-field-identity">
        <div className="set-field-identity-row">
          ${hasControl
            ? html`<label id=${`${id}-label`} className="set-field-title" htmlFor=${id} title=${field.full_key}>${title}${srKey && html`<span className="sr-only"> ${field.full_key}</span>`}</label>`
            : html`<div id=${`${id}-label`} className="set-field-title" title=${field.full_key}>${title}${srKey && html`<span className="sr-only"> ${field.full_key}</span>`}</div>`}
          <button
            type="button"
            className="btn-ghost btn-sm set-copy-key-btn"
            title=${`${field.full_key} 복사`}
            aria-label=${`${field.full_key} 키 경로 복사`}
            onClick=${() => copyFieldKey(field.full_key)}
          >
            ${copied
              ? html`<${Check} size=${12} aria-hidden="true" />`
              : html`<${Copy} size=${12} aria-hidden="true" />`}
          </button>
        </div>
        ${showKey && html`
          <div id=${`${id}-key`} className="mono set-field-key">${field.full_key}</div>
        `}
      </div>
    `
  }

  const renderFieldInput = (field: ConfigField, compact = false) => {
    const stagedOp = staged[field.full_key]
    const isModified = stagedOp !== undefined
    const isRemoved = stagedOp?.op === 'remove'
    const invalidNumber = stagedOp?.op === 'invalid_number'
    const id = fieldId(field.full_key)
    const errId = invalidNumber ? `${id}-error` : undefined
    // The word beside a number box (초, 바이트) is read with the number.
    const unitId = (field.kind.type === 'integer' || field.kind.type === 'float')
      && field.kind.unit !== null && unitWord(field.kind.unit) !== null
      ? `${id}-unit`
      : undefined
    const control = {
      id,
      'aria-labelledby': !keyPathsVisible || (field.label || field.key) === field.full_key
        ? `${id}-label`
        : `${id}-label ${id}-key`,
      'aria-invalid': invalidNumber || undefined,
      'aria-describedby': [unitId, errId, !compact && field.description && `${id}-help`].filter(Boolean).join(' ') || undefined,
    }
    const currentDisplay = isModified
      ? (isRemoved
          ? `(${tCommon('removed')})`
          : Array.isArray(stagedOp.value)
            ? stagedOp.value.join('\n')
            : String(stagedOp.value ?? ''))
      : formatFieldDisplayValue(field)

    const kind = field.kind
    const isInt = kind.type === 'integer'
    // A byte or second count the person may type in a larger unit (MiB, 분).
    const numberUnit = kind.type === 'integer' || kind.type === 'float' ? kind.unit : null
    const scales = numberUnit === null ? null : scalesOf(numberUnit)
    const asNumber = (value: unknown) => (typeof value === 'number' && Number.isFinite(value) ? value : null)
    const currentNumber = asNumber(field.current_value)
    const defaultNumber = asNumber(field.default_value)
    // What the file holds after the save: the staged number, the default a
    // removal restores, or nothing while the box holds no number.
    const writtenNumber = stagedOp === undefined
      ? currentNumber
      : stagedOp.op === 'remove'
        ? defaultNumber
        : stagedOp.op === 'set_int' || stagedOp.op === 'set_float'
          ? asNumber(stagedOp.value)
          : null
    // What the server uses after the save. A variable that decides the field
    // keeps the value it has now; one a removal hands it to may be unset, so
    // what the server uses then is unknown here.
    const variable = variableAfterSave(field, isRemoved)
    const usedNumber = numberAfterSave(variable, writtenNumber, currentNumber)
    const disabled = !field.writable || busy === 'apply'
    const renderTextarea = () => html`
      <textarea
        rows=${compact ? 2 : 3}
        ...${control}
        disabled=${disabled}
        value=${currentDisplay}
        onInput=${(e: SyntheticEvent) => stageFieldChange(field, (e.target as HTMLTextAreaElement).value)}
        className="mono ap-textarea set-field-textarea"
      />
    `
    const renderInput = (numberStep: 1 | 'any' | null) => html`
      <input
        type=${field.secret ? 'password' : numberStep !== null ? 'number' : 'text'}
        ...${control}
        disabled=${disabled}
        step=${numberStep ?? undefined}
        placeholder=${field.secret ? (field.writable ? '•••••••• (새 시크릿 입력 시 덮어씀)' : '읽기 전용') : String(field.default_value ?? tCommon('empty'))}
        value=${field.secret && !isModified ? '' : currentDisplay}
        onInput=${(e: SyntheticEvent) => stageFieldChange(field, (e.target as HTMLInputElement).value)}
        className="mono tnum ap-input set-field-input"
      />
    `
    // The field kind alone picks the editor. A `text` value keeps its line
    // breaks only in a `<textarea>`; an `<input>` drops them.
    const renderEditor = () => {
      switch (kind.type) {
        case 'boolean':
          return html`
            <label className="ap-touch-label set-field-bool">
              <input
                type="checkbox"
                ...${control}
                disabled=${disabled}
                checked=${isModified ? Boolean(stagedOp.value) : Boolean(field.current_value)}
                onChange=${(e: SyntheticEvent) => stageFieldChange(field, (e.target as HTMLInputElement).checked)}
              />
              <span className="mono">${(isModified ? Boolean(stagedOp.value) : Boolean(field.current_value)) ? 'true' : 'false'}</span>
            </label>
          `
        case 'enum':
          return html`
            <select
              className="ap-select"
              ...${control}
              disabled=${disabled}
              value=${currentDisplay}
              onChange=${(e: SyntheticEvent) => stageFieldChange(field, (e.target as HTMLSelectElement).value)}
            >
              ${kind.values.map((opt) => html`<option key=${opt} value=${opt}>${opt}</option>`)}
            </select>
          `
        case 'runtime_target':
          return html`
            <${RuntimeTargetSelect}
              className="ap-select"
              label=${field.full_key}
              control=${control}
              values=${kind.values}
              value=${currentDisplay}
              emptyLabel=${NO_RUNTIME_ASSIGNMENT_LABEL}
              emptySelectable=${false}
              disabled=${disabled}
              onChange=${(value: string) => stageFieldChange(field, value)}
            />
          `
        case 'string_list':
        case 'text':
          return renderTextarea()
        case 'integer':
        case 'float':
          return html`
            <span className="set-number">
              ${scales !== null && numberUnit !== null && unitId !== undefined
                ? html`<${NumberInScale}
                    unit=${numberUnit}
                    scales=${scales}
                    integer=${isInt}
                    written=${writtenNumber}
                    invalid=${stagedOp?.op === 'invalid_number' ? stagedOp : null}
                    defaultNumber=${defaultNumber}
                    emptyLabel=${tCommon('empty')}
                    control=${control}
                    unitId=${unitId}
                    unitLabel=${`${field.label || field.key} 단위`}
                    disabled=${disabled}
                    onStage=${(typed: TypedNumber) => stageTypedNumber(field, typed)}
                  />`
                : html`
                  ${renderInput(isInt ? 1 : 'any')}
                  ${unitId !== undefined && kind.unit !== null && html`<${NumberUnitSuffix} id=${unitId} unit=${kind.unit} />`}
                `}
            </span>
          `
        case 'string':
        case 'structured':
        case 'secret':
          return renderInput(null)
        default: {
          const unhandled: never = kind
          return unhandled
        }
      }
    }

    return html`
      <div className="set-field-controls">
        ${isRemoved
          ? html`
              <span className="mono set-field-removed">기본값 복원 예정 (remove)</span>
              ${variable?.kind === 'if_set' && html`
                <span className="set-field-removed">
                  환경변수 <span className="mono">${variable.env.name}</span> 가 설정돼 있으면 서버는 그 값을 씁니다.
                </span>
              `}
              ${variable?.kind === 'holds' && html`
                <span className="set-field-removed">
                  파일에서 이 키를 지워도 서버는 환경변수 <span className="mono">${variable.env.name}</span> 값을 씁니다.
                </span>
              `}
            `
          : renderEditor()}

        ${stagedOp?.op === 'invalid_number' && html`
          <span id=${errId} className="ap-field-error" role="alert">
            ${invalidNumberText(stagedOp, isInt, numberUnit)}
          </span>
        `}
        ${field.writable && field.table && html`
          <button
            type="button"
            className="btn-ghost btn-sm set-field-btn"
            disabled=${busy === 'apply'}
            aria-label=${`${tCommon('resetDefault')} · ${field.label || field.key} (${field.full_key})`}
            onClick=${() => stageFieldChange(field, null, true)}
          >
            ${tCommon('resetDefault')}
          </button>
        `}
        ${isModified && html`
          <button
            type="button"
            className="btn-ghost btn-sm set-field-btn set-field-btn--revert"
            disabled=${busy === 'apply'}
            aria-label=${`${tCommon('revertChange')} · ${field.label || field.key} (${field.full_key})`}
            onClick=${() => unstageField(field.full_key)}
          >
            ${tCommon('revertChange')}
          </button>
        `}
      </div>
      ${!compact && (kind.type === 'integer' || kind.type === 'float') && html`
        <${NumberPicture}
          kind=${kind}
          current=${currentNumber}
          written=${writtenNumber}
          after=${usedNumber}
          defaultValue=${defaultNumber}
          labelledBy=${`${id}-label`}
          disabled=${disabled || isRemoved}
          onChange=${(value: number) => stageFieldChange(field, value)}
        />
      `}
    `
  }

  // A field says whether it differs from the default and when a save takes
  // effect. Where its value comes from in the file stays out of sight.
  const fieldBadges = (field: ConfigField) => {
    const reload = reloadScopeNotice(field.reload_scope)
    const ReloadIcon = reloadScopeIcon(field.reload_scope)
    return html`
      <div className="set-field-badges">
        ${field.provenance === 'env_override'
          ? html`<span className="set-pill set-pill--env">환경변수</span>`
          : fieldGroupOf(field) === 'changed' && html`<span className="set-pill set-pill--changed">기본값과 다름</span>`}
        <span
          className=${`set-pill set-pill--reload ${field.reload_scope === 'restart_required' ? 'set-pill--restart' : ''}`}
          title=${reload.detail}
        >
          <${ReloadIcon} size=${12} aria-hidden="true" />${reload.label}
        </span>
        ${!field.writable && html`
          <span className="set-pill set-pill--reload"><${Lock} size=${12} aria-hidden="true" />읽기 전용</span>
        `}
      </div>
    `
  }

  const renderFieldRow = (field: ConfigField) => {
    const isModified = staged[field.full_key] !== undefined

    return html`
      <article
        key=${field.full_key}
        data-field-key=${field.full_key}
        className=${`set-field-card${isModified ? ' is-modified' : ''}`}
      >
        <div className="set-field-head">
          ${fieldIdentity(field)}

          ${fieldBadges(field)}
        </div>

        ${field.description && html`
          <div className="set-field-desc" id=${`${fieldId(field.full_key)}-help`}>
            <${MarkdownContent} text=${field.description} />
          </div>
        `}

        ${renderFieldInput(field, false)}
      </article>
    `
  }

  const renderFieldTable = (fields: readonly ConfigField[], label: string) => html`
    <div className="set-field-table-wrap ap-scroll-shadow" data-testid="settings-field-table"
      role="region" aria-label=${`${label} 표`} tabIndex=${0}>
      <table className="set-field-table">
        <thead>
          <tr>
            <th scope="col">설정</th>
            <th scope="col">상태</th>
            <th scope="col">값</th>
          </tr>
        </thead>
        <tbody>
          ${fields.map((field) => {
            const isModified = staged[field.full_key] !== undefined
            return html`
              <tr
                key=${field.full_key}
                data-field-key=${field.full_key}
                className=${isModified ? 'is-modified' : undefined}
              >
                <th scope="row">${fieldIdentity(field)}</th>
                <td>${fieldBadges(field)}</td>
                <td>${renderFieldInput(field, true)}</td>
              </tr>
            `
          })}
        </tbody>
      </table>
    </div>
  `

  const renderFields = (fields: readonly ConfigField[], label: string) => viewMode === 'table'
    ? renderFieldTable(fields, label)
    : html`<div className="set-field-list">${fields.map(renderFieldRow)}</div>`

  // A folded group draws nothing, so a category of thousands of model fields
  // costs only its open groups. Empty optional slots stay behind a quiet
  // "+ 선택 항목 추가" disclosure until requested.
  const renderFieldGroups = (groups: ReadonlyMap<FieldGroupId, readonly ConfigField[]>) => {
    const primarySections = PRIMARY_FIELD_GROUP_ORDER.map((id) => {
      const fields = groups.get(id) ?? []
      if (fields.length === 0) return null
      const open = isGroupOpen(id)
      const Chevron = open ? ChevronDown : ChevronRight
      return html`
        <section key=${id} className="set-field-group" data-testid=${`settings-group-${id}`}>
          <button
            type="button"
            className="set-field-group-head"
            aria-expanded=${open ? 'true' : 'false'}
            onClick=${() => setOpenGroups((prev) => ({ ...prev, [groupStateKey(id)]: !open }))}
          >
            <${Chevron} size=${14} aria-hidden="true" />
            <span>${fieldGroupTitle(id, target)}</span>
            <span className="mono tnum set-field-group-count">${fields.length}</span>
          </button>
          ${open && renderFields(fields, fieldGroupTitle(id, target))}
        </section>
      `
    })
    const optionalFields = groups.get('optional') ?? []
    if (optionalFields.length === 0) return primarySections
    const catKey = JSON.stringify([target, activeCategory?.id ?? null])
    const pickerOpen = optionalOpenByCat[catKey] ?? false
    const pickerQuery = optionalQueryByCat[catKey] ?? ''
    const trimmedPickerQuery = pickerQuery.trim().toLowerCase()
    const stagedOptional = optionalFields.filter((f) => f.full_key in staged)
    const hiddenCount = optionalFields.length - stagedOptional.length
    const filteredOptional = trimmedPickerQuery
      ? optionalFields.filter((f) =>
          `${f.full_key} ${f.label ?? ''} ${f.key} ${f.description}`.toLowerCase().includes(trimmedPickerQuery))
      : optionalFields
    return html`
      ${primarySections}
      ${!pickerOpen && stagedOptional.length > 0 && html`
        <section className="set-field-group" data-testid="settings-group-optional-staged">
          <div className="set-field-group-head">
            <span>편집 중인 선택 항목</span>
            <span className="mono tnum set-field-group-count">${stagedOptional.length}</span>
          </div>
          ${renderFields(stagedOptional, '편집 중인 선택 항목')}
        </section>
      `}
      <section className="set-optional-picker" data-testid="settings-optional-picker">
        <button
          type="button"
          className="set-optional-toggle"
          aria-expanded=${pickerOpen ? 'true' : 'false'}
          data-testid="settings-optional-toggle"
          onClick=${() => setOptionalOpenByCat((prev) => ({ ...prev, [catKey]: !pickerOpen }))}
        >
          <${Plus} size=${14} aria-hidden="true" />
          <span>${pickerOpen
            ? `선택 항목 접기 (${optionalFields.length}개)`
            : `선택 항목 추가 (${hiddenCount}개)`}</span>
        </button>
        ${pickerOpen && html`
          <div className="set-optional-body">
            <div className="set-optional-toolbar">
              <input
                type="search"
                className="ap-input set-optional-search"
                aria-label="선택 항목 검색"
                placeholder="선택 항목 검색…"
                value=${pickerQuery}
                onInput=${(e: SyntheticEvent) => {
                  const next = (e.target as HTMLInputElement).value
                  setOptionalQueryByCat((prev) => ({ ...prev, [catKey]: next }))
                }}
              />
              <span className="mono tnum set-optional-count">${filteredOptional.length} / ${optionalFields.length}개</span>
            </div>
            ${filteredOptional.length > 0
              ? renderFields(filteredOptional, '선택 항목')
              : html`<${EmptyState} compact message="일치하는 선택 항목이 없습니다." />`}
          </div>
        `}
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

  return html`
    <div
      ref=${shellRef}
      className="set-shell"
      data-testid="settings-workspace"
      data-resizable="true"
      style=${{ '--set-nav-w': `${navWidth}px` }}
    >
      ${connectorsSelected ? html`
        <header className="ov-head set-full">
          <div>
            <h1 ref=${connectorsHeading} tabIndex=${-1}>${connectorsTab.label}</h1>
            <p className="ov-sub">${adminLocked
              ? '메신저 상태와 내 Keeper의 최근 수발신 기록을 확인합니다.'
              : '메신저와 Webhook의 수발신 기록을 확인하고 Keeper별 MCP 서비스를 점검합니다.'}</p>
          </div>
        </header>
      ` : storageSelected ? html`
        <header className="ov-head set-full">
          <div>
            <h1 ref=${storageHeading} tabIndex=${-1}>공유 폴더</h1>
            <p className="ov-sub">Keeper와 Lane Add-on이 샌드박스 마운트 없이 서버의 로컬 폴더로 파일을 주고받습니다.</p>
          </div>
        </header>
      ` : html`
      <header className="ov-head set-full">
        <div>
          <h1>${props.entityId ? `Keeper 설정 · ${props.entityId}` : '워크스페이스 설정'}</h1>
          <p className="ov-sub">
            대상: <span className="mono">${target}</span> · SHA-256: <span className="mono">${schemaData?.file_sha256 ? schemaData.file_sha256.slice(0, 12) : tCommon('empty')}</span>
          </p>
        </div>
        <div className="set-head-actions">
          <div className="set-search-wrap">
            <input
              ref=${searchRef}
              type="search"
              role="combobox"
              data-shortcut-search="true"
              className="ap-input set-search"
              aria-label="설정 키 검색"
              aria-autocomplete="list"
              aria-haspopup="listbox"
              aria-controls=${slashOpen ? slashMenuId : undefined}
              aria-activedescendant=${activeSlashIndex >= 0 ? slashOptionId(slashMenuId, activeSlashIndex) : undefined}
              aria-expanded=${slashOpen ? 'true' : 'false'}
              placeholder="설정 키 검색 또는 /명령…"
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
          ${canExportWorldConfig && html`
            <button
              type="button"
              className="btn-ghost"
              disabled=${busy !== null}
              onClick=${() => void handleExportWorldConfig()}
            >
              ${busy === 'export' ? '내보내는 중…' : 'Export World Config'}
            </button>
          `}
        </div>
      </header>

      ${!storageSelected && invalidFields.length > 0 && html`
        <div className="set-full set-invalid-fields">
          <span>숫자 입력을 확인하세요.</span>
          ${invalidFields.map((field) => html`
            <button className="btn-ghost" key=${field.full_key} type="button" onClick=${() => focusInvalid(field.full_key)}>
              ${field.label || field.key} (${field.full_key}) 수정
            </button>
          `)}
        </div>
      `}

      ${errorBanner && html`
        <div className="set-full" ref=${errorRef} tabIndex=${-1}><${ErrorState} message=${errorBanner} /></div>
      `}

      <!-- 409 CAS Conflict Alert -->
      ${casConflict && html`
        <section className="ap-error set-full set-conflict" data-testid="settings-cas-conflict" role="alert" ref=${errorRef} tabIndex=${-1}>
          <div>
            <strong>⚠ 409 CAS 충돌 (conflict_cas):</strong> ${casConflict}
          </div>
          <button type="button" className="btn-primary" onClick=${handleReloadAfterConflict}>
            최신 스키마 다시 불러오기
          </button>
        </section>
      `}

      <!-- Applied Patch Receipt -->
      ${applyResult && html`
        <section
          className="wka-card set-full set-receipt"
          data-testid="settings-apply-receipt"
          ref=${resultRef} tabIndex=${-1}
          role="status"
        >
          <div className="set-receipt-title">
            ✓ 저장했습니다 (${reloadScopeNotice(applyResult.reload_scope).label})
          </div>
          <div className="mono set-receipt-meta">
            snapshot_id: ${applyResult.snapshot_id ?? tCommon('empty')} · new_sha256: ${applyResult.new_sha256.slice(0, 16)}
          </div>
          <div className="set-receipt-detail">
            ${reloadScopeNotice(applyResult.reload_scope).detail}
          </div>
        </section>
      `}

      <!-- Dry-Run Diff Preview & Explicit Apply Gate -->
      ${dryRunResult && html`
        <section
          className="wka-card set-full set-dry-run"
          data-testid="settings-dry-run-panel"
        >
          <div className="wka-h set-inspector-head">
            <h2 ref=${resultRef} tabIndex=${-1}>저장하면 바뀌는 것</h2>
            <div className="set-dry-run-actions">
              <button type="button" className="btn-ghost" onClick=${() => {
                setPreview(null)
                previewButton.current?.focus()
              }}>${tCommon('close')}</button>
              <button
                type="button"
                className="btn-primary"
                disabled=${busy !== null || !dryRunResult.changed}
                onClick=${(event: MouseEvent<HTMLButtonElement>) => {
                  rememberSubmitter(event)
                  void handleApplyPatch()
                }}
              >
                ${busy === 'apply' ? '저장하는 중…' : '저장'}
              </button>
            </div>
          </div>

          <${ChangeCards} changes=${previewChanges} />

          ${(() => {
            const notice = reloadScopeNotice(dryRunResult.reload_scope)
            return html`
              <div
                data-testid="settings-reload-scope-notice"
                className=${`set-reload-notice set-reload-notice--${notice.tone}`}
              >
                <strong>${notice.label}:</strong> ${notice.detail}
              </div>
            `
          })()}

          ${dryRunResult.validation_warnings.length > 0 && html`
            <div className="ap-error sev-warn">
              ${dryRunResult.validation_warnings.map((w, i) => html`<div key=${i}>⚠ ${w}</div>`)}
            </div>
          `}

          ${dryRunResult.unified_diff
            ? html`
              <details className="set-diff-details">
                <summary>파일에서 바뀌는 줄</summary>
                ${renderUnifiedDiff(dryRunResult.unified_diff)}
              </details>
            `
            : html`<${EmptyState} compact message="파일에서 바뀌는 줄이 없습니다." />`}
        </section>
      `}

      `}

      <${SettingsCategoryNav}
        items=${categoryChoices}
        current=${connectorsSelected
          ? connectorsTab.id
          : storageSelected
            ? storageTab.id
            : advancedSelected
              ? advancedTab.id
              : effectiveSearchQuery
                ? ''
                : summaryOpen ? SETTINGS_SUMMARY_ID : activeCategory?.id ?? ''}
        onSelect=${selectCategory}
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
        label="설정 카테고리 사이드바 너비 조절"
        className="set-split-handle"
        testId="settings-split-handle"
      />

      ${connectorsSelected
        ? html`<${ConnectorsPanel}
            connector=${routeQuery.connector}
            keeper=${routeQuery.keeper}
            onNavigate=${props.onNavigate}
          />`
        : storageSelected
          ? html`<${SharedStoragePanel} keeper=${routeQuery.keeper} />`
          : advancedSelected
            ? html`
              <section className="set-card-b set-inspector set-advanced-panel" aria-label="고급 런타임 설정" data-testid="settings-advanced-panel">
                <div className="wka-h set-inspector-head">
                  <h2>${advancedTab.label}</h2>
                </div>
                <${RuntimeConfigTab} route=${runtimeConfigRoute} />
              </section>
            `
            : html`
      <section className="set-card-b set-inspector" aria-label="속성 인스펙터">
        <div className="wka-h set-inspector-head">
          <h2>
            ${effectiveSearchQuery
              ? `검색 결과: "${effectiveSearchQuery}" (${visibleFields.length})`
              : activeCategory ? settingsCategoryLabel(activeCategory.id, activeCategory.title) : summaryOpen ? '요약' : '설정'}
          </h2>
          <div className="set-inspector-actions">
            <button
              type="button"
              className="btn-ghost btn-sm set-key-path-toggle"
              aria-pressed=${showKeyPaths ? 'true' : 'false'}
              data-testid="settings-toggle-key-paths"
              title="각 설정의 TOML 키 경로를 카드와 요약에 함께 표시합니다."
              onClick=${() => setShowKeyPaths((v) => !v)}
            >
              키 경로 표시
            </button>
            ${!(summaryOpen && !effectiveSearchQuery) && html`
              <${SegmentedControl}
                ariaLabel="설정 보기 방식"
                testId="settings-view-mode"
                value=${viewMode}
                onChange=${setViewMode}
                options=${[
                  { value: 'cards', label: tCommon('viewCards'), testId: 'settings-view-cards' },
                  { value: 'table', label: tCommon('viewTable'), testId: 'settings-view-table' },
                ]}
              />
            `}
            <${RefreshButton} label="스키마 새로고침" onRefresh=${() => loadSchema('manual')} />
          </div>
        </div>

        ${!effectiveSearchQuery && visibleFields.length > 0 && (activeCategory?.id === 'general' || activeCategory?.id === 'providers') && html`
          <button type="button" className="sr-only" onClick=${() => fieldsRef.current?.focus()}>설정 항목으로 이동</button>
        `}
        ${(activeCategory?.id === 'general' && !effectiveSearchQuery) && html`<${AppearancePanel} />`}
        ${(target === 'runtime' && activeCategory?.id === 'providers' && !effectiveSearchQuery) && html`
          <${HostProvidersPanel} onNavigate=${props.onNavigate} onSaved=${() => void loadSchema('manual')} />
        `}
        ${(target === 'runtime' && activeCategory?.id === 'voice' && !effectiveSearchQuery) && html`
          <nav className="flex flex-wrap gap-2" aria-label="연동 설정">
            <a className="btn-ghost" href=${`#${ROUTE.settingsConnectors}`}>커넥터 및 바인딩</a>
            <a className="btn-ghost" href=${`#${ROUTE.settings}?section=params`}>실시간 파라미터</a>
          </nav>
        `}

        ${schemaObs.kind === 'loading' && html`<${LoadingState}>설정 스키마 불러오는 중…<//>`}
        ${schemaObs.kind === 'failed' && html`
          <${ErrorState}
            message=${schemaObs.error.kind === 'forbidden'
              ? '관리자(Admin) 권한이 필요한 설정 스키마입니다 (HTTP 403).'
              : `설정 스키마 조회 실패 · ${readFailureMessage(schemaObs.error)}`}
          />
        `}

        ${summaryOpen && !effectiveSearchQuery && schemaObs.kind === 'value' && html`
          <${SettingsSummary} categories=${summaryCategories} onOpenField=${openChangedField} showKeyPath=${keyPathsVisible} />
        `}

        ${schemaObs.kind === 'value' && visibleFields.length === 0 && !(summaryOpen && !effectiveSearchQuery) && html`
          <${EmptyState} compact message="이 카테고리에 표시할 설정 필드가 없습니다." />
        `}

        ${visibleFields.length > 0 && html`
          <div className="set-field-groups" ref=${fieldsRef} role="group" aria-label="설정 항목" tabIndex=${-1}>
            ${fieldGroups ? renderFieldGroups(fieldGroups) : renderFields(visibleFields, '검색 결과')}
            ${catalogFields.length > 0 && html`
              <${SettingsCatalog}
                fields=${catalogFields}
                openKey=${openCatalogKey}
                onOpen=${openCatalog}
                stagedKeys=${stagedKeys}
                renderFields=${renderFields}
                controlIdOf=${fieldId}
              />
            `}
          </div>
        `}

        <${SettingsSaveBar}
          count=${adminLocked ? 0 : drafts.length}
          missing=${missingDrafts}
          onDropMissing=${dropMissingDraft}
          busy=${busy}
          blocked=${stagedCount === 0 || hasInvalidNumber || !schemaData}
          previewButtonRef=${previewButton}
          onDiscard=${() => {
            // The bar leaves with the edits. Focus moves to the field list, or
            // to search when the page draws no field.
            const focusTarget = fieldsRef.current ?? searchRef.current
            focusTarget?.focus()
            forgetSettingsDrafts(target)
            setPreview(null)
          }}
          onPreview=${(event: MouseEvent<HTMLButtonElement>) => {
            rememberSubmitter(event)
            void handlePreviewDiff()
          }}
        />
      </section>
      `}
    </div>
  `
}

export default SettingsWorkspace
