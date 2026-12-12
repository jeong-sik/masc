import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import { compareKeeperGroupNames, keeperGroupLabel, keeperGroupName, type KeeperGroupObservation } from '../../lib/keeper-group'
import { persistentSignal } from '../../lib/persisted-ui-signal'
import type { DashboardShellGroup } from '../../types/dashboard-execution'
import { defaultPatchbayTransport, type PatchbayTransport } from '../lanes/patchbay-relay'
import { canAdminOperatorKeeper } from './keeper-access'
import { KeeperGroupSettings, type GroupSettingsTransport } from './keeper-group-settings'
import type { KeeperRosterItem } from './types'

export type KeeperGroupFilter = { readonly group: KeeperGroupObservation } | null

export interface KeeperGroupSummary {
  readonly group: KeeperGroupObservation
  readonly memberCount: number
  readonly activeCount: number
  readonly faultCount: number
  readonly members: readonly KeeperRosterItem[]
}

/** The two server calls a group assignment needs: the one that assigns a Keeper
 * to a group, and the one that creates a group. */
export type GroupAssignmentTransport = Pick<PatchbayTransport, 'setKeeperGroup' | 'saveGroup'>

export type AssignGroupResult =
  | { readonly ok: true; readonly createdGroupId: string | null }
  | { readonly ok: false; readonly message: string }

export interface KeeperGroupBarProps {
  readonly keepers: readonly KeeperRosterItem[]
  readonly groupsRevision?: number
  readonly selectedGroup: KeeperGroupFilter
  readonly onSelectGroup: (filter: KeeperGroupFilter) => void
  readonly activeKeeper: KeeperRosterItem | null
  readonly onSelectKeeper?: (name: string) => void
  readonly onGroupAssigned?: () => void
  readonly onOpenConnectors?: () => void
  /** Test seam. Assignments go through the dashboard's Patchbay transport by default. */
  readonly assignTransport?: GroupAssignmentTransport
  /** Test seam. Group settings go through the config API by default. */
  readonly settingsTransport?: GroupSettingsTransport
}

export const groupBarCollapsed = persistentSignal<boolean>({
  key: 'masc:keepers:group-bar-collapsed:v2',
  defaultValue: true,
})

export const collapsedGroupNames = persistentSignal<readonly string[]>({
  key: 'masc:keepers:group-collapsed:v2',
  defaultValue: [],
  deserialize: (raw) => {
    const parsed: unknown = JSON.parse(raw)
    return Array.isArray(parsed) ? parsed.filter((v): v is string => typeof v === 'string') : []
  },
})

// A group counts the Keepers a person has to look at. A Keeper whose next
// attempt clears its fault is not one of them.
function isKeeperFaulted(k: KeeperRosterItem): boolean {
  return k.attention.state === 'blocked'
}

function isKeeperActive(k: KeeperRosterItem): boolean {
  return k.keepalive_running || k.active_turn !== null
}

/** Use live rows for observed membership and status, and declarations for Keepers missing from the live roster. */
export function buildKeeperGroupSummaries(
  keepers: readonly KeeperRosterItem[],
  configuredGroups: readonly DashboardShellGroup[] = [],
): readonly KeeperGroupSummary[] {
  const byGroup = new Map<KeeperGroupObservation, KeeperRosterItem[]>()
  const rosterNames = new Set(keepers.map((keeper) => keeper.name))
  const configuredOnly = new Map<KeeperGroupObservation, number>()

  for (const declaration of configuredGroups) {
    const missing = declaration.keepers.filter((name) => !rosterNames.has(name)).length
    if (missing > 0) {
      configuredOnly.set(declaration.group, missing)
      byGroup.set(declaration.group, [])
    }
  }
  for (const keeper of keepers) {
    const members = byGroup.get(keeper.group)
    if (members) members.push(keeper)
    else byGroup.set(keeper.group, [keeper])
  }

  const summaries: KeeperGroupSummary[] = []
  for (const [group, members] of byGroup) {
    summaries.push({
      group,
      memberCount: members.length + (configuredOnly.get(group) ?? 0),
      activeCount: members.filter(isKeeperActive).length,
      faultCount: members.filter(isKeeperFaulted).length,
      members,
    })
  }

  return summaries.sort((a, b) => compareKeeperGroupNames(a.group, b.group))
}

