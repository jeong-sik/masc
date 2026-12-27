/** What an account, and a step of accounts, can do right now, said in a sentence. The server decides it; this says it. */

import type { BilingualCopy } from '../../lib/copy'
import { accountsFor, everyStep, haltOf, serviceNamed, type ModelAccount, type ModelCall, type ModelService, type ModelSettings, type ModelStanding, type ModelStep } from './model-types'
import { backWords, clockWords } from './words'

/** `rest` is called again without anybody's help, `bad` waits for a person. */
export type Tone = 'ok' | 'rest' | 'bad' | 'off'

type Standing = ModelStanding | null | undefined
type Cause = ModelStanding['cause']
type ServiceKind = ModelService['kind'] | undefined

export function toneOf(enabled: boolean, standing: Standing): Tone {
  if (!enabled || !standing) return 'off'
  switch (standing.state) {
    case 'VERIFIED':
    case 'UNVERIFIED':
      return 'ok'
    // It failed or was refused, and is called again without anybody's help.
    case 'BLOCKED':
    case 'DEFERRED':
      return 'rest'
    // An allowance that is used up fills again, so the account is still called. What else blocks one needs a person.
    case 'BLOCKED_ACCOUNT':
      return standing.cause === 'WINDOW' ? 'rest' : 'bad'
    default: {
      const unnamed: '%future added value' = standing.state
      void unnamed
      return 'off'
    }
  }
}

/** What a person has to give an account before it answers again. Whatever else blocks one is put right at its provider. */
export type Asked = 'login' | 'key'

/** What a refused account needs a new one of. A subscription is logged in to through its client; a client can also be given a key. */
export const credentialOf = (kind: ServiceKind, billing: ModelAccount['billing'] | undefined): Asked =>
  kind === 'CLIENT' && billing === 'SUBSCRIPTION' ? 'login' : 'key'

/** The same of an account by its name, as a call has it. */
export function credentialIn(settings: ModelSettings, serviceName: string, accountName: string): Asked {
  const service = serviceNamed(settings, serviceName)
  return credentialOf(service?.kind, service?.accounts.find(({ name }) => name === accountName)?.billing)
}

/** Where a refused account gets a new one. A client that goes by a key was given that outside MASC, so no press here replaces it. */
export type Renewal = Asked | 'elsewhere'

export function renewalOf(kind: ServiceKind, billing: ModelAccount['billing'] | undefined): Renewal {
  const credential = credentialOf(kind, billing)
  return credential === 'key' && kind === 'CLIENT' ? 'elsewhere' : credential
}

function renewalIn(settings: ModelSettings, serviceName: string, accountName: string): Renewal {
  const service = serviceNamed(settings, serviceName)
  return renewalOf(service?.kind, service?.accounts.find(({ name }) => name === accountName)?.billing)
}

function refusedWords(renewal: Renewal): BilingualCopy {
  switch (renewal) {
    case 'login':
      return { ko: '로그인이 필요합니다', en: 'You need to sign in' }
    case 'key':
      return { ko: '키를 교체하세요', en: 'Replace its key' }
    case 'elsewhere':
      return { ko: '이 계정이 거절됐습니다', en: 'This account was refused' }
  }
}

export function askedOf(
  kind: ServiceKind, { enabled, billing, standing }: Pick<ModelAccount, 'enabled' | 'billing' | 'standing'>,
): Asked | null {
  if (toneOf(enabled, standing) !== 'bad') return null
  if (standing?.cause === 'KEY_MISSING') return 'key'
  return standing?.cause === 'CREDENTIAL' ? credentialOf(kind, billing) : null
}

/** The program of its client is not on the computer the server runs on. No login and no key helps before that is there. */
export const hasNoProgram = ({ enabled, standing }: Pick<ModelAccount, 'enabled' | 'standing'>): boolean =>
  toneOf(enabled, standing) === 'bad' && standing?.cause === 'PROGRAM_MISSING'

/** `service` is what the client is called. Neutral Korean phrasing avoids batchim-sensitive particles. */
export const notHereWords = (service: string): BilingualCopy => ({ ko: `이 컴퓨터에 ${service} 프로그램이 없습니다`, en: `${service} is not on this computer` })

const labelIn = (settings: ModelSettings, serviceName: string): string => serviceNamed(settings, serviceName)?.label ?? serviceName

/** What comes of a call: an answer, only another try since the last one failed, or this build does not know the state. */
export type Outlook = 'answers' | 'retried' | 'unknown'

export function outlookOf({ enabled, standing }: ModelCall): Outlook {
  if (!standing) return 'answers'
  switch (toneOf(enabled, standing)) {
    case 'ok':
      return 'answers'
    case 'rest':
    case 'bad':
      return 'retried'
    case 'off':
      return 'unknown'
  }
}

