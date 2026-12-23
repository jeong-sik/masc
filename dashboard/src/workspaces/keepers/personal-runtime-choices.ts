/**
 * What the personal Keeper runtime select offers, and where the runtime a
 * Keeper holds stands.
 *
 * The select offers a runtime only when nothing the server sent says a turn
 * of it cannot start: the server names its model, a key account's key file
 * reads, and the provider's calls are not refused. A code this page does not
 * know keeps the runtime out as unknown. The provider list not read yet
 * refuses nothing, and a runtime is then named by its model alone. A runtime
 * the Keeper holds and the select does not offer stays the select's value,
 * with why (personal-runtime-words.ts says it).
 *
 * An option is named by its model and provider. The account's kind, then its
 * number (provider-credentials/account-facts.ts), is added only when two
 * options would read the same; Account → 모델 계정 shows the same number.
 *
 * The list carries no recency: the server records a runtime only after a
 * check of it passed (lib/server/server_setup_account_login.ml), and keeps no
 * later answer.
 */

import { resolveCopy } from '../../lib/copy'
import type { MultiAccountIntegration } from '../runtime/types'
import { accountNumberWord, accountNumbers, knownCode, type AccountNumber, type KeyState } from '../provider-credentials/account-facts'
import type { PersonalProviderAccount, PersonalProviderAccountsData, PersonalRuntimeOption } from './personal-keepers-wire'

export interface RuntimeChoice {
  readonly runtimeId: string
  readonly label: string
}

/** Why the select does not offer a runtime. */
export type NotOffered =
  /** The runtime list is not read. */
  | 'unchecked'
  /** The server could not read its runtime settings. */
  | 'settings_unread'
  /** The service the account is of is no longer in the server's settings. */
  | 'service_gone'
  /** The server cannot call the model as the runtime asks for it. */
  | 'model_refused'
  | 'key_missing'
  | 'key_unreadable'
  | 'calls_refused'
  /** A code this page does not know, or a key the server did not look at. */
  | 'state_unknown'
  /** The list does not have it: the runtime or its account is gone, or the account is blocked. */
  | 'not_listed'

export type HeldRuntime =
  | { readonly kind: 'none' }
  | { readonly kind: 'offered'; readonly label: string }
  | {
      readonly kind: 'not_offered'
      readonly runtimeId: string
      readonly provider: string | null
      readonly why: NotOffered
    }

export type EmptyMenu = 'unchecked' | 'settings_unread' | 'nothing_ready'

export type RuntimeMenu =
  | { readonly kind: 'choices'; readonly choices: readonly RuntimeChoice[] }
  | { readonly kind: 'empty'; readonly why: EmptyMenu }

export interface RuntimeList {
  readonly menu: RuntimeMenu
  /** Each listed runtime by id; null while the list is not read. */
  readonly standings: ReadonlyMap<string, HeldRuntime> | null
}

type AccountKind = PersonalProviderAccount['kind']

/** lib/server/server_person_integrations.ml `calls_fields`. */
const CALLS = ['allowed', 'refused'] as const

interface Ready {
  readonly kind: 'ready'
  readonly runtimeId: string
  readonly base: string
  readonly accountKind: AccountKind
  readonly number: AccountNumber
}

interface Stopped {
  readonly kind: 'stopped'
  readonly runtimeId: string
  readonly provider: string | null
  readonly why: NotOffered
}

type ModelRead = { readonly kind: 'named'; readonly model: string } | { readonly kind: 'stop'; readonly why: NotOffered }

function modelRead(rt: PersonalRuntimeOption): ModelRead {
  if (rt.model !== null) return { kind: 'named', model: rt.model }
  switch (rt.unread) {
    case 'configuration_unavailable':
      return { kind: 'stop', why: 'settings_unread' }
    case 'template_not_declared':
      return { kind: 'stop', why: 'service_gone' }
    case 'not_materialized':
      return { kind: 'stop', why: 'model_refused' }
    case 'unrecognised':
      return { kind: 'stop', why: 'state_unknown' }
  }
}

function keyStop(key: KeyState | null): NotOffered | null {
  switch (key) {
    case 'readable':
      return null
    case 'key_missing':
      return 'key_missing'
    case 'key_unreadable':
      return 'key_unreadable'
    case 'not_looked_at':
    case 'unrecognised':
    case null:
      return 'state_unknown'
  }
}

function accountStop(account: PersonalProviderAccount): NotOffered | null {
  switch (account.kind) {
    case 'login':
      return null
    case 'key':
      return keyStop(account.key)
  }
}

