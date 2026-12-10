/**
 * What the Personal Keeper runtime select and the create dialog offer.
 *
 * A person picks which of their runtimes a Keeper uses. A runtime the server
 * names no model for (`model: null`, lib/auth_preview.ml `provider_accounts`)
 * has nothing to run, so it is not offered. A choice is named by its model and
 * the provider of its account. The account's kind (login or key) and then its
 * place in the list are added only when two choices would read the same.
 *
 * The list does not say whether a runtime answered lately. A runtime is
 * recorded only once its model answered a check (account/account-check.ts),
 * so every listed runtime answered once, and nothing after that is sent.
 */

import type { MultiAccountIntegration } from '../runtime/types'
import type { PersonalProviderAccountsData, PersonalRuntimeOption } from './personal-keepers-wire'

export interface RuntimeChoice {
  readonly runtimeId: string
  readonly label: string
}

/** The runtime a Keeper holds, as the select shows it. */
export type HeldRuntime =
  | { readonly kind: 'none' }
  /** The person's runtimes were not read, so nothing is known of it. */
  | { readonly kind: 'unread' }
  | { readonly kind: 'offered'; readonly label: string }
  /** Listed, but the server names no model for it. `provider` is null when
   *  the provider's name was not read. */
  | { readonly kind: 'model_unknown'; readonly runtimeId: string; readonly provider: string | null }
  /** Not listed: its account was removed, or a removal or a key replacement
   *  stopped on it. */
  | { readonly kind: 'not_listed'; readonly runtimeId: string }

type AccountKind = NonNullable<PersonalRuntimeOption['account_kind']>

function accountKindWord(kind: AccountKind): string {
  switch (kind) {
    case 'login':
      return '로그인'
    case 'key':
      return 'API 키'
  }
}

/** Provider display names by integration id, from GET /api/v1/auth/integrations. */
export function providerNamesOf(integrations: readonly MultiAccountIntegration[]): ReadonlyMap<string, string> {
  return new Map(integrations.map((integration) => [integration.integration_id, integration.display_name]))
}

function providerOf(rt: PersonalRuntimeOption, providerNames: ReadonlyMap<string, string>): string | null {
  return rt.integration_id === null ? null : providerNames.get(rt.integration_id) ?? null
}

interface Named {
  readonly runtimeId: string
  /** The model, and the provider when its name was read. */
  readonly base: string
  readonly kind: PersonalRuntimeOption['account_kind']
}

function withKind(named: Named): string {
  return named.kind === null ? named.base : `${named.base} · ${accountKindWord(named.kind)}`
}

/** The runtimes with a model, in the order the server lists them. */
export function offeredRuntimes(
  data: PersonalProviderAccountsData,
  providerNames: ReadonlyMap<string, string>,
): readonly RuntimeChoice[] {
  const named: Named[] = data.runtimes.flatMap((rt) => {
    if (rt.model === null) return []
    const provider = providerOf(rt, providerNames)
    return [{
      runtimeId: rt.runtime_id,
      base: provider === null ? rt.model : `${rt.model} · ${provider}`,
      kind: rt.account_kind,
    }]
  })
  return named.map((n) => {
    const group = named.filter((m) => m.base === n.base)
    if (group.length === 1) return { runtimeId: n.runtimeId, label: n.base }
    // The kind tells two choices apart only when the group mixes kinds.
    const kindsDiffer = new Set(group.map((m) => m.kind)).size > 1
    const label = kindsDiffer ? withKind(n) : n.base
    const same = group.filter((m) => (kindsDiffer ? withKind(m) : m.base) === label)
    return { runtimeId: n.runtimeId, label: same.length === 1 ? label : `${label} · 계정 ${same.indexOf(n) + 1}` }
  })
}

/** `choices` is what `offeredRuntimes` gives for the same `data`. */
export function heldRuntime(
  runtimeId: string | null,
  data: PersonalProviderAccountsData | null,
  choices: readonly RuntimeChoice[],
  providerNames: ReadonlyMap<string, string>,
): HeldRuntime {
  if (runtimeId === null) return { kind: 'none' }
  if (data === null) return { kind: 'unread' }
  const choice = choices.find((c) => c.runtimeId === runtimeId)
  if (choice !== undefined) return { kind: 'offered', label: choice.label }
  const rt = data.runtimes.find((r) => r.runtime_id === runtimeId)
  if (rt === undefined) return { kind: 'not_listed', runtimeId }
  // A listed runtime is left out of the choices only when it has no model.
  return { kind: 'model_unknown', runtimeId, provider: providerOf(rt, providerNames) }
}
