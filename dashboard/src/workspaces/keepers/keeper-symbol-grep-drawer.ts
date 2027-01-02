/**
 * Lazy-loaded Symbol Lookup & Workspace Grep Drawer for Keeper IDE panels.
 *
 * Imports `keeper-symbol-grep-drawer.css` exclusively here so it stays out of
 * boot, `app-core`, and `keepers` shell bundles.
 *
 * Consumes:
 * - `GET /api/v1/lsp/symbol-lookup?keeper=<k>&symbol=<s>[&path=<p>]`
 *   (CanAdmin, `{ ok, data }`, 0 stopped-VM boots -> 503 `workspace_sandbox_not_running`).
 * - `GET /api/v1/workspace/search?keeper=<k>&path=<dir>&q=<q>&ignore_case=<0|1>`
 *   (flat JSON, searches a Git repository directory in the Keeper's sandbox).
 */

import './keeper-symbol-grep-drawer.css'
import { useCallback, useEffect, useId, useMemo, useRef, useState, type FormEvent, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import {
  apiRequest,
  authSession,
  canAccessAdmin,
  currentPermissionRevision,
  currentSessionEpoch,
  isEpochCurrent,
  isMoot,
  permissionRevision,
  resourceCache,
  sessionEpoch,
  type ApiError,
  type AuthSession,
} from '../../core'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import { html } from '../../lib/html'
import { isDismissEscape, keyboardNavigationIndex } from '../../lib/keyboard'
import {
  describeWireType,
  expectNullableStringField,
  expectRecordElements,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectStringElements,
  expectWireRecord,
} from '../../lib/wire-decode'
import { workFoldersKey, type WorkFolders } from './keeper-changed-files-api'
import { gitReadFailureText } from './keeper-file-history-api'
import { sandboxFailureText } from './keeper-files-api'

export type SymbolGrepMode = 'symbol' | 'grep'

export interface SymbolDefinitionEntry {
  readonly path: string
  readonly line: number
  readonly declaration: string | null
  readonly comment: string | null
}

export interface SymbolOtherPlace {
  readonly path: string
  readonly lines: readonly number[]
}

export interface SymbolLookupData {
  readonly symbol: string
  readonly path: string | null
  readonly definitions: readonly SymbolDefinitionEntry[]
  readonly other_places: readonly SymbolOtherPlace[]
  readonly truncated: boolean
  readonly definitions_complete: boolean
  readonly notes: readonly string[]
}

export interface WorkspaceSearchMatch {
  readonly path: string
  readonly line: number
  readonly text: string
}

export interface WorkspaceSearchData {
  readonly root: string
  readonly query: string
  readonly ignore_case: boolean
  readonly matches: readonly WorkspaceSearchMatch[]
  readonly truncated: boolean
}

export interface KeeperSymbolGrepDrawerProps {
  readonly keeperName: string
  readonly currentPath?: string | null
  readonly initialQuery?: string | null
  readonly onOpenLocation: (path: string, line: number) => void
  readonly onClose: () => void
}

const SYMBOL_CONTEXT = 'GET /api/v1/lsp/symbol-lookup'
const SEARCH_CONTEXT = 'GET /api/v1/workspace/search'
const SYMBOL_MAX_BYTES = 200
const GREP_MIN_BYTES = 2
const GREP_MAX_BYTES = 200
const utf8Encoder = new TextEncoder()
const SYMBOL_GREP_MODES: readonly SymbolGrepMode[] = ['symbol', 'grep']

function expectBooleanField(rec: Record<string, unknown>, field: string, context: string): boolean {
  const value = rec[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 필수 참/거짓입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectPositiveInt(value: unknown, field: string, context: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 1) {
    throw new Error(`${context}: "${field}" 필드는 1 이상의 정수여야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

export function decodeSymbolLookupData(raw: unknown): SymbolLookupData {
  const rec = expectWireRecord(raw, SYMBOL_CONTEXT)
  const definitions = expectRecordElements(
    expectRequiredArrayField(rec, 'definitions', SYMBOL_CONTEXT),
    'definitions',
    SYMBOL_CONTEXT,
  ).map((item, idx) => {
    const where = `${SYMBOL_CONTEXT} definitions[${idx}]`
    return {
      path: expectRequiredStringField(item, 'path', where),
      line: expectPositiveInt(item['line'], 'line', where),
      declaration: expectNullableStringField(item, 'declaration', where),
      comment: expectNullableStringField(item, 'comment', where),
    }
  })
  const otherPlaces = expectRecordElements(
    expectRequiredArrayField(rec, 'other_places', SYMBOL_CONTEXT),
    'other_places',
    SYMBOL_CONTEXT,
  ).map((item, idx) => {
    const where = `${SYMBOL_CONTEXT} other_places[${idx}]`
    const rawLines = expectRequiredArrayField(item, 'lines', where)
    const lines = rawLines.map((line, lIdx) => expectPositiveInt(line, `lines[${lIdx}]`, where))
    return {
      path: expectRequiredStringField(item, 'path', where),
      lines,
    }
  })
  const notes = expectStringElements(
    expectRequiredArrayField(rec, 'notes', SYMBOL_CONTEXT),
    'notes',
    SYMBOL_CONTEXT,
  )
  return {
    symbol: expectRequiredStringField(rec, 'symbol', SYMBOL_CONTEXT),
    path: expectNullableStringField(rec, 'path', SYMBOL_CONTEXT),
    definitions,
    other_places: otherPlaces,
    truncated: expectBooleanField(rec, 'truncated', SYMBOL_CONTEXT),
    definitions_complete: expectBooleanField(rec, 'definitions_complete', SYMBOL_CONTEXT),
    notes,
  }
}

export function decodeWorkspaceSearchData(raw: unknown): WorkspaceSearchData {
  const rec = expectWireRecord(raw, SEARCH_CONTEXT)
  const matches = expectRecordElements(
    expectRequiredArrayField(rec, 'matches', SEARCH_CONTEXT),
    'matches',
    SEARCH_CONTEXT,
  ).map((item, idx) => {
    const where = `${SEARCH_CONTEXT} matches[${idx}]`
    return {
      path: expectRequiredStringField(item, 'path', where),
      line: expectPositiveInt(expectRequiredNumberField(item, 'line', where), 'line', where),
      text: expectRequiredStringField(item, 'text', where),
    }
  })
  return {
    root: expectRequiredStringField(rec, 'root', SEARCH_CONTEXT),
    query: expectRequiredStringField(rec, 'query', SEARCH_CONTEXT),
    ignore_case: expectBooleanField(rec, 'ignore_case', SEARCH_CONTEXT),
    matches,
    truncated: expectBooleanField(rec, 'truncated', SEARCH_CONTEXT),
  }
}

export function symbolLookupFailureText(error: ApiError): string {
  if (error.kind === 'forbidden' || error.status === 403) {
    return '심볼 조회는 운영자(관리자) 세션에서만 사용할 수 있습니다.'
  }
  if (error.code === SERVER_BOOTING_CODE) return error.message
  if (error.code === 'workspace_sandbox_not_running') {
    return 'Keeper의 샌드박스가 꺼져 있습니다. 꺼진 VM을 부팅하지 않으므로 Keeper가 턴을 돌면 다시 조회할 수 있습니다.'
  }
  if (error.code === 'workspace_sandbox_not_read') {
    return error.message || 'Keeper의 샌드박스를 읽지 못했습니다. 까닭은 서버 로그에 있습니다.'
  }
  if (error.code === 'workspace_file_unavailable' || error.status === 404) {
    return '요청한 Keeper 또는 경로를 샌드박스에서 찾지 못했습니다.'
  }
  if (error.code === 'workspace_file_changed' || error.status === 409) {
    return '조회 중 대상 경로가 변경되었습니다. 다시 시도하세요.'
  }
  if (error.code === 'invalid_path' || error.code === 'invalid_request' || error.status === 400) {
    return error.message || '심볼 또는 경로 형식이 올바르지 않습니다.'
  }
  if (error.status === 502) {
    return '샌드박스 심볼 검색(rg/ctags)이 실패했습니다. 잠시 후 다시 시도하세요.'
  }
  return error.message
}

export function workspaceSearchFailureText(error: ApiError): string {
  const sandbox = sandboxFailureText(error)
  if (sandbox !== null) return sandbox
  if (
    error.code === 'workspace_keeper_git_not_run'
    || error.code === 'workspace_sandbox_without_git'
    || error.code === 'workspace_git_failed'
  ) {
    return gitReadFailureText(error)
  }
  if (error.status === 404) {
    return error.message || '검색할 Git 저장소 폴더를 찾지 못했습니다. 경로 범위에 저장소 폴더를 입력하세요.'
  }
  if (error.status === 400) {
    return error.message || '검색어 또는 경로가 올바르지 않습니다.'
  }
  return error.message
}

function accountScopeKey(session: AuthSession): string {
  if (session.kind === 'signed_in') {
    return `signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}:${session.contentAccess ?? ''}`
  }
  return session.kind
}

function parentDirOf(path: string | null | undefined): string {
  if (!path) return ''
  const idx = path.lastIndexOf('/')
  return idx > 0 ? path.slice(0, idx) : ''
}

function hasControlChars(text: string): boolean {
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i)
    if (code < 0x20 || code === 0x7f) return true
  }
  return false
}

type DrawerResultState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading'; readonly mode: SymbolGrepMode; readonly query: string }
  | { readonly kind: 'symbol'; readonly data: SymbolLookupData }
  | { readonly kind: 'grep'; readonly data: WorkspaceSearchData }
  | { readonly kind: 'error'; readonly mode: SymbolGrepMode; readonly message: string; readonly code: string | null }

export function KeeperSymbolGrepDrawer(props: KeeperSymbolGrepDrawerProps) {
  const epoch = sessionEpoch.value
  const permRev = permissionRevision.value
  const scopeKey = accountScopeKey(authSession.value)
  return html`
    <${KeeperSymbolGrepDrawerView}
      key=${JSON.stringify([epoch, permRev, scopeKey, props.keeperName])}
      ...${props}
    />
  `
}

function KeeperSymbolGrepDrawerView(props: KeeperSymbolGrepDrawerProps) {
  const { keeperName, currentPath = null, initialQuery = null, onOpenLocation, onClose } = props
  const session = authSession.value
  const isAdmin = canAccessAdmin(session)
  const [mode, setMode] = useState<SymbolGrepMode>(() => (isAdmin ? 'symbol' : 'grep'))
  const [query, setQuery] = useState<string>(() => initialQuery?.trim() ?? '')
  const [scopePath, setScopePath] = useState<string>('')
  const [ignoreCase, setIgnoreCase] = useState<boolean>(false)
  const [validationError, setValidationError] = useState<string | null>(null)
  const [state, setState] = useState<DrawerResultState>({ kind: 'idle' })

  const queryInputId = useId()
  const scopeInputId = useId()

  const drawerRef = useRef<HTMLElement>(null)
  const queryInputRef = useRef<HTMLInputElement>(null)
  const focusQueryAfterSwitchRef = useRef(false)
  const mountedRef = useRef(true)
  const controllerRef = useRef<AbortController | null>(null)
  const requestSeqRef = useRef(0)

  const cancelInflight = useCallback(() => {
    requestSeqRef.current += 1
    if (controllerRef.current !== null) {
      controllerRef.current.abort()
      controllerRef.current = null
    }
  }, [])

  useEffect(() => {
    mountedRef.current = true
    const drawer = drawerRef.current
    if (drawer && typeof drawer.scrollIntoView === 'function') {
      drawer.scrollIntoView({ block: 'nearest' })
    }
    const input = queryInputRef.current
    if (input) {
      input.focus({ preventScroll: true })
    } else {
      drawer?.focus({ preventScroll: true })
    }
    return () => {
      mountedRef.current = false
      cancelInflight()
    }
  }, [cancelInflight])

  const foldersObs = resourceCache.observe<WorkFolders>(workFoldersKey(keeperName)).value
  const checkoutFolders = useMemo(
    () => (foldersObs.kind === 'value' ? foldersObs.data.folders.map((f) => f.path) : []),
    [foldersObs],
  )
  const currentDir = useMemo(() => parentDirOf(currentPath), [currentPath])
  const defaultGrepPath = useMemo(() => {
    if (currentPath) {
      const matchedFolder = checkoutFolders.find(
        (folder) => currentPath === folder || currentPath.startsWith(`${folder}/`),
      )
      if (matchedFolder !== undefined) return matchedFolder
    }
    if (checkoutFolders.length > 0) return checkoutFolders[0]!
    return currentDir
  }, [checkoutFolders, currentDir, currentPath])

  const effectiveGrepPath = scopePath.trim() !== '' ? scopePath.trim() : defaultGrepPath

  const switchMode = (nextMode: SymbolGrepMode) => {
    if (nextMode === mode) return
    cancelInflight()
    setMode(nextMode)
    setValidationError(null)
    setState({ kind: 'idle' })
  }

  const executeLookup = useCallback(async (
    runMode: SymbolGrepMode,
    rawQuery: string,
    rawScope: string,
    runIgnoreCase: boolean,
  ) => {
    const trimmed = rawQuery.trim()
    setValidationError(null)

    if (runMode === 'symbol') {
      if (!canAccessAdmin(authSession.peek())) {
        setState({ kind: 'idle' })
        return
      }
      const bytes = utf8Encoder.encode(trimmed).length
      if (trimmed.length === 0) {
        setValidationError('조회할 심볼 이름을 입력하세요.')
        return
      }
      if (hasControlChars(trimmed)) {
        setValidationError('심볼 이름에는 줄바꿈이나 제어 문자를 넣을 수 없습니다.')
        return
      }
      if (bytes > SYMBOL_MAX_BYTES) {
        setValidationError(`심볼 이름은 최대 ${SYMBOL_MAX_BYTES}바이트까지 입력할 수 있습니다.`)
        return
      }
    } else {
      const bytes = utf8Encoder.encode(trimmed).length
      if (bytes < GREP_MIN_BYTES) {
        setValidationError(`검색어는 최소 ${GREP_MIN_BYTES}바이트 이상 입력하세요.`)
        return
      }
      if (hasControlChars(trimmed)) {
        setValidationError('검색어에는 줄바꿈이나 제어 문자를 넣을 수 없습니다.')
        return
      }
      if (bytes > GREP_MAX_BYTES) {
        setValidationError(`검색어는 최대 ${GREP_MAX_BYTES}바이트까지 입력할 수 있습니다.`)
        return
      }
    }

    cancelInflight()
    const seq = ++requestSeqRef.current
    const startEpoch = currentSessionEpoch()
    const startPermRev = currentPermissionRevision()
    const startAccount = accountScopeKey(authSession.peek())
    const controller = new AbortController()
    controllerRef.current = controller

    setState({ kind: 'loading', mode: runMode, query: trimmed })

    const isStale = () =>
      !mountedRef.current
      || seq !== requestSeqRef.current
      || !isEpochCurrent(startEpoch)
      || currentPermissionRevision() !== startPermRev
      || accountScopeKey(authSession.peek()) !== startAccount

    if (runMode === 'symbol') {
      const params = new URLSearchParams({
        keeper: keeperName,
        symbol: trimmed,
      })
      const trimmedScope = rawScope.trim()
      if (trimmedScope.length > 0) params.set('path', trimmedScope)
      const res = await apiRequest<SymbolLookupData>({
        method: 'GET',
        path: `/api/v1/lsp/symbol-lookup?${params}`,
        envelope: 'ok_data',
        decode: decodeSymbolLookupData,
        signal: controller.signal,
      })
      if (isStale()) return
      controllerRef.current = null
      if (!res.ok) {
        if (isMoot(res.error)) return
        setState({
          kind: 'error',
          mode: 'symbol',
          message: symbolLookupFailureText(res.error),
          code: res.error.code,
        })
        return
      }
      setState({ kind: 'symbol', data: res.value })
      return
    }

    const searchPath = rawScope.trim() !== '' ? rawScope.trim() : defaultGrepPath
    const params = new URLSearchParams({
      keeper: keeperName,
      path: searchPath,
      q: trimmed,
      ignore_case: runIgnoreCase ? '1' : '0',
    })
    const res = await apiRequest<WorkspaceSearchData>({
      method: 'GET',
      path: `/api/v1/workspace/search?${params}`,
      envelope: 'flat',
      decode: decodeWorkspaceSearchData,
      signal: controller.signal,
    })
    if (isStale()) return
    controllerRef.current = null
    if (!res.ok) {
      if (isMoot(res.error)) return
      setState({
        kind: 'error',
        mode: 'grep',
        message: workspaceSearchFailureText(res.error),
        code: res.error.code,
      })
      return
    }
    setState({ kind: 'grep', data: res.value })
  }, [cancelInflight, defaultGrepPath, keeperName])

  const handleSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    void executeLookup(mode, query, scopePath, ignoreCase)
  }

  const handleKeyDown = (event: ReactKeyboardEvent<HTMLElement>) => {
    if (!isDismissEscape(event)) return
    event.preventDefault()
    event.stopPropagation()
    onClose()
  }

  const isSymbolBlockedForNonAdmin = mode === 'symbol' && !isAdmin

  useEffect(() => {
    if (!focusQueryAfterSwitchRef.current || isSymbolBlockedForNonAdmin) return
    focusQueryAfterSwitchRef.current = false
    queryInputRef.current?.focus({ preventScroll: true })
  }, [mode, isSymbolBlockedForNonAdmin])

  const handleModeTabKeyDown = (event: ReactKeyboardEvent<HTMLButtonElement>, idx: number) => {
    const next = keyboardNavigationIndex(event, 'horizontal', idx, SYMBOL_GREP_MODES.length, true)
    if (next === null) return
    event.preventDefault()
    const nextMode = SYMBOL_GREP_MODES[next]!
    switchMode(nextMode)
    const tabs = event.currentTarget.parentElement?.querySelectorAll<HTMLButtonElement>('[role="tab"]')
    tabs?.[next]?.focus()
  }

  return html`
    <section
      ref=${drawerRef}
      tabIndex=${-1}
      className="kp-symgrep-drawer"
      aria-label="심볼 조회 및 텍스트 검색"
      data-testid="keeper-symbol-grep-drawer"
      data-mode=${mode}
      onKeyDown=${handleKeyDown}
    >
      <header className="kp-symgrep-head">
        <div className="kp-symgrep-tabs" role="tablist" aria-label="검색 모드">
          <button
            type="button"
            role="tab"
            tabIndex=${mode === 'symbol' ? 0 : -1}
            aria-selected=${mode === 'symbol' ? 'true' : 'false'}
            className=${`kp-symgrep-tab${mode === 'symbol' ? ' is-active' : ''}`}
            data-testid="symgrep-mode-symbol"
            onKeyDown=${(event: ReactKeyboardEvent<HTMLButtonElement>) => handleModeTabKeyDown(event, 0)}
            onClick=${() => switchMode('symbol')}
          >심볼 조회</button>
          <button
            type="button"
            role="tab"
            tabIndex=${mode === 'grep' ? 0 : -1}
            aria-selected=${mode === 'grep' ? 'true' : 'false'}
            className=${`kp-symgrep-tab${mode === 'grep' ? ' is-active' : ''}`}
            data-testid="symgrep-mode-grep"
            onKeyDown=${(event: ReactKeyboardEvent<HTMLButtonElement>) => handleModeTabKeyDown(event, 1)}
            onClick=${() => switchMode('grep')}
          >텍스트 검색 (Grep)</button>
        </div>
        <button
          type="button"
          className="rich-code-btn"
          data-testid="symgrep-close-btn"
          onClick=${onClose}
        >닫기</button>
      </header>

      ${isSymbolBlockedForNonAdmin
        ? html`
            <div className="kp-symgrep-notice" role="status" data-testid="symbol-lookup-admin-only">
              <span>심볼 조회는 운영자(관리자) 세션에서만 사용할 수 있습니다. 텍스트 검색(Grep) 탭을 이용하세요.</span>
              <button
                type="button"
                className="rich-code-btn"
                onClick=${() => {
                  focusQueryAfterSwitchRef.current = true
                  switchMode('grep')
                }}
              >텍스트 검색으로 전환</button>
            </div>
          `
        : html`
            <form className="kp-symgrep-form" onSubmit=${handleSubmit} data-testid="symgrep-form">
              <div className="kp-symgrep-row">
                <label className="sr-only" htmlFor=${queryInputId}>
                  ${mode === 'symbol' ? '심볼 이름' : '검색어'}
                </label>
                <input
                  ref=${queryInputRef}
                  id=${queryInputId}
                  type="search"
                  className="kp-symgrep-input mono"
                  data-testid="symgrep-query-input"
                  value=${query}
                  placeholder=${mode === 'symbol'
                    ? '심볼 이름 (예: handle_git_diff_get)'
                    : '고정 문자열 검색 (2바이트 이상)'}
                  onChange=${(event: Event) => {
                    setQuery((event.currentTarget as HTMLInputElement).value)
                    if (validationError !== null) setValidationError(null)
                  }}
                />
                <button
                  type="submit"
                  className="rich-code-btn is-primary"
                  data-testid="symgrep-submit-btn"
                  disabled=${state.kind === 'loading'}
                  aria-busy=${state.kind === 'loading'}
                >${state.kind === 'loading' ? '검색 중…' : '검색'}</button>
              </div>

              <div className="kp-symgrep-row kp-symgrep-scope-row">
                <label className="kp-symgrep-scope-label" htmlFor=${scopeInputId}>경로 범위</label>
                <input
                  id=${scopeInputId}
                  type="text"
                  className="kp-symgrep-scope-input mono"
                  data-testid="symgrep-scope-input"
                  value=${scopePath}
                  placeholder=${mode === 'symbol'
                    ? '전체 샌드박스 (선택: 하위 폴더/파일)'
                    : effectiveGrepPath ? `기본: ${effectiveGrepPath}` : 'Git 저장소 폴더 경로'}
                  onChange=${(event: Event) => setScopePath((event.currentTarget as HTMLInputElement).value)}
                />
                ${mode === 'grep' && html`
                  <label className="kp-symgrep-checkbox">
                    <input
                      type="checkbox"
                      data-testid="symgrep-ignore-case"
                      checked=${ignoreCase}
                      onChange=${(event: Event) => setIgnoreCase((event.currentTarget as HTMLInputElement).checked)}
                    />
                    <span>대소문자 무시</span>
                  </label>
                `}
              </div>

              ${(checkoutFolders.length > 0 || currentDir !== '') && html`
                <div className="kp-symgrep-quick-scopes">
                  ${scopePath.trim() !== '' && html`
                    <button
                      type="button"
                      className="kp-symgrep-scope-chip"
                      onClick=${() => setScopePath('')}
                    >기본 범위</button>
                  `}
                  ${currentDir !== '' && html`
                    <button
                      type="button"
                      className="kp-symgrep-scope-chip mono"
                      onClick=${() => setScopePath(currentDir)}
                    >현재 폴더 (${currentDir})</button>
                  `}
                  ${checkoutFolders.slice(0, 4).map((folder) => html`
                    <button
                      key=${folder}
                      type="button"
                      className="kp-symgrep-scope-chip mono"
                      onClick=${() => setScopePath(folder)}
                    >${folder}</button>
                  `)}
                </div>
              `}
            </form>
          `}

      ${validationError !== null && html`
        <p className="kp-symgrep-error" role="alert" data-testid="symgrep-validation-error">${validationError}</p>
      `}

      <div className="kp-symgrep-body">
        ${state.kind === 'loading' && html`
          <p className="kp-symgrep-status" role="status" data-testid="symgrep-loading">
            ${state.mode === 'symbol'
              ? `"${state.query}" 심볼 정의와 참조를 찾는 중…`
              : `"${state.query}" 문자열을 검색하는 중…`}
          </p>
        `}

        ${state.kind === 'error' && html`
          <div className="kp-symgrep-error" role="alert" data-testid="symgrep-error" data-error-code=${state.code ?? undefined}>
            <span>${state.message}</span>
            <button
              type="button"
              className="rich-code-btn"
              data-testid="symgrep-retry-btn"
              onClick=${() => void executeLookup(state.mode, query, scopePath, ignoreCase)}
            >다시 시도</button>
          </div>
        `}

        ${state.kind === 'symbol' && (() => {
          const { data } = state
          const hasAnyHits = data.definitions.length > 0 || data.other_places.length > 0
          // Server sets `truncated = search_truncated || not definitions_complete`,
          // so only report result-cap truncation when definitions were otherwise complete.
          const capTruncated = data.truncated && data.definitions_complete
          return html`
          <div className="kp-symgrep-results" data-testid="symgrep-symbol-results">
            ${!data.definitions_complete && html`
              <p className="kp-symgrep-warn" role="status" data-testid="symgrep-defs-incomplete">
                정의 목록이 완전히 수집되지 않았습니다 (일부 파일 미확인 또는 조회 시간 초과). 경로 범위를 좁혀 다시 검색하세요.
              </p>
            `}
            ${capTruncated && html`
              <p className="kp-symgrep-warn" role="status" data-testid="symgrep-truncated">
                ${hasAnyHits
                  ? '검색 결과가 상한에 도달해 일부만 표시됩니다. 경로 범위를 좁혀 다시 검색하세요.'
                  : '검색 대상이 상한에 도달해 전체 범위를 끝까지 확인하지 못했습니다. 경로 범위를 좁혀 다시 검색하세요.'}
              </p>
            `}
            ${data.notes.length > 0 && html`
              <ul className="kp-symgrep-notes" data-testid="symgrep-notes">
                ${data.notes.map((note, idx) => html`<li key=${idx}>${note}</li>`)}
              </ul>
            `}

            ${!hasAnyHits
              ? html`
                  <p className="kp-symgrep-empty" data-testid="symgrep-empty">
                    ${data.truncated || !data.definitions_complete
                      ? `"${data.symbol}" 심볼을 확인된 범위에서 찾지 못했습니다.`
                      : `"${data.symbol}" 심볼을 찾지 못했습니다.`}
                  </p>
                `
              : html`
                  ${data.definitions.length > 0 && html`
                    <div className="kp-symgrep-group">
                      <h4 className="kp-symgrep-group-title">정의 ${data.definitions.length}</h4>
                      <ul className="kp-symgrep-list">
                        ${data.definitions.map((def, idx) => html`
                          <li key=${`${def.path}:${def.line}:${idx}`} className="kp-symgrep-item">
                            <button
                              type="button"
                              className="kp-symgrep-loc-btn mono"
                              data-testid="symbol-def-item"
                              onClick=${() => onOpenLocation(def.path, def.line)}
                            >${def.path}:${def.line}</button>
                            ${def.declaration !== null && html`
                              <code className="kp-symgrep-preview mono">${def.declaration}</code>
                            `}
                            ${def.comment !== null && html`
                              <span className="kp-symgrep-comment">${def.comment}</span>
                            `}
                          </li>
                        `)}
                      </ul>
                    </div>
                  `}

                  ${data.other_places.length > 0 && html`
                    <div className="kp-symgrep-group">
                      <h4 className="kp-symgrep-group-title">다른 위치 ${data.other_places.length}개 파일</h4>
                      <ul className="kp-symgrep-list">
                        ${data.other_places.map((place) => html`
                          <li key=${place.path} className="kp-symgrep-place">
                            <span className="kp-symgrep-place-path mono" title=${place.path}>${place.path}</span>
                            <div className="kp-symgrep-place-lines">
                              ${place.lines.map((line) => html`
                                <button
                                  key=${line}
                                  type="button"
                                  className="kp-symgrep-line-chip mono"
                                  data-testid="symbol-ref-line"
                                  onClick=${() => onOpenLocation(place.path, line)}
                                >:${line}</button>
                              `)}
                            </div>
                          </li>
                        `)}
                      </ul>
                    </div>
                  `}
                `}
          </div>
        `
        })()}

        ${state.kind === 'grep' && html`
          <div className="kp-symgrep-results" data-testid="symgrep-grep-results">
            <div className="kp-symgrep-meta mono">
              <span>${state.data.matches.length}건${state.data.root ? ` · ${state.data.root}` : ''}</span>
              ${state.data.truncated && html`<span className="kp-symgrep-warn-inline" data-testid="symgrep-truncated">일부 생략됨</span>`}
            </div>
            ${state.data.matches.length === 0
              ? html`
                  <p className="kp-symgrep-empty" data-testid="symgrep-empty">
                    "${state.data.query}" 일치 항목이 없습니다.
                  </p>
                `
              : html`
                  <ul className="kp-symgrep-list">
                    ${state.data.matches.map((match, idx) => html`
                      <li key=${`${match.path}:${match.line}:${idx}`} className="kp-symgrep-item">
                        <button
                          type="button"
                          className="kp-symgrep-loc-btn mono"
                          data-testid="grep-match-item"
                          onClick=${() => onOpenLocation(match.path, match.line)}
                        >${match.path}:${match.line}</button>
                        <code className="kp-symgrep-preview mono">${match.text}</code>
                      </li>
                    `)}
                  </ul>
                `}
          </div>
        `}
      </div>
    </section>
  `
}
