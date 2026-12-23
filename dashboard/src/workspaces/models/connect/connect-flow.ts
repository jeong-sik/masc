/**
 * What becomes of the rows of the connect window, from a press to the answer of the new account.
 *
 * Each press of a row starts an attempt, and what comes back is written only while that is the last one of the row.
 * So an answer that comes late, after another press or after the window was closed, changes nothing.
 * A key a person pastes is an argument of the call that sends it, and is in no state.
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import type { ModelSettings } from '../model-types'
import type { Refusal } from '../refusals'
import type { LineServer } from '../save'
import type { SaveLine, UndrawnAnswer } from '../save-line'
import type { checkSteps } from './check-steps'
import { connectedSince, type connectAccount } from './connect-account'
import { placing, toSend, type PlacePlan, type Put } from './connect-plan'
import { afterEvent, STARTING, type LoginView } from './login-view'
import type { replaceKey } from './replace-key'
import { IDLE, type Act, type Heard, type RowAccount, type RowOutcome, type RowState, type ToConnect, type Undone } from './row-state'
import type { sayTo, signIn, SignInEnd, SignInFor } from './sign-in'
import { serviceOfAccount, stepToAsk } from './step-to-ask'

export interface FlowServer extends Pick<LineServer, 'stored' | 'save'> {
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
  /** What became of something a row had begun, when that is not what was wanted and the window is closed by now. */
  readonly onMissed: (row: string, outcome: RowOutcome) => void
}

export interface ConnectFlow {
  readonly rows: ReadonlySignal<ReadonlyMap<string, RowState>>
  connect(row: string, what: ToConnect): Promise<void>
  /** A new login, and once it is done, the account it connects. */
  signIn(row: string, service: string, what: Omit<ToConnect, 'connecting'>): Promise<void>
  /** A login for an account that is here, and then whether it answers. */
  signInAgain(row: string, account: string): Promise<void>
  /** Sends a line to the login of the row. */
  say(row: string, line: string): Promise<void>
  /** Ends the login of the row, if one runs. */
  stopSignIn(row: string): void
  /** The person went on to another row: a login that runs ends, and what was said of the last presses goes. */
  leave(): void
  /** Asks an account that is here whether it answers. */
  ask(row: string, account: string): Promise<void>
  /** Another key for an account that is here, and then whether it answers. */
  replaceKey(row: string, account: string, key: string): Promise<void>
  /** Puts a model of the account into an order. */
  place(row: string, plan: PlacePlan): Promise<void>
  /** Takes the account out again, with the step it was put in by. */
  takeBack(row: string): Promise<void>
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
const UNASKED = { kind: 'over', heard: null } as const

export function createConnectFlow(server: FlowServer, { onChanged, onMissed }: FlowEvents): ConnectFlow {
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
    attempt.put({ ...(account?.check.kind === 'asking' && { account: { ...account, check: UNASKED } }), outcome: null, ...start })
    return attempt
  }

  function tell(row: string, { put }: Attempt, outcome: RowOutcome): void {
    if (isClosed) onMissed(row, outcome)
    else put({ phase: IDLE.phase, outcome })
  }
  const fail = (row: string, attempt: Attempt, act: Act, why: Undone): void => tell(row, attempt, { kind: 'undone', act, why })

  async function ask({ put, signal }: Attempt, account: RowAccount): Promise<void> {
    put({ phase: IDLE.phase, account: { ...account, check: ASKING } })
    const settings = await server.stored()
    if (signal.aborted) return
    const step = settings && stepToAsk(settings, account.name, account.first)
    if (!step) return put({ account: { ...account, check: settings ? { kind: 'nothing' } : UNASKED } })
    const { model } = step.body
    let heard: Heard | null = null
    const end = await server.check([step], { signal, onAnswer: ({ answer }) => { heard = { model, answer } } })
    if (end.kind !== 'stopped') put({ account: { ...account, check: { kind: 'over', heard } } })
  }

  async function connect(row: string, { connecting, plan, first }: ToConnect): Promise<void> {
    const attempt = begin(row, { phase: { kind: 'busy', act: 'connect' }, account: null })
    let sentOn: ModelSettings | null = null
    let put: Put = null
    const done = await server.line.sendUndrawn((settings) => {
      const sent = toSend(settings, connecting, plan)
      sentOn = settings
      put = sent.put
      return server.connect(settings.revision, sent.connecting, sent.changes)
    }, (now) => sentOn && connectedSince(sentOn, now, connecting))
    if (done.kind !== 'done') return fail(row, attempt, 'connect', done)
    if (!isClosed) onChanged(row)
    await ask(attempt, { name: done.value.account, connected: done.value, put, first, check: ASKING })
  }

