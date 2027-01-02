// What a person's hands did on the keys, turned into the press calls of a
// shared machine whose program watches the keys.
//
// The machine runs only inside a call, and a call lets its keys go when it
// ends. No frame runs between two calls, so a key that is down to the end of
// one call and down again from the start of the next never went up for the
// game. A key held here goes out as such a chain, each call as long as the
// key was really down since the last one.

/** A press by time: the body of `POST /api/v1/msx/press` and `/api/v1/dos/press`. */
export type KeyMove = {
  readonly keys: readonly string[]
  readonly hold_frames: number
  readonly frames: number
  /** The keys one after another, each down and up, instead of together. */
  readonly sequence?: true
}

export type KeyTurn<Move = KeyMove> =
  | { readonly kind: 'move'; readonly move: Move }
  /** A key is down, and too little time has passed to send more of it. */
  | { readonly kind: 'wait'; readonly ms: number }
  | { readonly kind: 'idle' }

export type Hand = 'keyboard' | 'button' | 'gamepad'

const FRAME_MS = 1000 / 60
// The MSX BIOS reads the keyboard once in three frames, so a key that is down,
// or up, for less can pass unseen. Five is the press the route makes by default.
const SEEN_FRAMES = 5
// The machine stops when no key is down. It runs this much further after the
// last one went up, so the picture shows what the key did.
const AFTER_FRAMES = 10
// The longest piece of a hold in one call. On a machine slower than real time
// the game runs slower instead of falling behind: it is never more than one
// piece from stopping when the key goes up.
const PIECE_FRAMES = 15
// The most frames one call may run.
const CALL_FRAMES = 300

// The same keys down from [from] until [to]; null while they still are.
type Stretch = {
  keys: readonly string[]
  // Pointer controls and non-text keys can form even a very short chord.
  typing: boolean
  // The keys that were down just before it.
  readonly after: readonly string[]
  readonly from: number
  to: number | null
  // No key was down after it. False when other keys took over at [to].
  released: boolean
  // Some of it went out, and the calls so far cover its time up to [paid].
  sent: boolean
  paid: number
}

const framesIn = (ms: number) => Math.round(ms / FRAME_MS)
const clamp = (low: number, value: number, high: number) => Math.min(high, Math.max(low, value))

// Only overlapping keystrokes from a keyboard can be fast typing. A
// button is a control even when its label also names a printable key.
const typingKey = (key: string) => key.length === 1 || key === 'space' || key === 'return' || key === 'backspace'

// Fast typing presses the next key before the last one is up. The two were
// together for too short to be meant, and only the newer one is still down.
function isTypedOver({ sent, typing, keys, after, from }: Stretch, to: number, still: readonly string[]): boolean {
  const pressed = keys.filter(key => !after.includes(key))
  return typing && !sent && after.length > 0 && still.length > 0 && framesIn(to - from) < SEEN_FRAMES
    && pressed.length === still.length && pressed.every(key => still.includes(key))
}

// The MSX keyboard has all of these. A sign may have no key there, and the
// machine refuses a whole call for one key it does not have.
const isOnKeyboard = (key: string) => key.length > 1 || /^[a-z0-9]$/i.test(key)

export class HeldKeys {
  private readonly held = new Map<string, { readonly hand: Hand; readonly key: string }>()
  private stretches: Stretch[] = []

  /** [id] names the physical key or button, which a later [up] gives again. */
  down(hand: Hand, id: string, key: string, at: number): void {
    const holder = hand + ' ' + id
    if (this.held.has(holder)) return
    this.held.set(holder, { hand, key })
    this.change(at)
  }

  /** Each of [keys] pressed, one after another. What is held stays down
      through them, and alone between them, so the same key twice is two
      presses. A held key that is one of them goes up and down again, or the
      game would see no press of it. */
  inTurn(keys: readonly string[], at: number): void {
    const still = [...new Set([...this.held.values()].map(one => one.key))]
    const last = this.stretches.at(-1)
    if (last !== undefined && last.to === null) last.to = at
    let after = still
    const step = (down: string[]) => {
      const before = this.stretches.at(-1)
      if (down.length > 0) {
        this.stretches.push({ keys: down, typing: false, after, from: at, to: at, released: false, sent: false, paid: at })
      } else if (before !== undefined) before.released = true
      after = down
    }
    for (const key of keys) {
      step(still.includes(key) ? still.filter(one => one !== key) : [...still, key])
      step(still)
    }
    const held = this.stretches.at(-1)
    if (still.length > 0 && held !== undefined) held.to = null
  }

  /** Whether the key was down. */
  up(hand: Hand, id: string, at: number): boolean {
    const wasDown = this.held.delete(hand + ' ' + id)
    if (wasDown) this.change(at)
    return wasDown
  }

  /** Every key [hand] holds goes up; without a hand, every key. Whether one was down. */
  letGo(at: number, hand?: Hand): boolean {
    const before = this.held.size
    for (const [holder, one] of this.held) {
      if (hand === undefined || one.hand === hand) this.held.delete(holder)
    }
    const wereDown = this.held.size !== before
    if (wereDown) this.change(at)
    return wereDown
  }

