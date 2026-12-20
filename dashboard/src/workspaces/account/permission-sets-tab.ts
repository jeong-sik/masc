/**
 * Account → Permission Sets: Admin CRUD for narrowing Member permissions and
 * Runtime/Effect scopes (RFC #57350 §2, §6 L6, §8 Q4 & Q6).
 *
 * Wired to `lib/auth/login_permission_set_routes.mli`:
 * - `GET /api/v1/auth/permission-sets`
 * - `POST /api/v1/auth/permission-sets`
 * - `PUT /api/v1/auth/permission-sets/:id`
 * - `DELETE /api/v1/auth/permission-sets/:id` (409 when held by any non-deleted principal)
 *
 * Per RFC §8 Q4, `channels` is always `"all"` on the server and is never shown
 * or transmitted by this screen.
 */

import { html } from '../../lib/html'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import './account-ux.css'
import {
  AccountFilterBar,
  matchesAccountQuery,
  useAccountListNav,
  useAccountSlashSearchFocus,
} from './account-keyboard'
import { permissionWords } from './member-access'
import {
  ALL_EFFECT_NAMES,
  ALL_PERMISSION_NAMES,
  MEMBER_PERMISSION_NAMES,
  createPermissionSet,
  deletePermissionSet,
  listPermissionSets,
  revisePermissionSet,
  serializePermissionSetDraft,
  type PatReach,
  type PermissionSetRecord,
} from './wire'

const ADMIN_ONLY_PERMISSIONS: readonly string[] = ALL_PERMISSION_NAMES.filter(
  (name) => !MEMBER_PERMISSION_NAMES.includes(name),
)

const EFFECT_WORDS: Readonly<Record<string, string>> = Object.freeze({
  admin_disable_block: '관리자 차단/비활성화',
  invoke_model: '모델 호출',
  manage_machine_shared: '공용 머신 관리',
  manage_operator_keeper: '운영자 Keeper 관리',
  manage_own_grant: '내 grant 관리',
  manage_own_keeper: '내 Keeper 관리',
  manage_own_provider: '내 프로바이더 관리',
  manage_own_runtime: '내 Runtime 관리',
  read_audit_metadata: '감사 메타데이터 읽기',
  read_state: '상태 읽기',
  use_tool: '도구 사용',
})

type ReachMode = 'all' | 'only'

interface EditorState {
  readonly editingId: string | null
  readonly name: string
  readonly permissions: ReadonlySet<string>
  readonly runtimeMode: ReachMode
  readonly runtimeIdsText: string
  readonly effectMode: ReachMode
  readonly effects: ReadonlySet<string>
}

function emptyEditor(): EditorState {
  return {
    editingId: null,
    name: '',
    permissions: new Set(MEMBER_PERMISSION_NAMES),
    runtimeMode: 'all',
    runtimeIdsText: '',
    effectMode: 'all',
    effects: new Set(ALL_EFFECT_NAMES),
  }
}

function editorFromRecord(record: PermissionSetRecord): EditorState {
  return {
    editingId: record.id,
    name: record.name,
    permissions: new Set(record.permissions),
    runtimeMode: record.scope.runtimes === 'all' ? 'all' : 'only',
    runtimeIdsText: record.scope.runtimes === 'all' ? '' : record.scope.runtimes.join(', '),
    effectMode: record.scope.allowedEffects === 'all' ? 'all' : 'only',
    effects: new Set(record.scope.allowedEffects === 'all' ? ALL_EFFECT_NAMES : record.scope.allowedEffects),
  }
}

function parseRuntimeIds(raw: string): readonly string[] {
  return raw
    .split(/[\s,]+/)
    .map((item) => item.trim())
    .filter((item) => item.length > 0)
}

function formatReach(reach: PatReach, allLabel: string): string {
  if (reach === 'all') return allLabel
  if (reach.length === 0) return '없음 (모두 차단)'
  return reach.join(', ')
}

