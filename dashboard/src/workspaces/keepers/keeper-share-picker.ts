/**
 * Chooses the Keepers that are to use one login. The server says who may be chosen and what each of them holds under
 * the login's name, so a login that the choice would replace is named before it is replaced.
 */

import { useEffect, useRef, useState, type ReactElement } from 'react'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import { fetchShareChoices, type HeldLogin, type ShareChoice } from '../../core/keeper-login-sharing'
import { html } from '../../lib/html'
import type { DashboardShellGroup } from '../../types/keeper-group'

/** A name that is still being typed is asked about once the typing rests. */
const TYPING_RESTS_MS = 250

const HOLDS_NOTE: Readonly<Record<HeldLogin, string | null>> = {
  none: null,
  its_own: '따로 한 로그인이 있음 · 고르면 이것으로 바뀜',
  shared: '이미 이 이름의 로그인을 같이 씀',
  unknown: '⚠ 지금 로그인을 확인하지 못함 · 있으면 이것으로 바뀜',
}

/** The ones whose login would be replaced come first: they are the likely choice, and the one to check. */
const ORDER: Readonly<Record<HeldLogin, number>> = { its_own: 0, unknown: 1, none: 2, shared: 3 }

export interface KeeperSharePickerProps {
  readonly provider: string
  readonly account: string
  /** The Keeper whose settings these are, when it gets the login in any case. */
  readonly except?: string
  readonly chosen: ReadonlySet<string>
  readonly onChange: (chosen: ReadonlySet<string>) => void
}

export function KeeperSharePicker({ provider, account, except, chosen, onChange }: KeeperSharePickerProps): ReactElement {
  const [choices, setChoices] = useState<readonly ShareChoice[] | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const [groups, setGroups] = useState<readonly DashboardShellGroup[]>([])
  const asked = useRef(false)

  useEffect(() => {
    const ctrl = new AbortController()
    const timer = setTimeout(() => {
      asked.current = true
      void fetchShareChoices(provider, account, ctrl.signal).then(res => {
        if (ctrl.signal.aborted) return
        setProblem(res.ok ? null : res.error.message)
        if (res.ok) setChoices(res.value)
      })
    }, asked.current ? TYPING_RESTS_MS : 0)
    return () => {
      clearTimeout(timer)
      ctrl.abort()
    }
  }, [provider, account])

  // Without the groups the Keepers are still chosen one by one, so a failure only leaves the group buttons out.
  useEffect(() => {
    const ctrl = new AbortController()
    void fetchConfiguredKeeperGroups(ctrl.signal).then(res => {
      if (!ctrl.signal.aborted && res.ok) setGroups(res.value.groups)
    })
    return () => ctrl.abort()
  }, [])

  const listed = (choices ?? [])
    .filter(choice => choice.keeper !== except)
    .sort((a, b) => ORDER[a.holds] - ORDER[b.holds] || a.keeper.localeCompare(b.keeper, 'ko'))
  const open = new Set(listed.filter(choice => choice.holds !== 'shared').map(choice => choice.keeper))

  const set = (keepers: readonly string[], on: boolean) => {
    const next = new Set(chosen)
    for (const keeper of keepers) {
      if (on) next.add(keeper)
      else next.delete(keeper)
    }
    onChange(next)
  }

  const groupChoices = groups.flatMap(({ group, keepers }) => {
    const members = keepers.filter(keeper => open.has(keeper))
    return group === null || members.length === 0
      ? []
      : [{ group, members, whole: members.every(keeper => chosen.has(keeper)) }]
  })

  return html`
    <fieldset className="kp-share-picker">
      <legend>같이 쓸 Keeper</legend>
      ${problem !== null && html`<span className="kp-identity-account-problem" role="alert">Keeper 목록을 읽지 못했습니다 · ${problem}</span>`}
      ${choices === null && problem === null && html`<span className="kp-identity-account-hint" role="status">Keeper 목록을 읽는 중…</span>`}
      ${choices !== null && open.size === 0 && html`<span className="kp-identity-account-hint">더할 수 있는 Keeper가 없습니다.</span>`}
      ${groupChoices.length > 0 && html`
        <div className="kp-share-groups">
          ${groupChoices.map(({ group, members, whole }) => html`
            <button
              key=${group}
              type="button"
              className="btn-ghost"
              aria-pressed=${whole}
              onClick=${() => set(members, !whole)}
            >
              ${group} ${members.length}명
            </button>
          `)}
        </div>
      `}
      <ul className="kp-share-keepers">
        ${listed.map(({ keeper, holds }) => html`
          <li key=${keeper}>
            <label>
              <input
                type="checkbox"
                checked=${chosen.has(keeper) && holds !== 'shared'}
                disabled=${holds === 'shared'}
                onChange=${() => set([keeper], !chosen.has(keeper))}
              />
              <span>${keeper}</span>
              ${HOLDS_NOTE[holds] !== null && html`<span className="kp-identity-account-note" data-note=${holds}>${HOLDS_NOTE[holds]}</span>`}
            </label>
          </li>
        `)}
      </ul>
    </fieldset>
  `
}