  /** Forgets what was not sent, and the keys still down with it. */
  clear(): void {
    this.held.clear()
    this.stretches = []
  }

  get idle(): boolean {
    return this.stretches.length === 0
  }

  /** The presses of which nothing went out yet, oldest first. */
  waiting(): string[] {
    return this.stretches.filter(one => !one.sent).map(one => one.keys.join('+'))
  }

  /** What to send at [at]. A move is taken: the next call goes on after it. */
  next(at: number): KeyTurn {
    for (let first = this.stretches[0]; first !== undefined; first = this.stretches[0]) {
      if (first.to === null) return this.hold(first, at)
      const taps = this.taps()
      if (taps !== null) return { kind: 'move', move: taps }
      const held = this.heldFrames(first, first.to)
      this.stretches.shift()
      if (first.released) {
        const hold_frames = Math.max(1, held)
        return {
          kind: 'move',
          move: { keys: first.keys, hold_frames, frames: hold_frames + this.framesUp(first.to, this.stretches[0]) },
        }
      }
      if (held > 0) return { kind: 'move', move: { keys: first.keys, hold_frames: held, frames: held } }
    }
    return { kind: 'idle' }
  }

  private change(at: number): void {
    const held = [...this.held.values()]
    const keys = [...new Set(held.map(one => one.key))]
    const typing = held.every(({ hand, key }) => hand === 'keyboard' && typingKey(key))
    const last = this.stretches.at(-1)
    if (last !== undefined && this.isOneChange(last, { keys, typing }, at)) return
    const after = last !== undefined && last.to === null ? last.keys : []
    if (last !== undefined && last.to === null) {
      last.to = at
      last.released = keys.length === 0
      if (isTypedOver(last, at, keys)) {
        // One key after the other, as if the first went up in time.
        this.stretches.pop()
        const typed = this.stretches.at(-1)
        if (typed !== undefined && typed.to === last.from) typed.released = true
      }
    }
    if (keys.length === 0) return
    this.stretches.push({ keys, typing, after, from: at, to: null, released: false, sent: false, paid: at })
  }

  // A gamepad button can stand for two keys, and two buttons can change in one
  // look at it. What happens to the keys in one moment is one change, or a
  // chord would go out one key at a time.
  private isOneChange(last: Stretch, { keys, typing }: Pick<Stretch, 'keys' | 'typing'>, at: number): boolean {
    if (last.to !== null || last.sent || last.from !== at) return false
    // A key that went down in this moment and up again is a press to send.
    if (last.keys.some(key => !keys.includes(key) && !last.after.includes(key))) return false
    if (keys.length > 0) {
      last.keys = keys
      last.typing = typing
      return true
    }
    // The last of the keys that were down before this moment went up in it.
    const before = this.stretches.at(-2)
    if (before === undefined || before.to !== at) return false
    this.stretches.pop()
    before.released = true
    return true
  }

  // The next piece of keys that are still down.
  private hold(stretch: Stretch, at: number): KeyTurn {
    const owed = Math.floor((at - stretch.paid) / FRAME_MS)
    if (stretch.sent && owed < SEEN_FRAMES) {
      return { kind: 'wait', ms: Math.max(1, Math.ceil(stretch.paid + SEEN_FRAMES * FRAME_MS - at)) }
    }
    const frames = clamp(SEEN_FRAMES, owed, PIECE_FRAMES)
    stretch.sent = true
    stretch.paid = owed > PIECE_FRAMES ? at : stretch.paid + frames * FRAME_MS
    return { kind: 'move', move: { keys: stretch.keys, hold_frames: frames, frames } }
  }

  // The frames still to run with the keys of a finished stretch down.
  private heldFrames(stretch: Stretch, to: number): number {
    return stretch.sent
      ? clamp(0, framesIn(to - stretch.paid), PIECE_FRAMES)
      : clamp(SEEN_FRAMES, framesIn(to - stretch.from), CALL_FRAMES - AFTER_FRAMES)
  }

  private framesUp(to: number, next: Stretch | undefined): number {
    return next === undefined ? AFTER_FRAMES : clamp(SEEN_FRAMES, framesIn(next.from - to), AFTER_FRAMES)
  }

  // Keys tapped while a call was on its way go out together, or each would
  // wait for the answer to the one before it. Null when fewer than two wait.
  private taps(): KeyMove | null {
    const keys: string[] = []
    let hold = 0
    let up = 0
    for (const [index, one] of this.stretches.entries()) {
      const [key] = one.keys
      if (one.sent || !one.released || one.to === null) break
      if (key === undefined || one.keys.length > 1 || !isOnKeyboard(key)) break
      const held = this.heldFrames(one, one.to)
      if (held > PIECE_FRAMES || (keys.length + 1) * (PIECE_FRAMES + AFTER_FRAMES) > CALL_FRAMES) break
      keys.push(key)
      hold = Math.max(hold, held)
      up = Math.max(up, this.framesUp(one.to, this.stretches[index + 1]))
    }
    if (keys.length < 2) return null
    this.stretches.splice(0, keys.length)
    return { keys, hold_frames: hold, frames: hold + up, sequence: true }
  }
}