/** No stop when the provider list is not read or does not have the provider. */
function callsStop(integration: MultiAccountIntegration | undefined): NotOffered | null {
  if (integration === undefined) return null
  switch (knownCode(CALLS, integration.calls ?? '')) {
    case 'allowed':
      return null
    case 'refused':
      return 'calls_refused'
    case 'unrecognised':
      return 'state_unknown'
  }
}

interface Accounts {
  readonly byId: ReadonlyMap<string, PersonalProviderAccount>
  readonly numbers: ReadonlyMap<string, AccountNumber>
}

function standingOf(
  rt: PersonalRuntimeOption,
  accounts: Accounts,
  integrations: readonly MultiAccountIntegration[] | null,
): Ready | Stopped {
  const account = accounts.byId.get(rt.provider_account_id)
  const number = accounts.numbers.get(rt.provider_account_id)
  const integration = account === undefined
    ? undefined
    : integrations?.find((i) => i.integration_id === account.integration_id)
  const provider = integration?.display_name ?? null
  const stopped = (why: NotOffered): Stopped => ({ kind: 'stopped', runtimeId: rt.runtime_id, provider, why })
  if (account === undefined || number === undefined) return stopped('state_unknown')
  const why = accountStop(account) ?? callsStop(integration)
  if (why !== null) return stopped(why)
  const model = modelRead(rt)
  switch (model.kind) {
    case 'stop':
      return stopped(model.why)
    case 'named':
      return {
        kind: 'ready',
        runtimeId: rt.runtime_id,
        base: provider === null ? model.model : `${model.model} · ${provider}`,
        accountKind: account.kind,
        number,
      }
  }
}

function accountKindWord(kind: AccountKind): string {
  switch (kind) {
    case 'login':
      return resolveCopy({ ko: '로그인', en: 'sign-in' })
    case 'key':
      return resolveCopy({ ko: 'API 키', en: 'API key' })
  }
}

function labelled(ready: readonly Ready[]): readonly RuntimeChoice[] {
  return ready.map((r) => {
    const sameBase = ready.filter((other) => other.base === r.base)
    if (sameBase.length === 1) return { runtimeId: r.runtimeId, label: r.base }
    const kindsDiffer = sameBase.some((other) => other.accountKind !== r.accountKind)
    const label = kindsDiffer ? `${r.base} · ${accountKindWord(r.accountKind)}` : r.base
    const sameKind = sameBase.filter((other) => other.accountKind === r.accountKind)
    return {
      runtimeId: r.runtimeId,
      label: sameKind.length === 1 ? label : `${label} · ${accountNumberWord(r.number.number)}`,
    }
  })
}

export function runtimeList(
  data: PersonalProviderAccountsData | null,
  integrations: readonly MultiAccountIntegration[] | null,
): RuntimeList {
  if (data === null) return { menu: { kind: 'empty', why: 'unchecked' }, standings: null }
  const accounts: Accounts = {
    byId: new Map(data.provider_accounts.map((a) => [a.provider_account_id, a])),
    numbers: accountNumbers(data.provider_accounts.map((a) => ({
      id: a.provider_account_id,
      provider: a.integration_id,
      kind: a.kind,
    }))),
  }
  const read = data.runtimes.map((rt) => standingOf(rt, accounts, integrations))
  const choices = labelled(read.flatMap((s) => (s.kind === 'ready' ? [s] : [])))
  const stopped = read.flatMap((s) => (s.kind === 'stopped' ? [s] : []))
  const standings = new Map<string, HeldRuntime>()
  for (const c of choices) standings.set(c.runtimeId, { kind: 'offered', label: c.label })
  for (const s of stopped) {
    standings.set(s.runtimeId, { kind: 'not_offered', runtimeId: s.runtimeId, provider: s.provider, why: s.why })
  }
  const menu: RuntimeMenu = choices.length > 0
    ? { kind: 'choices', choices }
    : { kind: 'empty', why: stopped.some((s) => s.why === 'settings_unread') ? 'settings_unread' : 'nothing_ready' }
  return { menu, standings }
}

export function menuChoices(menu: RuntimeMenu): readonly RuntimeChoice[] {
  switch (menu.kind) {
    case 'choices':
      return menu.choices
    case 'empty':
      return []
  }
}

export function heldRuntime(runtimeId: string | null, list: RuntimeList): HeldRuntime {
  if (runtimeId === null) return { kind: 'none' }
  if (list.standings === null) return { kind: 'not_offered', runtimeId, provider: null, why: 'unchecked' }
  return list.standings.get(runtimeId) ?? { kind: 'not_offered', runtimeId, provider: null, why: 'not_listed' }
}