  /** Runs a login of the row to its end, and says so unless it signed in. */
  async function runLogin(row: string, who: SignInFor, attempt: Attempt): Promise<SignInEnd> {
    const { put, signal } = attempt
    const end = await server.signIn(who, {
      signal,
      onEvent: (event) => {
        const { phase } = stateOf(row)
        if (phase.kind === 'signing_in') put({ phase: { kind: 'signing_in', login: afterEvent(phase.login, event) } })
      },
    })
    if (end.kind === 'failed') fail(row, attempt, 'sign_in', end)
    if (end.kind === 'unheard') tell(row, attempt, { kind: 'unheard', act: 'sign_in' })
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

  async function disconnect({ revision }: ModelSettings, { name, put }: RowAccount): Promise<UndrawnAnswer<readonly string[], Refusal>> {
    const answer = await server.save(revision, [{ change: 'disconnect_account', account: name, with_steps: put !== null }])
    return answer.kind === 'saved' ? { kind: 'done', value: answer.warnings } : answer
  }

  return {
    rows,
    connect,
    stopSignIn,
    leave() {
      for (const row of rows.peek().keys()) stopSignIn(row)
      rows.value = new Map([...rows.peek()].map(([row, state]) => [row, state.phase.kind === 'idle' ? { ...state, outcome: null } : state]))
    },
    async signIn(row, service, what) {
      const attempt = begin(row, { phase: { kind: 'signing_in', login: STARTING }, account: null })
      const end = await runLogin(row, { service }, attempt)
      if (end.kind === 'done') await connect(row, { ...what, connecting: { service, with: { login: end.id } } })
    },
    async signInAgain(row, name) {
      const account = inHand(row, name)
      const attempt = begin(row, { phase: { kind: 'signing_in', login: STARTING } })
      const end = await runLogin(row, { account: name }, attempt)
      if (end.kind === 'done' || end.kind === 'unheard') await ask(attempt, account)
    },
    async say(row, line) {
      const { phase } = stateOf(row)
      const attempt = attempts.get(row)
      if (phase.kind !== 'signing_in' || phase.login.id === null || !attempt) return
      const update = (change: Partial<LoginView>) => {
        const now = stateOf(row).phase
        if (now.kind === 'signing_in') attempt.put({ phase: { kind: 'signing_in', login: { ...now.login, ...change } } })
      }
      update({ asks: false, unsent: null })
      const unsent = await server.say(phase.login.id, line)
      if (unsent !== null) update({ asks: true, unsent })
    },
    async ask(row, name) {
      const account = inHand(row, name)
      await ask(begin(row, {}), account)
    },
    async replaceKey(row, name, key) {
      const account = inHand(row, name)
      const attempt = begin(row, { phase: { kind: 'busy', act: 'replace_key' } })
      let sentOn = ''
      const done = await server.line.sendUndrawn<'replaced' | 'unheard', never>(({ revision }) => {
        sentOn = revision
        return server.replaceKey(revision, name, key)
      }, (now) => (now.revision === sentOn ? null : 'unheard'))
      if (done.kind !== 'done') return fail(row, attempt, 'replace_key', done)
      // The settings have moved on, which they do for a key as for anything else.
      if (done.value === 'unheard') tell(row, attempt, { kind: 'unheard', act: 'replace_key' })
      await ask(attempt, account)
    },
    async place(row, plan) {
      const { account, outcome: told } = stateOf(row)
      if (!account) return
      const last = told?.kind === 'undone' && told.why.kind !== 'refused' ? told.why : null
      const attempt = begin(row, { phase: { kind: 'busy', act: 'place' } })
      const settings = await server.stored()
      if (!settings) return fail(row, attempt, 'place', { kind: 'failed', message: '' })
      const service = serviceOfAccount(settings, account.name)
      if (!service) return fail(row, attempt, 'place', { kind: 'gone' })
      const outcome = await server.line.save(placing(settings, service.name, plan), () => !isClosed, last)
      // Once the window is closed, the line has said so on the card of the order.
      if (outcome.kind !== 'saved') return isClosed ? undefined : fail(row, attempt, 'place', outcome)
      await ask(attempt, { ...account, put: plan.kind, first: plan.first })
    },
    async takeBack(row) {
      const { account } = stateOf(row)
      if (!account) return
      const attempt = begin(row, { phase: { kind: 'busy', act: 'take_back' } })
      const done = await server.line.sendUndrawn(
        (settings) => disconnect(settings, account),
        (now) => (serviceOfAccount(now, account.name) ? null : []),
      )
      if (done.kind !== 'done') return fail(row, attempt, 'take_back', done)
      attempt.put({ phase: IDLE.phase, account: null, outcome: { kind: 'taken_back', warnings: done.value } })
      if (!isClosed) onChanged(row)
    },
    close() {
      isClosed = true
      for (const attempt of attempts.values()) attempt.stop()
    },
  }
}