/** Assign a Keeper to a group through the server's `setKeeperGroup` path, the
 * one the Patchbay preset sheet uses. That path refuses a group that has no
 * file, so this tab and the Patchbay cannot disagree about who belongs where.
 * A typed id that has no group yet is created first: its name is the id, and
 * its description, instructions and goals start empty. A blank input removes
 * the Keeper from its group. */
export async function assignKeeperGroupApi(
  keeperName: string,
  nextGroupRaw: string,
  transport: GroupAssignmentTransport = defaultPatchbayTransport,
): Promise<AssignGroupResult> {
  const groupId = keeperGroupName(nextGroupRaw)
  const setKeeperGroup = transport.setKeeperGroup
  if (!setKeeperGroup) {
    return { ok: false, message: '이 화면은 그룹 지정을 지원하지 않습니다.' }
  }

  const assign = async (): Promise<
    | { readonly ok: true }
    | { readonly ok: false; readonly message: string; readonly groupIsMissing: boolean }
  > => {
    const res = await setKeeperGroup(keeperName, groupId)
    if (!res.ok) return { ok: false, message: res.error.message, groupIsMissing: false }
    switch (res.value.kind) {
      case 'updated':
        return { ok: true }
      case 'group_not_found':
        return { ok: false, message: res.value.reason, groupIsMissing: true }
      case 'keeper_not_found':
      case 'validation_failure':
        return { ok: false, message: res.value.reason, groupIsMissing: false }
    }
  }

  const first = await assign()
  if (first.ok) return { ok: true, createdGroupId: null }
  if (!first.groupIsMissing || groupId === null) return { ok: false, message: first.message }

  const created = await transport.saveGroup({
    id: groupId,
    createOnly: true,
    name: groupId,
    description: '',
    instructions: '',
    goals: [],
  })
  if (!created.ok) return { ok: false, message: created.error.message }
  if (created.value.kind !== 'saved') {
    return { ok: false, message: `그룹 ${groupId} 생성 실패: ${created.value.reason}` }
  }

  const second = await assign()
  return second.ok
    ? { ok: true, createdGroupId: groupId }
    : { ok: false, message: second.message }
}