/** Why an account of a service does not answer, or what a person has to do about it. */
function causeWords(service: string, cause: Cause, renewal: Renewal): BilingualCopy {
  switch (cause) {
    case 'RATE':
      return { ko: '요청 속도 한도', en: 'Rate limit reached' }
    case 'WINDOW':
      return { ko: '사용량 한도 초과', en: 'Usage limit reached' }
    case 'PAYMENT':
      return { ko: '구독과 결제를 확인하세요', en: 'Check the subscription and payment' }
    case 'CREDENTIAL':
      return refusedWords(renewal)
    case 'KEY_MISSING':
      return renewal === 'elsewhere' ? { ko: '키가 없습니다', en: 'It has no key' } : { ko: 'API 키를 넣으세요', en: 'Add an API key' }
    case 'PROGRAM_MISSING':
      return notHereWords(service)
    case 'REQUEST':
      return { ko: '제공자가 요청을 모두 거절합니다', en: 'The service refuses every request' }
    case 'PROVIDER':
      return { ko: '제공자가 응답하지 않았습니다', en: 'The service did not answer' }
    case 'CONNECTION':
      return { ko: '연결하지 못했습니다', en: 'Could not connect' }
    case null:
    case undefined:
      return { ko: '응답하지 못했습니다', en: 'It did not answer' }
    default: {
      const unnamed: '%future added value' = cause
      void unnamed
      return { ko: '응답하지 못했습니다', en: 'It did not answer' }
    }
  }
}

export const UNKNOWN: BilingualCopy = { ko: '상태를 모릅니다', en: 'State unknown' }

const IN_ITS_TURN: BilingualCopy = { ko: '차례가 오면 다시 시도합니다', en: 'Tried again in its turn' }

/** When it is called again. Until the time a provider states, it is not. A time MASC set itself only puts it after every other one. */
function returnWords(until: ModelStanding['until'], now: number): BilingualCopy {
  if (!until || until.at <= now) return IN_ITS_TURN
  const when = clockWords(until.at, now)
  switch (until.by) {
    case 'PROVIDER':
      return backWords(until.at, now)
    case 'MASC':
      return { ko: `${when.ko}까지 후순위로 호출합니다`, en: `Called last until ${when.en}` }
    // Whoever set the time, it is over by then.
    default: {
      const unnamed: '%future added value' = until.by
      void unnamed
      return { ko: `${when.ko} 뒤에 다시 시도합니다`, en: `Tried again after ${when.en}` }
    }
  }
}

/** What the server says of an account that something calls. */
function standingWords(service: string, renewal: Renewal, standing: ModelStanding, now: number): BilingualCopy {
  if (standing.state === 'VERIFIED') return { ko: '사용 가능', en: 'Ready' }
  if (standing.state === 'UNVERIFIED') return { ko: '아직 확인 기록이 없습니다', en: 'Not verified yet' }
  const tone = toneOf(true, standing)
  if (tone === 'off') return UNKNOWN
  const why = causeWords(service, standing.cause, renewal)
  // One that failed is called again at once, and where a person has to help, waiting does not.
  if (standing.state === 'BLOCKED' || tone === 'bad') return why
  const returns = returnWords(standing.until, now)
  if (!standing.until) return { ko: `${why.ko}. ${returns.ko}`, en: `${why.en}. ${returns.en}` }
  // Of what is over by itself the end is enough to say, but a payment can be settled before that.
  return standing.cause === 'PAYMENT' ? { ko: `결제가 막혔습니다. ${returns.ko}`, en: `Payment refused. ${returns.en}` } : returns
}

/** The same of an account by its name, as a call has it. */
export const standingIn = (settings: ModelSettings, serviceName: string, accountName: string, standing: ModelStanding, now: number): BilingualCopy =>
  standingWords(labelIn(settings, serviceName), renewalIn(settings, serviceName, accountName), standing, now)

/**
 * Whether nothing calls an account that is on. The server judges those that something calls, while it runs the settings,
 * and calls no step it refuses. Before the first order nothing calls any.
 */
export function isUncalled(settings: ModelSettings, { name, enabled, standing }: ModelAccount): boolean {
  const halt = haltOf(settings)
  return enabled && !standing && (halt === null || halt.kind === 'no_model')
    && !everyStep(settings).some((step) => !step.refusal && step.calls.some((call) => call.account === name))
}

/** An account as a model finds it. One can fail for this model alone, and the server then counts the account itself as ready. */
export function accountFor(settings: ModelSettings, { service, model }: Pick<ModelStep, 'service' | 'model'>, account: ModelAccount): ModelAccount {
  const call = everyStep(settings)
    .filter((step) => !step.refusal && step.service === service && step.model === model)
    .flatMap((step) => step.calls)
    .find((made) => made.account === account.name)
  return call ? { ...account, standing: call.standing } : account
}

