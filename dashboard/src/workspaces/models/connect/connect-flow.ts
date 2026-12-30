/**
 * What becomes of the rows of the connect window, from a press to the answer of the new account.
 *
 * Each press of a row starts an attempt, and what comes back is written only while that is the last one of the row.
 * So an answer that comes late, after another press or after the window was closed, changes nothing.
 * A key a person pastes is an argument of the call that sends it, and is in no state.
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { resolveCopy, type BilingualCopy } from '../../../lib/copy'
import type { ModelSettings } from '../model-types'
import type { ModelPlace } from '../parts'
import type { Refusal } from '../refusals'
import type { LineServer } from '../save'
import type { SaveLine, UndrawnAnswer } from '../save-line'
import type { checkSteps, StepAnswer } from './check-steps'
import { confirmsConnection, newSince, type connectAccount, type Connected, type Connecting } from './connect-account'
import { placing, putFor, toSend, type PlacePlan, type Put } from './connect-plan'
import { isOfTheLogin, type ConnectRefusal } from './connect-refusals'
import { afterEvent, STARTING, type Sent } from './login-view'
import type { CredentialReceipt } from '../../../api/dashboard-runtime'
import type { replaceKey } from './replace-key'
import { IDLE, questionOf, type Act, type Check, type KeyResult, type RowAccount, type RowOutcome, type RowState, type ToConnect, type Undone } from './row-state'
import type { LoginInput, sayTo, signIn, SignInEnd, SignInFor } from './sign-in'
import { serviceOfAccount, stepToAsk } from './step-to-ask'
import { namedInstead, takingOut } from './take-out'
import { OVERTAKEN, selectionOf, stillSelected, type SelectedAccount } from './the-account-shown'

export interface FlowServer extends Pick<LineServer, 'stored' | 'reread' | 'save'> {
  /** What every change of the screen goes out on. Once something was saved on it, the settings have been read again. */
  readonly line: Pick<SaveLine, 'save' | 'sendUndrawn'>
  readonly connect: typeof connectAccount
  readonly replaceKey: typeof replaceKey
  readonly say: typeof sayTo
  readonly check: typeof checkSteps
  readonly signIn: typeof signIn
}

export interface FlowEvents {
  /** The account of a row was connected or taken back: what there is to connect is another list then. */
  readonly onChanged: (row: string) => void
  /** An account was not connected, or nobody knows how its login ended. That login may be there to be found now. */
  readonly onFailed: () => void
  /** What became of something a row had begun, when that is not what was wanted and the window is closed by now. */
  readonly onMissed: (row: string, outcome: RowOutcome) => void
}

export interface ConnectFlow {
  readonly rows: ReadonlySignal<ReadonlyMap<string, RowState>>
  /** The disposition of the connection request. */
  connect(row: string, what: ToConnect): Promise<KeyResult>
  /** A new login, and once it is done, the account it connects. One that was done before and connected none is used first. */
  signIn(row: string, service: string, what: Omit<ToConnect, 'connecting'>): Promise<void>
  /** The login the row was to go on from is removed, connected elsewhere, or not wanted: the next one is new. */
  forgetLogin(row: string): void
  /** A login for an account that is here, and then whether it answers. */
  signInAgain(row: string, account: string, shown: ModelSettings): Promise<void>
  /** Sends a line or a key to the login of the row. */
  say(row: string, input: LoginInput): Promise<void>
  /** Ends the login of the row, if one runs. */
  stopSignIn(row: string): void
  /** The person went on to another row: a login that runs ends, and what was said of the last presses goes, but for a question. */
  leave(): void
  /** Asks an account that is here whether it answers. */
  ask(row: string, account: string): Promise<void>
  /** Another key for an account that is here, and then whether it answers. */
  /** `false` when it was not replaced. The key is not sent again by itself. */
  replaceKey(row: string, account: string, key: string): Promise<KeyResult>
  /** Puts a model of the account into an order. */
  place(row: string, plan: PlacePlan): Promise<void>
  /** Takes the account out again. `agreed` are the steps that go with it, as the person has them on the screen. */
  takeBack(row: string, agreed: readonly ModelPlace[]): Promise<void>
  /** Whether the account that came while no answer did is the one that was connected. */
  settle(row: string, isMine: boolean): Promise<void>
  /** Ends what a closed window no longer waits for. A connection that is on its way is still made. */
  close(): void
}