export function KeeperGroupBar(props: KeeperGroupBarProps) {
  const {
    keepers, groupsRevision, selectedGroup, onSelectGroup, activeKeeper, onSelectKeeper, onGroupAssigned,
    assignTransport, settingsTransport,
  } = props
  const session = authSession.value
  const isMember = canAccessMemberWorkspace(session)
  const canAssignActiveGroup = activeKeeper !== null && canAdminOperatorKeeper(activeKeeper.ownership, session)
  const epoch = sessionEpoch.value

  const [configuredGroups, setConfiguredGroups] = useState<readonly DashboardShellGroup[]>([])
  const [groupsLoadError, setGroupsLoadError] = useState<string | null>(null)
  const [assignOpen, setAssignOpen] = useState(false)
  const [assignDraft, setAssignDraft] = useState('')
  const [assignBusy, setAssignBusy] = useState(false)
  const [assignStatus, setAssignStatus] = useState<{ readonly tone: 'ok' | 'err'; readonly text: string } | null>(null)
  // The one group whose settings are open. A group is a string id here; the
  // groups without one (none, not observed) have no file to edit.
  const [settingsGroup, setSettingsGroup] = useState<string | null>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setConfiguredGroups([])
    setGroupsLoadError(null)
    if (!isMember) return
    const ctrl = new AbortController()
    void fetchConfiguredKeeperGroups(ctrl.signal).then((res) => {
      if (!mountedRef.current || ctrl.signal.aborted) return
      if (res.ok) {
        setConfiguredGroups(res.value.groups)
        setGroupsLoadError(null)
      } else {
        setGroupsLoadError(res.error.message)
      }
    })
    return () => ctrl.abort()
  }, [isMember, epoch, groupsRevision])

  useEffect(() => {
    setAssignDraft(activeKeeper?.group ?? '')
    setAssignStatus(null)
  }, [activeKeeper?.name, activeKeeper?.group])

  const summaries = useMemo(
    () => buildKeeperGroupSummaries(keepers, configuredGroups),
    [keepers, configuredGroups],
  )

  const autocompleteGroups = useMemo(
    () => summaries.flatMap(({ group }) => typeof group === 'string' ? [group] : []),
    [summaries],
  )

  const barCollapsed = groupBarCollapsed.value
  const collapsedSet = useMemo(() => new Set(collapsedGroupNames.value), [collapsedGroupNames.value])

  const toggleGroupCard = useCallback((name: string) => {
    const next = new Set(collapsedGroupNames.peek())
    if (next.has(name)) next.delete(name)
    else next.add(name)
    collapsedGroupNames.value = [...next]
  }, [])

  const handleAssignSubmit = useCallback(
    async (ev: SyntheticEvent) => {
      ev.preventDefault()
      if (!activeKeeper || assignBusy || !canAdminOperatorKeeper(activeKeeper.ownership, authSession.peek())) return
      setAssignBusy(true)
      setAssignStatus(null)
      const res = await assignKeeperGroupApi(activeKeeper.name, assignDraft, assignTransport)
      if (!mountedRef.current) return
      setAssignBusy(false)
      if (!res.ok) {
        setAssignStatus({ tone: 'err', text: `그룹 지정 실패: ${res.message}` })
        return
      }
      setAssignStatus({
        tone: 'ok',
        text: res.createdGroupId === null
          ? `${activeKeeper.name} → ${keeperGroupLabel(keeperGroupName(assignDraft))} 저장됨`
          : `${activeKeeper.name} → ${keeperGroupLabel(keeperGroupName(assignDraft))} 저장됨 (그룹 ${res.createdGroupId} 생성)`,
      })
      setAssignOpen(false)
      onGroupAssigned?.()
    },
    [activeKeeper, assignBusy, assignDraft, assignTransport, onGroupAssigned],
  )

  if (keepers.length === 0 && summaries.length === 0) return null

  return html`
    <section
      className="kgb-bar"
      aria-label="Keeper 그룹 구성"
      data-testid="keeper-group-bar"
      data-collapsed=${barCollapsed ? 'true' : 'false'}
    >
      <div className="kgb-head">
        <div className="kgb-head-left">
          ${props.onOpenConnectors && html`
            <button type="button" className="btn-ghost btn-compact"
              onClick=${props.onOpenConnectors}>커넥터 타임라인</button>
          `}
          <button
            type="button"
            className="btn-ghost btn-compact"
            aria-expanded=${!barCollapsed ? 'true' : 'false'}
            data-testid="kgb-toggle"
            onClick=${() => { groupBarCollapsed.value = !barCollapsed }}
          >
            ${barCollapsed ? '▸' : '▾'} 그룹 (${summaries.length})
          </button>
          ${selectedGroup && html`
            <button
              type="button"
              className="kgb-active-filter"
              data-testid="kgb-clear-filter"
              onClick=${() => onSelectGroup(null)}
              title="그룹 필터 해제"
            >
              필터: ${keeperGroupLabel(selectedGroup.group)} ✕
            </button>
          `}
        </div>

        <div className="kgb-head-actions">
          ${groupsLoadError && html`
            <span
              className="kp-pill"
              data-tone="warn"
              role="status"
              data-testid="kgb-groups-error"
              title=${`그룹 목록 조회 실패: ${groupsLoadError}`}
            >
              그룹 목록 일부 미반영
            </span>
          `}
          ${assignStatus && html`
            <span
              className="kp-pill"
              data-tone=${assignStatus.tone === 'ok' ? 'ok' : 'bad'}
              role="status"
              data-testid="kgb-assign-status"
            >
              ${assignStatus.text}
            </span>
          `}
          ${canAssignActiveGroup && html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-expanded=${assignOpen ? 'true' : 'false'}
              data-testid="kgb-assign-toggle"
              onClick=${() => setAssignOpen((v) => !v)}
            >
              그룹 지정
            </button>
          `}
        </div>
      </div>

      ${assignOpen && canAssignActiveGroup && html`
        <form className="kgb-assign-form" data-testid="kgb-assign-form" onSubmit=${handleAssignSubmit}>
          <label className="kgb-assign-label" htmlFor="kgb-group-input">
            <span className="mono">${activeKeeper.name}</span> 그룹:
          </label>
          <input
            id="kgb-group-input"
            type="text"
            list="kgb-group-datalist"
            className="kp-input kgb-assign-input"
            placeholder="그룹 id 를 적세요 (비우면 그룹 해제). 아직 없는 id 면 그룹을 만듭니다"
            value=${assignDraft}
            onInput=${(e: SyntheticEvent) => setAssignDraft((e.currentTarget as HTMLInputElement).value)}
          />
          <datalist id="kgb-group-datalist">
            ${autocompleteGroups.map((g) => html`<option key=${g} value=${g} />`)}
          </datalist>
          <button type="submit" className="btn-primary btn-compact" disabled=${assignBusy} data-testid="kgb-assign-save">
            ${assignBusy ? '저장 중…' : '적용'}
          </button>
          <button type="button" className="btn-ghost btn-compact" onClick=${() => setAssignOpen(false)}>
            취소
          </button>
        </form>
      `}

      ${!barCollapsed && html`
        <div className="kgb-chips" role="list">
          <button
            type="button"
            className=${`kgb-chip ${selectedGroup === null ? 'is-selected' : ''}`.trim()}
            aria-pressed=${selectedGroup === null ? 'true' : 'false'}
            data-testid="kgb-chip-all"
            onClick=${() => onSelectGroup(null)}
          >
            <span className="kgb-chip-name">전체</span>
            <span className="mono tnum kgb-chip-stat">${summaries.reduce((count, group) => count + group.memberCount, 0)}</span>
          </button>

          ${summaries.map((group) => {
            const name = keeperGroupLabel(group.group)
            const isSelected = selectedGroup !== null && selectedGroup.group === group.group
            const key = group.group === undefined ? 'kgb-unobserved'
              : group.group === null ? 'kgb-unassigned' : `kgb-group-${group.group}`
            const isCardCollapsed = collapsedSet.has(key)
            const settingsId = typeof group.group === 'string' ? group.group : null
            return html`
              <div
                key=${key}
                role="listitem"
                className=${`kgb-chip-card ${isSelected ? 'is-selected' : ''} ${settingsId !== null && settingsId === settingsGroup ? 'is-settings-open' : ''}`.trim()}
                data-testid=${key}
              >
                <div className="kgb-chip-row">
                  <button
                    type="button"
                    className="kgb-chip-btn"
                    aria-pressed=${isSelected ? 'true' : 'false'}
                    onClick=${() => onSelectGroup(isSelected ? null : { group: group.group })}
                    title=${`${name} (${group.memberCount}명 · 활성 ${group.activeCount} · 오류 ${group.faultCount})`}
                  >
                    <span className="kgb-chip-name">${name}</span>
                    <span className="mono tnum kgb-chip-stat">${group.memberCount}</span>
                    ${group.activeCount > 0 && html`
                      <span className="mono tnum kgb-chip-active" title="활성 Keeper">●${group.activeCount}</span>
                    `}
                    ${group.faultCount > 0 && html`
                      <span className="mono tnum kgb-chip-fault" title="오류/주의 Keeper">!${group.faultCount}</span>
                    `}
                  </button>
                  ${group.members.length > 0 && html`
                    <button
                      type="button"
                      className="kgb-chip-expand"
                      aria-label=${`${name} 멤버 ${isCardCollapsed ? '펼치기' : '접기'}`}
                      aria-expanded=${!isCardCollapsed ? 'true' : 'false'}
                      onClick=${() => toggleGroupCard(key)}
                    >
                      ${isCardCollapsed ? '▸' : '▾'}
                    </button>
                  `}
                  ${settingsId !== null && html`
                    <button
                      type="button"
                      className="kgb-chip-expand"
                      aria-label=${`${name} 설정 ${settingsGroup === settingsId ? '접기' : '펼치기'}`}
                      aria-expanded=${settingsGroup === settingsId ? 'true' : 'false'}
                      title="그룹 설정"
                      data-testid=${`kgb-settings-toggle-${settingsId}`}
                      onClick=${() => setSettingsGroup(settingsGroup === settingsId ? null : settingsId)}
                    >
                      설정
                    </button>
                  `}
                </div>
                ${!isCardCollapsed && group.members.length > 0 && isSelected && html`
                  <div className="kgb-member-list">
                    ${group.members.map((m) => html`
                      <button
                        key=${m.name}
                        type="button"
                        className=${`kgb-member-pill mono ${activeKeeper?.name === m.name ? 'is-active' : ''}`.trim()}
                        onClick=${() => onSelectKeeper?.(m.name)}
                      >
                        ${m.name}
                      </button>
                    `)}
                  </div>
                `}
                ${settingsId !== null && settingsId === settingsGroup && html`
                  <${KeeperGroupSettings}
                    key=${`settings-${settingsGroup}`}
                    groupId=${settingsGroup}
                    transport=${settingsTransport}
                  />
                `}
              </div>
            `
          })}
        </div>
      `}
    </section>
  `
}