export function PermissionSetsTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [sets, setSets] = useState<readonly PermissionSetRecord[]>([])
  const [loading, setLoading] = useState(true)
  const [loadedOnce, setLoadedOnce] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [formError, setFormError] = useState<string | null>(null)
  const [saving, setSaving] = useState(false)
  const [busyIds, setBusyIds] = useState<ReadonlySet<string>>(() => new Set())
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)
  const [editor, setEditor] = useState<EditorState>(() => emptyEditor())
  const [query, setQuery] = useState('')
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)
  const sectionRef = useRef<HTMLElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setError(null)
    const res = await listPermissionSets(undefined, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      setSets(res.value)
      setLoadedOnce(true)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setSets([])
    setLoadedOnce(false)
    setError(null)
    setFormError(null)
    setSaving(false)
    setBusyIds(new Set())
    setConfirmDeleteId(null)
    setEditor(emptyEditor())
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload, epoch])

  const togglePermission = (name: string) => {
    setEditor((prev) => {
      const next = new Set(prev.permissions)
      if (next.has(name)) next.delete(name)
      else next.add(name)
      return { ...prev, permissions: next }
    })
  }

  const toggleEffect = (name: string) => {
    setEditor((prev) => {
      const next = new Set(prev.effects)
      if (next.has(name)) next.delete(name)
      else next.add(name)
      return { ...prev, effects: next }
    })
  }

  const applyPresetReadOnly = () => {
    setFormError(null)
    setEditor((prev) => ({
      ...prev,
      permissions: new Set(['CanReadState']),
      effectMode: 'only',
      effects: new Set(['read_state']),
    }))
  }

  const applyPresetMemberDefault = () => {
    setFormError(null)
    setEditor((prev) => ({
      ...prev,
      permissions: new Set(MEMBER_PERMISSION_NAMES),
      runtimeMode: 'all',
      runtimeIdsText: '',
      effectMode: 'all',
      effects: new Set(ALL_EFFECT_NAMES),
    }))
  }

  const handleSubmit = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (saving) return
    const draft = {
      name: editor.name,
      permissions: [...editor.permissions],
      runtimes: editor.runtimeMode === 'all' ? ('all' as const) : parseRuntimeIds(editor.runtimeIdsText),
      allowedEffects: editor.effectMode === 'all' ? ('all' as const) : [...editor.effects],
    }
    try {
      serializePermissionSetDraft(draft)
    } catch (err) {
      setFormError(err instanceof Error ? err.message : '입력을 확인하세요.')
      return
    }
    const startEpoch = currentSessionEpoch()
    setSaving(true)
    setFormError(null)
    setError(null)
    try {
      const editingId = editor.editingId
      const res = editingId === null
        ? await createPermissionSet(draft)
        : await revisePermissionSet(editingId, draft)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setFormError(res.error.message)
        return
      }
      pushShellToast(
        editingId === null
          ? `권한 묶음 생성: ${draft.name.trim()}`
          : `권한 묶음 수정: ${draft.name.trim()}`,
        'success',
      )
      setEditor(emptyEditor())
      await reload()
    } finally {
      if (mountedRef.current) setSaving(false)
    }
  }

  const handleDelete = async (record: PermissionSetRecord) => {
    const startEpoch = currentSessionEpoch()
    setBusyIds((prev) => {
      const next = new Set(prev)
      next.add(record.id)
      return next
    })
    setError(null)
    try {
      const res = await deletePermissionSet(record.id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      pushShellToast(`권한 묶음 삭제: ${record.name}`, 'success')
      setConfirmDeleteId(null)
      if (editor.editingId === record.id) {
        setEditor(emptyEditor())
        setFormError(null)
      }
      await reload()
    } finally {
      if (mountedRef.current) {
        setBusyIds((prev) => {
          if (!prev.has(record.id)) return prev
          const next = new Set(prev)
          next.delete(record.id)
          return next
        })
      }
    }
  }

  const existingAdminPerms = ADMIN_ONLY_PERMISSIONS.filter((name) => editor.permissions.has(name))
  const filteredSets = sets.filter((record) => matchesAccountQuery(query, [
    record.name,
    record.id,
    ...record.permissions,
    ...record.permissions.map(permissionWords),
    ...(record.scope.runtimes === 'all' ? ['모든 Runtime', 'all'] : record.scope.runtimes),
    ...(record.scope.allowedEffects === 'all'
      ? ['모든 Effect', 'all']
      : record.scope.allowedEffects.flatMap((effect) => [effect, EFFECT_WORDS[effect] ?? effect])),
    ...record.holders,
  ]))

  useAccountSlashSearchFocus(searchInputRef, !loading && sets.length > 0)
  const { cursorKey, clearCursor } = useAccountListNav({
    keys: filteredSets.map((record) => record.id),
    rowAttr: 'data-permission-set-id',
    containerRef: sectionRef,
    enabled: !loading && filteredSets.length > 0,
  })

  useEffect(() => {
    setQuery('')
    clearCursor()
  }, [epoch, clearCursor])

  return html`
    <section ref=${sectionRef} className="ap-card" data-testid="account-permission-sets-tab">
      <header className="ap-card-head">
        <div>
          <h2 className="ap-card-title">권한 묶음 (${sets.length})</h2>
          <p className="ap-card-sub">
            구성원(Member)의 권한과 Runtime·Effect 범위를 역할 내에서 제한합니다. 관리자에는 적용되지 않으며, 구성원 화면에서 연결합니다.
          </p>
        </div>
        <div className="ap-acct-actions">
          ${editor.editingId !== null && html`
            <button
              type="button"
              className="btn-ghost"
              data-action="reset-permission-set-form"
              onClick=${() => { setEditor(emptyEditor()); setFormError(null) }}
            >
              새 묶음 만들기
            </button>
          `}
          <button type="button" className="btn-ghost" onClick=${() => { void reload() }}>새로 읽기</button>
        </div>
      </header>

      ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}

      <form
        className="ap-inline-panel ap-inline-panel--col"
        data-testid="permission-set-form"
        style=${{ marginBottom: 'var(--sp-4)' }}
        onSubmit=${(e: SyntheticEvent) => { void handleSubmit(e) }}
      >
        <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
          <strong>
            ${editor.editingId === null
              ? '새 권한 묶음 만들기'
              : html`묶음 수정: <code className="mono">${editor.editingId}</code>`}
          </strong>
          <div className="ap-acct-actions">
            <button type="button" className="btn-ghost" data-action="preset-read-only" onClick=${applyPresetReadOnly}>
              프리셋: 읽기만
            </button>
            <button type="button" className="btn-ghost" data-action="preset-member-default" onClick=${applyPresetMemberDefault}>
              프리셋: 구성원 기본
            </button>
          </div>
        </div>

        ${formError && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${formError}</div>`}

        <label className="ap-field">
          <span>묶음 이름</span>
          <input
            type="text"
            className="ap-input"
            data-field="permission-set-name"
            required
            placeholder="예: 읽기만, Claude 계정만"
            value=${editor.name}
            onInput=${(e: SyntheticEvent) => {
              const name = (e.currentTarget as HTMLInputElement).value
              setEditor((prev) => ({ ...prev, name }))
            }}
          />
        </label>

        <fieldset style=${{ border: 'none', padding: 0, margin: 0 }}>
          <legend style=${{ fontWeight: 500, marginBottom: 'var(--sp-1)' }}>허용할 구성원 권한 (교집합)</legend>
          <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
            ${MEMBER_PERMISSION_NAMES.map((perm) => html`
              <label key=${perm} className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
                <input
                  type="checkbox"
                  data-permission=${perm}
                  checked=${editor.permissions.has(perm)}
                  onChange=${() => togglePermission(perm)}
                />
                <span>${permissionWords(perm)}</span>
                <code className="mono ap-muted">${perm}</code>
              </label>
            `)}
          </div>
          ${existingAdminPerms.length > 0 && html`
            <div style=${{ marginTop: 'var(--sp-2)' }}>
              <span className="ap-muted">이 묶음에 남아 있는 관리자 전용 권한 (구성원에게만 교집합으로 쓰여 실제 부여되지 않음):</span>
              <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)', marginTop: 'var(--sp-1)' }}>
                ${existingAdminPerms.map((perm) => html`
                  <label key=${perm} className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
                    <input
                      type="checkbox"
                      data-permission=${perm}
                      checked=${editor.permissions.has(perm)}
                      onChange=${() => togglePermission(perm)}
                    />
                    <span>${permissionWords(perm)}</span>
                    <code className="mono ap-muted">${perm}</code>
                  </label>
                `)}
              </div>
            </div>
          `}
        </fieldset>

        <fieldset style=${{ border: 'none', padding: 0, margin: 0 }}>
          <legend style=${{ fontWeight: 500, marginBottom: 'var(--sp-1)' }}>Runtime 범위</legend>
          <div style=${{ display: 'flex', gap: 'var(--sp-3)', marginBottom: 'var(--sp-1)' }}>
            <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
              <input
                type="radio"
                name="ps-runtime-mode"
                value="all"
                checked=${editor.runtimeMode === 'all'}
                onChange=${() => setEditor((prev) => ({ ...prev, runtimeMode: 'all' }))}
              />
              <span>모든 Runtime</span>
            </label>
            <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
              <input
                type="radio"
                name="ps-runtime-mode"
                value="only"
                checked=${editor.runtimeMode === 'only'}
                onChange=${() => setEditor((prev) => ({ ...prev, runtimeMode: 'only' }))}
              />
              <span>지정한 Runtime ID만</span>
            </label>
          </div>
          ${editor.runtimeMode === 'only' && html`
            <input
              type="text"
              className="ap-input mono"
              data-field="permission-set-runtimes"
              placeholder="쉼표 또는 공백으로 구분 (예: rt-claude-1, rt-codex-2)"
              value=${editor.runtimeIdsText}
              onInput=${(e: SyntheticEvent) => {
                const runtimeIdsText = (e.currentTarget as HTMLInputElement).value
                setEditor((prev) => ({ ...prev, runtimeIdsText }))
              }}
            />
          `}
        </fieldset>

        <fieldset style=${{ border: 'none', padding: 0, margin: 0 }}>
          <legend style=${{ fontWeight: 500, marginBottom: 'var(--sp-1)' }}>허용 Effect 범위</legend>
          <div style=${{ display: 'flex', gap: 'var(--sp-3)', marginBottom: 'var(--sp-1)' }}>
            <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
              <input
                type="radio"
                name="ps-effect-mode"
                value="all"
                checked=${editor.effectMode === 'all'}
                onChange=${() => setEditor((prev) => ({ ...prev, effectMode: 'all' }))}
              />
              <span>모든 Effect</span>
            </label>
            <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
              <input
                type="radio"
                name="ps-effect-mode"
                value="only"
                checked=${editor.effectMode === 'only'}
                onChange=${() => setEditor((prev) => ({ ...prev, effectMode: 'only' }))}
              />
              <span>선택한 Effect만</span>
            </label>
          </div>
          ${editor.effectMode === 'only' && html`
            <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
              ${ALL_EFFECT_NAMES.map((effect) => html`
                <label key=${effect} className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
                  <input
                    type="checkbox"
                    data-effect=${effect}
                    checked=${editor.effects.has(effect)}
                    onChange=${() => toggleEffect(effect)}
                  />
                  <span>${EFFECT_WORDS[effect] ?? effect}</span>
                  <code className="mono ap-muted">${effect}</code>
                </label>
              `)}
            </div>
          `}
        </fieldset>

        <div className="ap-acct-actions">
          <button type="submit" className="btn-primary" disabled=${saving} data-action="save-permission-set">
            ${saving ? '저장 중…' : editor.editingId === null ? '묶음 만들기' : '수정 저장'}
          </button>
          ${editor.editingId !== null && html`
            <button
              type="button"
              className="btn-ghost"
              disabled=${saving}
              onClick=${() => { setEditor(emptyEditor()); setFormError(null) }}
            >
              취소
            </button>
          `}
        </div>
      </form>

      ${!loading && sets.length > 0 && html`
        <${AccountFilterBar}
          inputRef=${searchInputRef}
          value=${query}
          onChange=${setQuery}
          shown=${filteredSets.length}
          total=${sets.length}
          label="권한 묶음 필터"
          placeholder="권한 묶음 필터 (이름, ID, 권한, 보유자)"
          testId="permission-sets-filter-bar"
        />
        <p className="ap-acct-filter-hint">J / K 이동 · / 필터</p>
      `}

      ${loading
        ? html`<p className="ap-muted">권한 묶음 목록을 불러오는 중…</p>`
        : sets.length === 0
          ? (error || !loadedOnce ? null : html`<p className="ap-muted">생성된 권한 묶음이 없습니다.</p>`)
          : filteredSets.length === 0
            ? html`<p className="ap-muted">검색 조건에 맞는 권한 묶음이 없습니다.</p>`
            : html`
              <ul className="ap-acct-list">
                ${filteredSets.map((record) => {
                  const busy = busyIds.has(record.id)
                  const heldCount = record.holders.length
                  const isConfirmingDelete = confirmDeleteId === record.id
                  return html`
                    <li
                      key=${record.id}
                      className="ap-acct-row ap-acct-row--col"
                      data-permission-set-id=${record.id}
                      data-kbd-cursor=${cursorKey === record.id ? 'true' : undefined}
                    >
                      <div className="ap-acct-row-split">
                        <div>
                          <div className="ap-acct-row-top">
                            <strong>${record.name}</strong>
                            <code className="mono ap-muted">${record.id}</code>
                            <span className=${`ap-badge ap-badge--${heldCount > 0 ? 'brass' : 'muted'}`} data-holder-count=${heldCount}>
                              붙은 사람 ${heldCount}명
                            </span>
                          </div>
                          <div className="ap-muted">
                            권한: ${record.permissions.length === 0
                              ? '없음 (모두 차단)'
                              : record.permissions.map((p) => `${permissionWords(p)}(${p})`).join(', ')}
                          </div>
                          <div className="ap-muted mono">
                            Runtime: ${formatReach(record.scope.runtimes, '모든 Runtime')} ·
                            Effect: ${formatReach(record.scope.allowedEffects, '모든 Effect')}
                          </div>
                          ${heldCount > 0 && html`
                            <div className="ap-muted mono">
                              보유자: ${record.holders.join(', ')}
                            </div>
                          `}
                        </div>

                        <div className="ap-acct-actions">
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${busy}
                            data-action="edit-permission-set"
                            onClick=${() => { setEditor(editorFromRecord(record)); setFormError(null); setConfirmDeleteId(null) }}
                          >
                            수정
                          </button>
                          <button
                            type="button"
                            className="btn-ghost ap-danger-btn"
                            disabled=${busy || heldCount > 0}
                            title=${heldCount > 0 ? '보유자를 먼저 해제해야 삭제할 수 있습니다' : '권한 묶음 삭제'}
                            data-action="open-delete-permission-set"
                            onClick=${() => setConfirmDeleteId((prev) => (prev === record.id ? null : record.id))}
                          >
                            삭제
                          </button>
                        </div>
                      </div>

                      ${heldCount > 0 && html`
                        <p className="ap-muted" style=${{ margin: 0, fontSize: 'var(--fs-12)' }}>
                          보유자를 먼저 해제해야 삭제할 수 있습니다 (비활성 구성원 포함).
                        </p>
                      `}

                      ${isConfirmingDelete && heldCount === 0 && html`
                        <div className="ap-inline-panel ap-inline-panel--err" data-testid="delete-permission-set-confirm">
                          <span>
                            권한 묶음 <strong>${record.name}</strong> (<code className="mono">${record.id}</code>) 항목을 삭제합니다.
                          </span>
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary ap-danger-solid"
                              disabled=${busy}
                              data-action="confirm-delete-permission-set"
                              onClick=${() => { void handleDelete(record) }}
                            >
                              삭제 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => setConfirmDeleteId(null)}>
                              취소
                            </button>
                          </div>
                        </div>
                      `}
                    </li>
                  `
                })}
              </ul>
            `}
    </section>
  `
}
