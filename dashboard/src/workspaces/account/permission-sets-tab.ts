/**
 * Account → Permission Sets: Admin CRUD for narrowing Member permissions and
 * Runtime/Effect scopes (RFC #57350 §2, §6 L6, §8 Q4 & Q6).
 *
 * Wired to `lib/auth/login_permission_set_routes.mli`:
 * - `GET /api/v1/auth/permission-sets`
 * - `POST /api/v1/auth/permission-sets`
 * - `PUT /api/v1/auth/permission-sets/:id`
 * - `DELETE /api/v1/auth/permission-sets/:id` (409 while a non-deleted principal holds it, or an open invitation or
 *   allowlist entry names it)
 *
 * Per RFC §8 Q4, `channels` is always `"all"` on the server and is never shown
 * or transmitted by this screen.
 */

import { html } from '../../lib/html'
import { matchesEveryWord } from '../../lib/match-words'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { pushShellToast } from '../../shell/shell-state'
import './account-ux.css'
import {
  AccountFilterBar,
  useAccountListNav,
  useAccountSlashSearchFocus,
} from './account-keyboard'
import { permissionWords } from './member-access'
import {
  createPermissionSet,
  deletePermissionSet,
  listPermissionSets,
  revisePermissionSet,
  serializePermissionSetDraft,
  type PatReach,
  type PermissionSetList,
  type PermissionSetRecord,
} from './wire'