interface Attempt {
  /** Writes to the row while this is its last attempt. */
  readonly put: (change: Partial<RowState>) => void
  readonly signal: AbortSignal
  readonly stop: () => void
}

const ASKING = { kind: 'asking' } as const
const CUT = { kind: 'cut' } as const

/** The login of a connection that came to nothing, while it can still connect an account. */
function loginLeft(connecting: Connecting, refusals: readonly ConnectRefusal[] = []): string | null {
  return 'login' in connecting.with && typeof connecting.with.login === 'string' && !refusals.some(isOfTheLogin) ? connecting.with.login : null
}

export function createConnectFlow(server: FlowServer, { onChanged, onFailed, onMissed }: FlowEvents): ConnectFlow {
  const rows = signal<ReadonlyMap<string, RowState>>(new Map())
  const attempts = new Map<string, Attempt>()
  let isClosed = false

  const stateOf = (row: string): RowState => rows.peek().get(row) ?? IDLE

  /** Starts an attempt. The one before it is stopped, and writes nothing more. */
  function begin(row: string, start: Partial<RowState>): Attempt {
    attempts.get(row)?.stop()
    const controller = new AbortController()
    const attempt: Attempt = {
      put: (change) => {
        if (isClosed || attempts.get(row) !== attempt) return
        rows.value = new Map(rows.peek()).set(row, { ...stateOf(row), ...change })
      },
      signal: controller.signal,
      stop: () => controller.abort(),
    }
    attempts.set(row, attempt)
    const { account } = stateOf(row)
    attempt.put({ ...(account?.check.kind === 'asking' && { account: { ...account, check: { ...account.check, ...CUT } } }), outcome: null, ...start })
    return attempt
  }

  function tell(row: string, { put }: Attempt, outcome: RowOutcome): void {
    if (isClosed) onMissed(row, outcome)
    else put({ phase: IDLE.phase, outcome })
  }
  const fail = (row: string, attempt: Attempt, act: Act, why: Undone): void => tell(row, attempt, { kind: 'undone', act, why })

  async function ask({ put, signal }: Attempt, account: RowAccount, verifiedSettings?: ModelSettings): Promise<void> {
    put({ phase: IDLE.phase, account: { ...account, check: ASKING } })
    const settings = verifiedSettings ?? await server.stored()
    if (signal.aborted) return
    const say = (check: Check) => put({ account: { ...account, check } })
    const selected = selectionOf(settings, account.name)
    if (!settings || !selected) return say({ kind: 'unasked', message: resolveCopy(OVERTAKEN) })
    const { revision } = selected
    const step = stepToAsk(settings, account.name, account.first)
    if (!step) return say({ kind: 'nothing', revision })
    if (step.body.service !== selected.serviceName) return say({ kind: 'unasked', revision, message: resolveCopy(OVERTAKEN) })
    say({ ...ASKING, revision })
    const answers: StepAnswer[] = []
    const end = await server.check([step], {
      revision, signal,
      onAnswer: ({ at, answer }) => { if (at === 0) answers.push(answer) },
    })
    if (signal.aborted) return
    const [answer] = answers
    if (end.kind === 'over' && answers.length === 1 && answer &&
      (answer.kind === 'unasked' || answer.account === selected.account)) {
      return say({ kind: 'over', revision, heard: { selected, model: step.body.model, answer } })
    }
    say(end.kind === 'not_asked' ? { kind: 'unasked', revision, message: end.message } : { ...CUT, revision })
  }

  async function connect(row: string, { connecting, plan, first }: ToConnect): Promise<KeyResult> {
    const attempt = begin(row, { phase: { kind: 'busy', act: 'connect' }, account: null, finishedLogin: null })
    let sentOn: ModelSettings | null = null
    let put: Put = null
    const done = await server.line.sendUndrawn<Connected | { readonly perhaps: SelectedAccount }, ConnectRefusal>((settings) => {
      const sent = toSend(settings, connecting, plan)
      sentOn = settings
      put = sent.put
      return server.connect(settings.revision, sent.connecting, sent.changes)
    }, (now) => {
      const name = sentOn && sentOn.revision !== now.revision ? newSince(sentOn, now, connecting) : null
      const perhaps = name === null ? null : selectionOf(now, name)
      return perhaps === null ? null : { perhaps }
    })
    if (done.kind !== 'done') {
      attempt.put({ finishedLogin: loginLeft(connecting, done.kind === 'refused' ? done.refusals : []) })
      if (!isClosed) onFailed()
      if (done.kind === 'unconfirmed') {
        tell(row, attempt, { kind: 'unheard', act: 'connect' })
        return 'unconfirmed'
      }
      fail(row, attempt, 'connect', done)
      return 'rejected'
    }
    if ('perhaps' in done.value) {
      attempt.put({ finishedLogin: loginLeft(connecting) })
      tell(row, attempt, { kind: 'perhaps', account: done.value.perhaps.account, selected: done.value.perhaps, put, first })
      return 'unconfirmed'
    }
    if (attempt.signal.aborted) return 'unconfirmed'
    // The save line has reread the settings. Do not check a different file,
    // a previous account, or a different service under the same name.
    const current = await server.stored().catch(() => null)
    if (attempt.signal.aborted) return 'unconfirmed'
    if (!current || !confirmsConnection(sentOn, current, connecting, done.value)) {
      onFailed()
      tell(row, attempt, { kind: 'unheard', act: 'connect' })
      return 'unconfirmed'
    }
    onChanged(row)
    await ask(attempt, { name: done.value.account, connected: done.value, put, first, check: ASKING }, current)
    return 'accepted'
  }

  /** Runs a login of the row to its end, and says so unless it signed in. */
  async function runLogin(row: string, who: SignInFor, attempt: Attempt): Promise<SignInEnd> {
    const { put, signal } = attempt
    if (isClosed || signal.aborted) return { kind: 'stopped' }
    const end = await server.signIn(who, {
      signal,
      onEvent: (event) => {
        const { phase } = stateOf(row)
        if (phase.kind === 'signing_in') put({ phase: { kind: 'signing_in', login: afterEvent(phase.login, event) } })
      },
    })
    if (isClosed || signal.aborted) return { kind: 'stopped' }
    if (end.kind === 'failed') fail(row, attempt, 'sign_in', end)
    if (end.kind === 'unheard') {
      tell(row, attempt, { kind: 'unheard', act: 'account' in who ? 'sign_in_again' : 'sign_in' })
      if (!isClosed) onFailed()
    }
    return signal.aborted ? { kind: 'stopped' } : end
  }

  const stopSignIn = (row: string) => {
    if (stateOf(row).phase.kind === 'signing_in') begin(row, { phase: IDLE.phase })
  }

  /** The account a row has in hand, or one that was here before and is taken in hand now. */
  const inHand = (row: string, name: string): RowAccount => {
    const { account } = stateOf(row)
    return account?.name === name ? account : { name, connected: null, put: null, first: null, check: ASKING }
  }

  async function disconnect(settings: ModelSettings, { name, put }: RowAccount, agreed: readonly ModelPlace[]): Promise<UndrawnAnswer<readonly BilingualCopy[], Refusal>> {
    const answer = await server.save(settings.revision, takingOut(settings, name, put, agreed))
    switch (answer.kind) {
      case 'saved':
        return { kind: 'done', value: answer.warnings }
      case 'failed':
        return { kind: 'unheard', message: answer.message }
      default:
        return answer
    }
  }

  return {
    rows,
    connect,
    stopSignIn,
    leave() {
      for (const row of rows.peek().keys()) stopSignIn(row)
      rows.value = new Map([...rows.peek()].map(([row, state]) => [row, state.phase.kind === 'idle' ? { ...state, outcome: questionOf(state.outcome) } : state]))
    },
    forgetLogin(row) {
      const state = stateOf(row)
      if (state.finishedLogin !== null) rows.value = new Map(rows.peek()).set(row, { ...state, finishedLogin: null, outcome: questionOf(state.outcome) })
    },
    async signIn(row, service, what) {
      const { finishedLogin } = stateOf(row)
      if (finishedLogin !== null) {
        await connect(row, { ...what, connecting: { service, with: { login: finishedLogin } } })
        return
      }
      const attempt = begin(row, { phase: { kind: 'signing_in', login: STARTING }, account: null })
      const end = await runLogin(row, { service }, attempt)
      if (end.kind === 'done') await connect(row, { ...what, connecting: { service, with: { login: end.id } } })
    },
    async signInAgain(row, name, shown) {
      if (isClosed) return
      const account = inHand(row, name)
      const attempt = begin(row, {
        phase: { kind: 'signing_in', login: STARTING },
        // A previous successful check cannot stand for the next login.
        ...(stateOf(row).account && { account: { ...account, check: { kind: 'nothing' } as const } }),
      })
      const selected = selectionOf(shown, name)
      const current = await server.stored().catch(() => null)
      if (attempt.signal.aborted) return
      if (!selected || !current) {
        fail(row, attempt, 'sign_in', { kind: 'failed', message: resolveCopy({
          ko: '선택한 계정 설정을 확인하지 못해 로그인을 시작하지 않았습니다.',
          en: 'Could not confirm the selected account settings. Sign-in did not start.',
        }) })
        return
      }
      if (!stillSelected(selected, current)) {
        fail(row, attempt, 'sign_in', { kind: 'overtaken', held: {} })
        return
      }
      const end = await runLogin(row, {
        account: selected.account, scopeId: selected.scopeId, revision: selected.revision,
      }, attempt)
      if (end.kind === 'stopped') {
        attempt.put({ phase: IDLE.phase })
        return
      }
      const after = await server.reread().catch(() => null)
      if (end.kind !== 'done' || attempt.signal.aborted) return
      if (!after || !stillSelected(selected, after)) {
        attempt.put({
          phase: IDLE.phase,
          account: { ...account, check: { kind: 'unasked', message: resolveCopy({
            ko: '로그인은 완료됐지만 같은 계정 설정인지 확인하지 못해 모델을 호출하지 않았습니다.',
            en: 'Signed in. Could not confirm the same account settings, so no model was called.',
          }) } },
        })
        return
      }
      await ask(attempt, account, after)
    },
    async say(row, input) {
      const { phase } = stateOf(row)
      const attempt = attempts.get(row)
      if (phase.kind !== 'signing_in' || phase.login.id === null || !attempt) return
      if (phase.login.sent.kind === 'sending' || phase.login.sent.kind === 'unconfirmed') return
      const sending: Sent = { kind: 'sending', what: input.kind }
      attempt.put({ phase: { kind: 'signing_in', login: { ...phase.login, sent: sending } } })
      const answer = await server.say(phase.login.id, input)
      const now = stateOf(row).phase
      // Once it has reached the program only the answer was lost, and the next one can be on its way by then.
      if (answer === null || now.kind !== 'signing_in' || now.login.sent !== sending) return
      attempt.put({ phase: { kind: 'signing_in', login: { ...now.login, sent: answer } } })
    },
    async ask(row, name) {
      const account = inHand(row, name)
      await ask(begin(row, {}), account)
    },
    async replaceKey(row, name, key) {
      const account = inHand(row, name)
      const attempt = begin(row, { phase: { kind: 'busy', act: 'replace_key' } })
      const shown = await server.stored()
      const done = await server.line.sendUndrawn<CredentialReceipt, 'overtaken'>(async ({ revision }) => {
        // The account can have another address in newer settings, and a key that went there is not taken back.
        if (revision !== shown?.revision) return { kind: 'refused', refusals: ['overtaken'] }
        return server.replaceKey(revision, name, key)
      })
      if (done.kind === 'unconfirmed') {
        tell(row, attempt, { kind: 'unheard', act: 'replace_key' })
        return 'unconfirmed'
      }
      if (done.kind !== 'done') {
        fail(row, attempt, 'replace_key', done.kind === 'refused' ? { kind: 'overtaken', held: {} } : done)
        return 'rejected'
      }
      const current = await server.stored()
      const { sourceRevision, durabilityUnconfirmed, lockReleaseUnconfirmed } = done.value
      const changed = current?.revision !== sourceRevision
        || !current.running || current.changedRevision !== null || current.refusal !== null
      // Only the revision returned for this write can identify the replacement.
      if (!current || changed || durabilityUnconfirmed || lockReleaseUnconfirmed) {
        tell(row, attempt, { kind: 'key_warning', changed, durabilityUnconfirmed, lockReleaseUnconfirmed })
        return 'unconfirmed'
      }
      if (attempt.signal.aborted) return 'unconfirmed'
      await ask(attempt, account, current)
      return 'accepted'
    },
    async place(row, plan) {
      const { account, outcome: told } = stateOf(row)
      if (!account) return
      const last = told?.kind === 'undone' && told.why.kind !== 'refused' ? told.why : null
      const attempt = begin(row, { phase: { kind: 'busy', act: 'place' } })
      const settings = await server.stored()
      if (!settings) return fail(row, attempt, 'place', { kind: 'failed', message: '' })
      const service = serviceOfAccount(settings, account.name)
      if (!service) return fail(row, attempt, 'place', { kind: 'gone', says: null })
      const edit = placing(settings, service.name, plan)
      const outcome = await server.line.save(edit, () => !isClosed, last)
      if (outcome.kind !== 'saved') {
        // Once the window is closed, the line has said so on the card of the order.
        return isClosed ? undefined : fail(row, attempt, 'place', outcome.kind === 'gone' ? { kind: 'gone', says: edit.gone ?? null } : outcome)
      }
      await ask(attempt, { ...account, put: putFor(settings, service.name, plan, account.name), first: plan.first })
    },
    async takeBack(row, agreed) {
      const { account } = stateOf(row)
      if (!account) return
      const attempt = begin(row, { phase: { kind: 'busy', act: 'take_back' } })
      const tried: ModelSettings[] = []
      const done = await server.line.sendUndrawn(
        (settings) => {
          tried.push(settings)
          return disconnect(settings, account, agreed)
        },
        (now) => (serviceOfAccount(now, account.name) ? null : []),
      )
      if (done.kind === 'unconfirmed') return tell(row, attempt, { kind: 'unheard', act: 'take_back' })
      if (done.kind !== 'done') {
        const sentOn = tried.at(-1)
        const lost = done.kind === 'refused' && sentOn ? namedInstead(sentOn, account.name, account.put, done.refusals) : undefined
        return tell(row, attempt, { kind: 'undone', act: 'take_back', why: done, ...(lost && { lost }) })
      }
      attempt.put({ phase: IDLE.phase, account: null, outcome: { kind: 'taken_back', warnings: done.value } })
      if (!isClosed) onChanged(row)
    },
    async settle(row, isMine) {
      const { outcome } = stateOf(row)
      if (outcome?.kind !== 'perhaps') return
      if (!isMine) return fail(row, begin(row, {}), 'connect', { kind: 'failed', message: '' })
      const attempt = begin(row, { finishedLogin: null, phase: { kind: 'busy', act: 'connect' } })
      const current = await server.reread().catch(() => null)
      if (attempt.signal.aborted) return
      if (!current || !stillSelected(outcome.selected, current)) {
        return tell(row, attempt, { kind: 'unheard', act: 'connect' })
      }
      onChanged(row)
      const { account: name, put, first } = outcome
      await ask(attempt, { name, connected: { kind: 'confirmed_by_user' }, put, first, check: ASKING }, current)
    },
    close() {
      isClosed = true
      for (const attempt of attempts.values()) attempt.stop()
    },
  }
}