/** What an account says of itself, beside its name. */
export function accountWords(settings: ModelSettings, service: ModelService, account: ModelAccount, now: number): BilingualCopy {
  if (!account.enabled) return { ko: '꺼 두었습니다', en: 'Turned off' }
  if (account.standing) return standingWords(service.label, renewalOf(service.kind, account.billing), account.standing, now)
  return isUncalled(settings, account) ? { ko: '호출하는 곳이 없습니다', en: 'Nothing calls it' } : UNKNOWN
}

export interface StepState {
  readonly tone: Tone
  /** `null` when there is nothing to say: an account is ready and another step answers. */
  readonly words: BilingualCopy | null
}

/** Of accounts that are not ready, the one that is called soonest: in its turn, after every other, when its provider says, or once a person helped. */
function calledSoonest(calls: readonly ModelCall[]): ModelCall | undefined {
  const rank = ({ standing }: ModelCall) => {
    if (!standing) return 4
    if (toneOf(true, standing) === 'bad') return 3
    if (!standing.until) return 0
    return standing.until.by === 'PROVIDER' ? 2 : 1
  }
  const at = ({ standing }: ModelCall) => standing?.until?.at ?? 0
  return [...calls].sort((a, b) => rank(a) - rank(b) || at(a) - at(b))[0]
}

/** Why no account of a service can answer right now, `null` while one can. */
export function serviceTrouble(service: ModelService, now: number): BilingualCopy | null {
  const on = service.accounts.filter(({ enabled }) => enabled)
  if (on.length === 0) return { ko: '켜진 계정이 없습니다', en: 'No account is on' }
  // Nothing has called some of them yet, so that is not known of them.
  if (on.some(({ standing }) => ['ok', 'off'].includes(toneOf(true, standing)))) return null
  const soonest = calledSoonest(on.map(({ name, enabled, standing }) => ({ account: name, enabled, standing })))
  const account = on.find(({ name }) => name === soonest?.account)
  return account?.standing ? standingWords(service.label, renewalOf(service.kind, account.billing), account.standing, now) : null
}

const NO_ACCOUNT: StepState = { tone: 'bad', words: { ko: '켜진 계정이 없습니다', en: 'No account is on' } }

/**
 * A step that calls nobody. An account is not called twice for the same model,
 * so a step has none left when the steps before it called them all. Nothing is
 * wrong then; the step only never gets its turn.
 */
function silentState(settings: ModelSettings, step: ModelStep): StepState {
  if (!step.ownAccounts && serviceNamed(settings, step.service)?.undecided) {
    return { tone: 'bad', words: { ko: '계정 순서를 정하세요', en: 'Put its accounts in order' } }
  }
  return accountsFor(settings, step.service, step.ownAccounts).some((account) => account.enabled)
    ? { tone: 'off', words: { ko: '앞 단계에서 이미 호출합니다', en: 'Already called by an earlier step' } }
    : NO_ACCOUNT
}

/** The account that the words of `stepState` are about, `null` where they are about none or one is ready. */
export function accountSpokenOf({ refusal, calls }: ModelStep): string | null {
  const on = refusal ? [] : calls.filter((call) => call.enabled)
  return on.some((call) => toneOf(true, call.standing) === 'ok') ? null : calledSoonest(on)?.account ?? null
}

/** What a step of accounts can do, for the line under its model. */
export function stepState(settings: ModelSettings, step: ModelStep, now: number): StepState {
  if (step.refusal) return { tone: 'bad', words: { ko: '설정이 맞지 않아 건너뜁니다', en: 'Skipped: its settings do not fit' } }
  if (step.calls.length === 0) return silentState(settings, step)
  const on = step.calls.filter((call) => call.enabled)
  if (on.length === 0) return NO_ACCOUNT
  if (on.some((call) => toneOf(true, call.standing) === 'ok')) return { tone: 'ok', words: null }
  const soonest = calledSoonest(on)
  const standing = soonest?.standing
  const tone = toneOf(true, standing)
  if (!standing || tone === 'off') return { tone: 'off', words: UNKNOWN }
  if (tone !== 'rest' || !standing.until) return { tone, words: causeWords(labelIn(settings, step.service), standing.cause, renewalIn(settings, step.service, soonest.account)) }
  const returns = returnWords(standing.until, now)
  return { tone, words: standing.until.by === 'PROVIDER' ? { ko: `휴식 중 · ${returns.ko}`, en: `Resting. ${returns.en}` } : returns }
}