const EFFECT_WORDS: Readonly<Record<string, string>> = Object.freeze({
  admin_disable_block: '관리자 차단/비활성화',
  invoke_model: '모델 호출',
  manage_machine_shared: '공용 머신 관리',
  manage_operator_keeper: '운영 Keeper 관리',
  manage_own_grant: '내 grant 관리',
  manage_own_keeper: '개인 Keeper 관리',
  manage_own_provider: '내 제공자 계정 관리',
  manage_own_runtime: '내 모델 관리',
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

/** A new set starts with everything a Member has. */
function emptyEditor(list: PermissionSetList): EditorState {
  return {
    editingId: null,
    name: '',
    permissions: new Set(list.memberPermissions),
    runtimeMode: 'all',
    runtimeIdsText: '',
    effectMode: 'all',
    effects: new Set(list.effects),
  }
}

function editorFromRecord(record: PermissionSetRecord, list: PermissionSetList): EditorState {
  return {
    editingId: record.id,
    name: record.name,
    permissions: new Set(record.permissions),
    runtimeMode: record.scope.runtimes === 'all' ? 'all' : 'only',
    runtimeIdsText: record.scope.runtimes === 'all' ? '' : record.scope.runtimes.join(', '),
    effectMode: record.scope.allowedEffects === 'all' ? 'all' : 'only',
    effects: new Set(record.scope.allowedEffects === 'all' ? list.effects : record.scope.allowedEffects),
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

/** What keeps a set from being deleted, or null when nothing does. */
function deletionBlockWords({ holders, openInvitations, openRegistrations }: PermissionSetRecord): string | null {
  const open = [
    ...(openInvitations > 0 ? [`초대 ${openInvitations}개`] : []),
    ...(openRegistrations > 0 ? [`허용 목록 ${openRegistrations}개`] : []),
  ]
  const blocks = [
    ...(holders.length > 0 ? ['보유자를 먼저 해제해야 삭제할 수 있습니다 (비활성 구성원 포함).'] : []),
    ...(open.length > 0 ? [`이 묶음이 붙은 ${open.join(', ')}가 아직 열려 있습니다. 삭제하려면 먼저 해지하거나 제거하세요.`] : []),
  ]
  return blocks.length === 0 ? null : blocks.join(' ')
}

type EditorChange = (prev: EditorState) => EditorState

interface PermissionSetFormProps {
  readonly list: PermissionSetList
  readonly editor: EditorState
  readonly error: string | null
  readonly saving: boolean
  readonly onChange: (change: EditorChange) => void
  /** Fills the form in, so what was wrong with it no longer is. */
  readonly onPreset: (change: EditorChange) => void
  readonly onReset: () => void
  readonly onSubmit: (event: SyntheticEvent) => Promise<void>
}

function PermissionSetForm({
  list, editor, error, saving, onChange, onPreset, onReset, onSubmit,
}: PermissionSetFormProps): ReactElement {
  const togglePermission = (name: string) => {
    onChange((prev) => {
      const next = new Set(prev.permissions)
      if (next.has(name)) next.delete(name)
      else next.add(name)
      return { ...prev, permissions: next }
    })
  }

  const toggleEffect = (name: string) => {
    onChange((prev) => {
      const next = new Set(prev.effects)
      if (next.has(name)) next.delete(name)
      else next.add(name)
      return { ...prev, effects: next }
    })
  }

  const applyPresetReadOnly = () => {
    onPreset((prev) => ({
      ...prev,
      permissions: new Set(['CanReadState']),
      effectMode: 'only',
      effects: new Set(['read_state']),
    }))
  }

  const applyPresetMemberDefault = () => {
    onPreset((prev) => ({
      ...prev,
      permissions: new Set(list.memberPermissions),
      runtimeMode: 'all',
      runtimeIdsText: '',
      effectMode: 'all',
      effects: new Set(list.effects),
    }))
  }

  const existingAdminPerms = [...editor.permissions].filter((name) => !list.memberPermissions.includes(name))

  return html`
    <form
      className="ap-inline-panel ap-inline-panel--col"
      data-testid="permission-set-form"
      style=${{ marginBottom: 'var(--sp-4)' }}
      onSubmit=${(e: SyntheticEvent) => { void onSubmit(e) }}
    >
      <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
        <strong>
          ${editor.editingId === null
            ? '새 권한 묶음 만들기'
            : html`묶음 수정: <code className="mono">${editor.editingId}</code>`}
        </strong>
        <div className="ap-acct-actions">
          <button type="button" className="btn-ghost" data-action="preset-read-only" onClick=${applyPresetReadOnly}>
            읽기만으로 채우기
          </button>
          <button type="button" className="btn-ghost" data-action="preset-member-default" onClick=${applyPresetMemberDefault}>
            구성원 기본으로 채우기
          </button>
        </div>
      </div>

      ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}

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
            onChange((prev) => ({ ...prev, name }))
          }}
        />
      </label>

      <fieldset style=${{ border: 'none', padding: 0, margin: 0 }}>
        <legend style=${{ fontWeight: 500, marginBottom: 'var(--sp-1)' }}>허용할 구성원 권한 (교집합)</legend>
        <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
          ${list.memberPermissions.map((perm) => html`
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
        <legend style=${{ fontWeight: 500, marginBottom: 'var(--sp-1)' }}>모델 범위</legend>
        <div style=${{ display: 'flex', gap: 'var(--sp-3)', marginBottom: 'var(--sp-1)' }}>
          <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
            <input
              type="radio"
              name="ps-runtime-mode"
              value="all"
              checked=${editor.runtimeMode === 'all'}
              onChange=${() => onChange((prev) => ({ ...prev, runtimeMode: 'all' }))}
            />
            <span>모든 모델</span>
          </label>
          <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
            <input
              type="radio"
              name="ps-runtime-mode"
              value="only"
              checked=${editor.runtimeMode === 'only'}
              onChange=${() => onChange((prev) => ({ ...prev, runtimeMode: 'only' }))}
            />
            <span>지정한 모델 ID만</span>
          </label>
        </div>
        ${editor.runtimeMode === 'only' && html`
          <input
            type="text"
            className="ap-input mono"
            aria-label="허용할 모델 ID 목록"
            data-field="permission-set-runtimes"
            spellCheck=${false}
            autoCapitalize="off"
            placeholder="쉼표 또는 공백으로 구분 (예: rt-claude-1, rt-codex-2)"
            value=${editor.runtimeIdsText}
            onInput=${(e: SyntheticEvent) => {
              const runtimeIdsText = (e.currentTarget as HTMLInputElement).value
              onChange((prev) => ({ ...prev, runtimeIdsText }))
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
              onChange=${() => onChange((prev) => ({ ...prev, effectMode: 'all' }))}
            />
            <span>모든 Effect</span>
          </label>
          <label className="ap-touch-label" style=${{ gap: 'var(--sp-1)' }}>
            <input
              type="radio"
              name="ps-effect-mode"
              value="only"
              checked=${editor.effectMode === 'only'}
              onChange=${() => onChange((prev) => ({ ...prev, effectMode: 'only' }))}
            />
            <span>선택한 Effect만</span>
          </label>
        </div>
        ${editor.effectMode === 'only' && html`
          <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
            ${list.effects.map((effect) => html`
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
            onClick=${onReset}
          >
            취소
          </button>
        `}
      </div>
    </form>
  `
}

export function PermissionSetsTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [list, setList] = useState<PermissionSetList | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [formError, setFormError] = useState<string | null>(null)
  const [saving, setSaving] = useState(false)
  const [busyIds, setBusyIds] = useState<ReadonlySet<string>>(() => new Set())
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)
  /** null is a new set nobody has changed yet. */
  const [edited, setEdited] = useState<EditorState | null>(null)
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
      setList(res.value)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setList(null)
    setError(null)
    setFormError(null)
    setSaving(false)
    setBusyIds(new Set())
    setConfirmDeleteId(null)
    setEdited(null)
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload, epoch])
  useUnnamedReads(() => { void reload() })

  const sets = list?.sets ?? []
  const editor = edited ?? (list === null ? null : emptyEditor(list))

  const changeEditor = (change: EditorChange) => {
    if (list === null) return
    setEdited((prev) => change(prev ?? emptyEditor(list)))
  }

  const applyPreset = (change: EditorChange) => {
    setFormError(null)
    changeEditor(change)
  }

  const resetEditor = () => {
    setEdited(null)
    setFormError(null)
  }

  const handleSubmit = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (saving || editor === null) return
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
      setEdited(null)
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
      if (edited?.editingId === record.id) resetEditor()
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

  const filteredSets = sets.filter((record) => matchesEveryWord(query, [
    record.name,
    record.id,
    ...record.permissions,
    ...record.permissions.map(permissionWords),
    ...(record.scope.runtimes === 'all' ? ['모든 모델', 'all'] : record.scope.runtimes),
    ...(record.scope.allowedEffects === 'all'
      ? ['모든 Effect', 'all']
      : record.scope.allowedEffects.flatMap((effect) => [effect, EFFECT_WORDS[effect] ?? effect])),
    ...record.holders,
  ]))

  useAccountSlashSearchFocus(searchInputRef, !loading && sets.length > 0)
  const { cursorKey } = useAccountListNav({
    keys: filteredSets.map((record) => record.id),
    rowAttr: 'data-permission-set-id',
    containerRef: sectionRef,
    enabled: !loading && filteredSets.length > 0,
  })

  return html`
    <section ref=${sectionRef} className="ap-card" data-testid="account-permission-sets-tab">
      <header className="ap-card-head">
        <div>
          <h2 className="ap-card-title">권한 묶음 (${sets.length})</h2>
          <p className="ap-card-sub">
            구성원(Member)의 권한과 모델·Effect 범위를 역할 내에서 제한합니다. 관리자에는 적용되지 않으며, 구성원 화면에서 연결합니다.
          </p>
        </div>
        <div className="ap-acct-actions">
          ${editor !== null && editor.editingId !== null && html`
            <button
              type="button"
              className="btn-ghost"
              data-action="reset-permission-set-form"
              onClick=${resetEditor}
            >
              새 묶음 만들기
            </button>
          `}
          <${RefreshButton} onRefresh=${reload} />
        </div>
      </header>

      ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}

      ${list !== null && editor !== null && html`
        <${PermissionSetForm}
          list=${list}
          editor=${editor}
          error=${formError}
          saving=${saving}
          onChange=${changeEditor}
          onPreset=${applyPreset}
          onReset=${resetEditor}
          onSubmit=${handleSubmit}
        />
      `}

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
        : list === null || sets.length === 0
          ? (error || list === null ? null : html`<p className="ap-muted">생성된 권한 묶음이 없습니다.</p>`)
          : filteredSets.length === 0
            ? html`<p className="ap-muted">검색 조건에 맞는 권한 묶음이 없습니다.</p>`
            : html`
              <ul className="ap-acct-list">
                ${filteredSets.map((record) => {
                  const busy = busyIds.has(record.id)
                  const heldCount = record.holders.length
                  const deletionBlock = deletionBlockWords(record)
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
                            ${record.revocationPending && html`<span className="ap-badge ap-badge--err">보류: 수정</span>`}
                          </div>
                          <div className="ap-muted">
                            권한: ${record.permissions.length === 0
                              ? '없음 (모두 차단)'
                              : record.permissions.map((p) => `${permissionWords(p)}(${p})`).join(', ')}
                          </div>
                          <div className="ap-muted mono">
                            모델: ${formatReach(record.scope.runtimes, '모든 모델')} ·
                            Effect: ${formatReach(record.scope.allowedEffects, '모든 Effect')}
                          </div>
                          ${heldCount > 0 && html`
                            <div className="ap-muted mono">
                              보유자: ${record.holders.join(', ')}
                            </div>
                          `}
                          ${record.revocationPending && html`
                            <div data-testid="permission-set-pending">
                              마지막 수정이 기록되지 않아, 붙은 사람은 이 묶음의 권한을 하나도 쓰지 못합니다. 「수정」을 눌러 다시 저장하세요.
                            </div>
                          `}
                        </div>

                        <div className="ap-acct-actions">
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${busy}
                            data-action="edit-permission-set"
                            onClick=${() => { setEdited(editorFromRecord(record, list)); setFormError(null); setConfirmDeleteId(null) }}
                          >
                            수정
                          </button>
                          <button
                            type="button"
                            className="btn-ghost ap-danger-btn"
                            disabled=${busy || deletionBlock !== null}
                            title=${deletionBlock ?? '권한 묶음 삭제'}
                            data-action="open-delete-permission-set"
                            onClick=${() => setConfirmDeleteId((prev) => (prev === record.id ? null : record.id))}
                          >
                            삭제
                          </button>
                        </div>
                      </div>

                      ${deletionBlock !== null && html`
                        <p className="ap-muted" data-testid="permission-set-deletion-block" style=${{ margin: 0, fontSize: 'var(--fs-12)' }}>
                          ${deletionBlock}
                        </p>
                      `}

                      ${isConfirmingDelete && deletionBlock === null && html`
                        <div className="ap-inline-panel ap-inline-panel--err" data-testid="delete-permission-set-confirm">
                          <span role="alert">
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
