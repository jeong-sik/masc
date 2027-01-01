// The DevTools protocol over the one pipe to the browser. This process and
// every script send through it. Each script has a session of the browser to
// itself, in which its sessions of pages live: it hears its own events, cannot
// speak into another script's session, and leaves nothing behind when it ends.
import { setTimeout as delay } from 'node:timers/promises'
import { type Fields, SdkError } from './errors.ts'

export interface Message { id?: number; method?: string; params?: Fields; sessionId?: string; result?: Fields; error?: { code: number; message: string } }

const NO_SESSION = { code: -32001, message: 'Session with given id not found.' }
const ENDED = { code: -32000, message: 'the browser has ended' }

export class Protocol {
  readonly #write: (message: Message) => void
  readonly #waiting = new Map<number, (answer: Message) => void>()
  /** Whose session it is. */
  readonly #channels = new Map<string, Channel>()
  readonly #heard = new Set<(method: string, params: Fields) => void>()
  /** Sessions of this process's own, and who hears what they say. */
  readonly #watched = new Map<string, (message: Message) => void>()
  #next = 1
  #over = false

  constructor(write: (message: Message) => void) { this.#write = write }

  ask(message: Message, answered: (answer: Message) => void, limit?: number): void {
    if (this.#over) { answered({ error: ENDED }); return }
    const id = this.#next++
    let timeout: NodeJS.Timeout | undefined
    if (limit === undefined) this.#waiting.set(id, answered)
    else {
      // A live connection can lose just one reply. A late reply has no
      // caller, and must not change the result of a later attempt.
      timeout = setTimeout(() => {
        if (this.#waiting.delete(id)) answered({ error: { code: -32000, message: `no answer within ${limit}ms` } })
      }, limit)
      this.#waiting.set(id, answer => { clearTimeout(timeout); answered(answer) })
    }
    try { this.#write({ ...message, id }) }
    catch (error) { clearTimeout(timeout); this.#waiting.delete(id); throw error }
  }
  send(method: string, params: Fields = {}, sessionId?: string, limit?: number): Promise<Fields> {
    return new Promise((resolve, reject) => {
      this.ask({ method, params, ...(sessionId === undefined ? {} : { sessionId }) },
        ({ result, error }) => { if (error) reject(new SdkError(`${method}: ${error.message}`)); else resolve(result ?? {}) }, limit)
    })
  }
  /** What the browser says by itself to this process, outside of any session. */
  hear(listener: (method: string, params: Fields) => void): void { this.#heard.add(listener) }

  arrived(message: Message): void {
    const { id, method, params = {}, sessionId } = message
    if (id !== undefined) {
      const answered = this.#waiting.get(id)
      this.#waiting.delete(id)
      answered?.(message)
      return
    }
    if (method === undefined) return
    const other = String(params['sessionId'])
    if (sessionId === undefined) {
      if (method === 'Target.detachedFromTarget') this.#watched.delete(other)
      for (const listener of this.#heard) listener(method, params)
      return
    }
    const channel = this.#channels.get(sessionId)
    if (channel === undefined) { this.#watched.get(sessionId)?.(message); return }
    if (method === 'Target.attachedToTarget') this.#channels.set(other, channel)
    channel.event(message)
    if (method === 'Target.detachedFromTarget') this.#channels.delete(other)
  }
  ended(): void {
    this.#over = true
    const waiting = [...this.#waiting.values()]
    this.#waiting.clear()
    for (const answered of waiting) answered({ error: ENDED })
  }

  owns(channel: Channel, sessionId: string): boolean { return this.#channels.get(sessionId) === channel }
  /** A way to the browser for one script. */
  async channel(heard: (message: Message) => void): Promise<Channel> {
    const root = String((await this.send('Target.attachToBrowserTarget'))['sessionId'])
    const channel = new Channel(this, root, heard)
    this.#channels.set(root, channel)
    return channel
  }
  /** Ends a script's sessions. What they had switched on in a page is switched off with them. */
  async close(channel: Channel): Promise<void> {
    for (const [sessionId, owner] of this.#channels) if (owner === channel) this.#channels.delete(sessionId)
    await this.send('Target.detachFromTarget', { sessionId: channel.root })
  }

  async #attach(targetId: string): Promise<string> { return String((await this.send('Target.attachToTarget', { targetId, flatten: true }))['sessionId']) }
  /** A session of this process's own on one target, for as long as the target is there. */
  async watch(targetId: string, heard: (message: Message) => void): Promise<string> {
    const sessionId = await this.#attach(targetId)
    this.#watched.set(sessionId, heard)
    return sessionId
  }
  /** Work in a session of this process's own on one target, which ends with it, or after so many milliseconds. */
  async within<T>(targetId: string, work: (send: (method: string, params?: Fields) => Promise<Fields>) => Promise<T>, limit?: number): Promise<T> {
    const sessionId = await this.#attach(targetId)
    const late = limit === undefined ? [] : [delay(limit, undefined, { ref: false }).then(() => { throw new SdkError(`no answer within ${limit}ms`) })]
    try { return await Promise.race([work((method, params) => this.send(method, params, sessionId)), ...late]) }
    finally { void this.send('Target.detachFromTarget', { sessionId }).catch(() => undefined) }
  }
}

/** What the console of a page says. The browser writes every value out for it, which the page sees by the clock. */
const CONSOLE = new Set(['Runtime.consoleAPICalled', 'Runtime.exceptionThrown'])

export class Channel {
  readonly root: string
  readonly #protocol: Protocol
  readonly #heard: (message: Message) => void
  // ego lite hides from a page that a script listens to it (`egoAutomated`),
  // also while the script has Runtime on. Chrome does not have that, so here
  // Runtime is on for a script that hides, and off in the browser. It is
  // switched on and off again at once when there are contexts to tell of.
  /** The session of each page that the script works in. */
  readonly #pages = new Map<string, string>()
  /** The sessions that hide. */
  readonly #hidden = new Set<string>()
  /** The sessions whose script has Runtime on, with the contexts it was told of. */
  readonly #listening = new Map<string, Set<string>>()

  constructor(protocol: Protocol, root: string, heard: (message: Message) => void) { this.#protocol = protocol; this.root = root; this.#heard = heard }

  /** To the script this session is the browser itself, so it does not show. */
  event({ sessionId, ...message }: Message): void {
    if (message.method === 'Target.attachedToTarget') this.#pages.set(String((message.params?.['targetInfo'] as Fields | undefined)?.['targetId']), String(message.params?.['sessionId']))
    if (sessionId !== undefined && message.method !== undefined && this.#withheld(sessionId, message.method, message.params)) return
    this.#heard(sessionId === undefined || sessionId === this.root ? message : { ...message, sessionId })
  }
  /** Something that this process says of a page, if the script works in it. */
  happened(targetId: string, message: Message): void { const sessionId = this.#pages.get(targetId); if (sessionId !== undefined) this.#heard({ ...message, sessionId }) }
  /** The page that a session of this script is in. */
  pageOf(sessionId: string): string | undefined { for (const [targetId, session] of this.#pages) if (session === sessionId) return targetId; return undefined }
  #withheld(sessionId: string, method: string, params: Fields = {}): boolean {
    if (method === 'Runtime.executionContextCreated') {
      const told = this.#listening.get(sessionId), context = String((params['context'] as Fields | undefined)?.['uniqueId'])
      if (told === undefined || told.has(context)) return true
      told.add(context)
      return false
    }
    return this.#hidden.has(sessionId) && CONSOLE.has(method)
  }
  /** Tells a script that hides of the contexts it has not heard of. */
  #contexts(sessionId: string, done: (answer: Message) => void): void {
    this.#protocol.ask({ method: 'Runtime.enable', sessionId }, done)
    this.#protocol.ask({ method: 'Runtime.disable', sessionId }, () => undefined)
  }
  #hide(sessionId: string, done: () => void): void {
    this.#hidden.add(sessionId)
    if (this.#listening.has(sessionId)) this.#protocol.ask({ method: 'Runtime.disable', sessionId }, done); else done()
  }
  #show(sessionId: string, done: () => void): void {
    // Chrome tells of the console from its start when Runtime goes on, before it answers. The script had it on all along.
    const shown = () => { this.#hidden.delete(sessionId); done() }
    if (this.#listening.has(sessionId)) this.#protocol.ask({ method: 'Runtime.enable', sessionId }, shown); else shown()
  }
  /** Answers a message without asking the browser. */
  answer({ id, sessionId }: Message, answer: Message): void { this.#heard({ ...answer, ...(id === undefined ? {} : { id }), ...(sessionId === undefined ? {} : { sessionId }) }) }
  /** Sends a message of the script, and says when the browser has carried it out. */
  send(message: Message, done: () => void = () => undefined): void {
    const { method, params, sessionId = this.root } = message
    if (!this.#protocol.owns(this, sessionId)) { this.answer(message, { error: NO_SESSION }); return }
    const answered = ({ result, error }: Message) => { if (!error) done(); this.answer(message, error ? { error } : { result: result ?? {} }) }
    if (method === 'egoAutomated.enable') { this.#hide(sessionId, () => { answered({}) }); return }
    if (method === 'egoAutomated.disable') { this.#show(sessionId, () => { answered({}) }); return }
    const hidden = this.#hidden.has(sessionId)
    if (method === 'Runtime.disable') this.#listening.delete(sessionId)
    if (method === 'Runtime.enable') {
      const before = this.#listening.has(sessionId)
      if (!before) this.#listening.set(sessionId, new Set())
      if (hidden) { if (before) answered({}); else this.#contexts(sessionId, answered); return }
    }
    // A world that was made is told of before the answer, as it is while Runtime is on.
    const told = method === 'Page.createIsolatedWorld' && hidden && this.#listening.has(sessionId)
      ? (answer: Message) => { this.#contexts(sessionId, () => { answered(answer) }) } : answered
    this.#protocol.ask({ ...(method === undefined ? {} : { method }), ...(params === undefined ? {} : { params }), sessionId }, told)
  }
}
