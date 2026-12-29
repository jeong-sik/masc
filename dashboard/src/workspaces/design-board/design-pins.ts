/** The words that people leave at places of the drafts. Each goes to the studio as soon as it is left, and from there to
 *  the Keeper. Until both are known to have it, this browser keeps it for that person alone (`Board.marksScope`): it is sent
 *  once more by itself, and must not go out as the word of whoever signs in next. */

import { computed, signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { readPersistedValue } from '../../lib/persisted-ui-signal'
import { isRecord } from '../../lib/type-guards'
import { readWord, type Pin, type Word } from './design-answers'
import type { Line } from './design-line'
import { troubleIn, type DesignStore } from './design-store'

/** How far a word has come. Nothing says whether a `lost` one is there. */
type Way =
  | { readonly kind: 'kept'; readonly pin: Pin }
  | { readonly kind: 'sending' }
  | { readonly kind: 'refused' | 'lost'; readonly say: string }

/** A word as the screen shows it. */
export interface Left extends Word {
  readonly key: string
  /** The Keeper that left it. */
  readonly by?: string
  readonly way: Way
}

interface Going {
  readonly word: Word
  /** A tab can still send its own word when the browser refused to save it. */
  readonly inStorage: boolean
  readonly way: Exclude<Way, { readonly kind: 'kept' }>
}

// An older entry is a bare word whose delivery is unknown. A refusal
// belongs to its author too, but must stay out of the retry queue.
function readSavedWord(raw: string | null): Going | null {
  return readPersistedValue<Going | null>(raw, null, text => {
    const value: unknown = JSON.parse(text)
    const word = readWord(value)
    const refusal = isRecord(value) ? value.refusal : undefined
    const way = typeof refusal === 'string' ? { kind: 'refused', say: refusal } as const
      : { kind: 'lost', say: '' } as const
    return { word, inStorage: true, way }
  })
}

/** Only another note on the very same picture, about the same element, can confirm a lost write. */
const keyOf = ({ draft, frame, x, y, say, picture, picked }: Word) =>
  JSON.stringify([draft, frame, x, y, say, ...(picture === undefined ? [] : [picture]), ...(picked === undefined ? [] : [{ picked }])])
const wordOf = ({ draft, frame, x, y, say, picture, picked }: Word): Word => ({ draft, frame, x, y, say, picture, picked })

/** The same words of a Keeper are another word, and confirm nothing that a person sent. */
const keyOfPin = (pin: Pin) => (pin.who === undefined ? keyOf(pin) : JSON.stringify([keyOf(pin), pin.who]))

/** Whose a word is and what it says, in one line. */
export const saidBy = ({ by, say }: Pick<Left, 'by' | 'say'>) => (by === undefined ? `남긴 말: ${say}` : `${by}의 말: ${say}`)

/** Where a word was left, as the tools of a Keeper take it. */
export function placeOf(design: string, { draft, frame, x, y, mark, picked, on }: Pin): string {
  const element = mark ?? picked
  return `${design}/${draft}${element === undefined ? '' : `#${element}`}${on === undefined ? '' : ` (${on})`}, ${frame} 화면의 (${x}, ${y})`
}

/** Tells the Keeper of a word that the studio keeps. `false` when nothing says whether that arrived. */
export type Tell = (design: string, pin: Pin) => Promise<boolean>

export interface Pins {
  /** Every word of a design. */
  of(design: string): readonly Left[]
  leave(design: string, word: Word): void
  /** Takes a word back. Says why when it is still there. */
  takeBack(design: string, word: Left): Promise<string | null>
  /** Resolves when no word is on its way from here: each has arrived, or is known not to have. */
  still(design: string): Promise<void>
  /** These words went to the Keeper with an answer. No copy here brings them any more. */
  settle(design: string, pins: readonly Pin[]): void
  /** Sends once more what is not known to be there. */
  send(design: string): Promise<void>
  /** The same for every design that was open. */
  sendAll(): void
}

export function openPins(scope: string, line: Line, store: DesignStore, tell: Tell): Pins {
  const going = new Map<string, Signal<readonly Going[]>>()
  /** Every word has an entry of its own: two tabs with one list between them would wipe out each other's words. */
  const wordPrefix = (design: string) => `dashboard:design-pins:${JSON.stringify([scope, design])}:`
  const wordKey = (design: string, key: string) => `${wordPrefix(design)}${key}`

  function goingOf(design: string): Signal<readonly Going[]> {
    const had = going.get(design)
    if (had !== undefined) return had
    let kept: readonly Going[] = []
    try {
      const storage = window.localStorage
      kept = Object.keys(storage).filter(key => key.startsWith(wordPrefix(design))).flatMap((key) => {
        const saved = readSavedWord(storage.getItem(key))
        return saved === null ? [] : [saved]
      })
    } catch {
      // A browser that lets nothing be stored has kept nothing.
    }
    const words = signal<readonly Going[]>(kept)
    going.set(design, words)
    return words
  }

  function change(design: string, to: (words: readonly Going[]) => readonly Going[]): void {
    const words = goingOf(design)
    words.value = to(words.peek())
  }

  function drop(design: string, key: string): string | null {
    const local = goingOf(design).peek().find(({ word }) => keyOf(word) === key)
    // A different tab can have saved a copy since this one opened the design.
    if (local === undefined || local.inStorage) {
      try {
        window.localStorage.removeItem(wordKey(design, key))
      } catch {
        // A server pin with no pending copy here can still be removed in a storage-free browser.
        if (local !== undefined) {
          const say = '브라우저에 저장한 말을 지우지 못했습니다. 다른 탭에서 다시 보낼 수 있습니다.'
          turn(design, local.word, { kind: 'refused', say })
          return say
        }
      }
    }
    change(design, had => had.filter(({ word }) => keyOf(word) !== key))
    return null
  }
  const turn = (design: string, word: Word, way: Going['way']) =>
    change(design, had => had.map(one => (one.word === word ? { ...one, way } : one)))

  /** Another tab may have withdrawn or delivered this word during the read or while another call was ahead of it. */
  function stillPending(design: string, word: Word): boolean {
    const local = goingOf(design).peek().find(one => one.word === word)
    if (local === undefined || local.way.kind === 'refused') return false
    if (!local.inStorage) return true
    try {
      const saved = readSavedWord(window.localStorage.getItem(wordKey(design, keyOf(word))))
      if (saved?.way.kind === 'refused') {
        turn(design, word, saved.way)
        return false
      }
      if (saved !== null) return true
    } catch {
      turn(design, word, { kind: 'lost', say: '브라우저에 저장한 말을 확인하지 못했습니다.' })
      return false
    }
    change(design, had => had.filter(one => one.word !== word))
    return false
  }

  // A pointer move or zoom does not change the server pins or the pending
  // copies. Share this projection across the stage, history and revision form.
  const byDesign = new Map<string, ReadonlySignal<readonly Left[]>>()
  function wordsOf(design: string): readonly Left[] {
    let words = byDesign.get(design)
    if (!words) {
      // A refresh can change the reading status while the pins stay put.
      // Keep the same projection until the pins or the local copies change.
      const pins = computed(() => {
        const known = store.design(design).value
        return known.kind === 'known' ? known.value.pins : undefined
      })
      words = computed(() => collect(design, pins.value))
      byDesign.set(design, words)
    }
    return words.value
  }

  function collect(design: string, pins: readonly Pin[] | undefined): readonly Left[] {
    const words = new Map<string, Left>()
    for (const { word, way } of goingOf(design).value) {
      const key = keyOf(word)
      words.set(key, { ...word, key, way })
    }
    for (const pin of pins ?? []) {
      const key = keyOfPin(pin)
      words.set(key, { ...wordOf(pin), key, by: pin.who, way: { kind: 'kept', pin } })
    }
    return [...words.values()]
  }

  function keepRefusal(design: string, word: Word, say: string) {
    const local = goingOf(design).peek().find(one => one.word === word)
    if (!local) return
    if (local.inStorage) {
      const key = wordKey(design, keyOf(word))
      try {
        // A withdrawal in another tab must win over a late refusal.
        if (window.localStorage.getItem(key) === null) {
          change(design, had => had.filter(one => one !== local))
          return
        }
        window.localStorage.setItem(key, JSON.stringify({ ...word, refusal: say }))
      } catch {
        // Storage may be full. Retire the retry and keep the word in this tab.
        try { window.localStorage.removeItem(key) } catch {
          say += ' 브라우저에 거절 상태를 저장하지 못했습니다.'
        }
      }
    }
    turn(design, word, { kind: 'refused', say })
  }

  async function sendOne(design: string, word: Word): Promise<void> {
    const became = await line.actIfCurrent('pin', { design, ...word }, () => stillPending(design, word))
    if (became === null) return
    if (became.kind === 'refused') return keepRefusal(design, word, became.say)
    if (became.kind === 'lost') { turn(design, word, became); return }
    const { value: pin } = became
    // Until the design is known, the word has no other place on the screen.
    if (store.design(design).peek().kind !== 'known') await store.readDesign(design)
    store.amend(design, had => ({ ...had, pins: [...had.pins.filter(({ id }) => id !== pin.id), pin] }))
    // The way is open again, for those that were lost before this one too.
    void send(design)
    await passOn(design, word, pin)
  }

  /** On the screen the studio's own pin has taken the place of this copy. It stays until the Keeper has the word, too. */
  async function passOn(design: string, word: Word, pin: Pin): Promise<void> {
    if (await tell(design, pin)) drop(design, keyOf(word))
    else turn(design, word, { kind: 'lost', say: '' })
  }

  /** A word whose answer was lost may be there. So the design is read before it is sent once more. */
  async function send(design: string): Promise<void> {
    const words = goingOf(design).peek().filter(({ way }) => way.kind === 'lost').map(({ word }) => word)
    if (words.length === 0) return
    for (const word of words) turn(design, word, { kind: 'sending' })
    await store.readDesign(design)
    const known = store.design(design).peek()
    const say = troubleIn(known)
    const there = new Map((known.kind === 'known' ? known.value.pins : []).map(pin => [keyOfPin(pin), pin]))
    for (const word of words) {
      const pin = there.get(keyOf(word))
      if (pin !== undefined) {
        if (stillPending(design, word)) void passOn(design, word, pin)
      } else if (say !== undefined) turn(design, word, { kind: 'lost', say })
      else void sendOne(design, word)
    }
  }

  return {
    of: wordsOf,
    leave(design, word) {
      if (wordsOf(design).some(({ key }) => key === keyOf(word))) return
      let inStorage = false
      try {
        window.localStorage.setItem(wordKey(design, keyOf(word)), JSON.stringify(word))
        inStorage = true
      } catch {
        // It is sent all the same, as long as the page is open.
      }
      change(design, had => [...had, { word, inStorage, way: { kind: 'sending' } }])
      void sendOne(design, word)
    },
    async takeBack(design, { key, way }) {
      // A pending copy must not outlive an unpin, even when the server already has the pin.
      const trouble = drop(design, key)
      if (trouble !== null) return trouble
      if (way.kind === 'kept') {
        const { id } = way.pin
        const became = await line.act('unpin', { design, id })
        if (became.kind !== 'done') return became.say
        store.amend(design, had => ({ ...had, pins: had.pins.filter(pin => pin.id !== id) }))
      }
      return null
    },
    still: design => new Promise((resolve) => {
      const words = goingOf(design)
      const isStill = () => words.peek().every(({ way }) => way.kind !== 'sending')
      if (isStill()) { resolve(); return }
      const stop = words.subscribe(() => {
        if (!isStill()) return
        stop()
        resolve()
      })
    }),
    settle(design, pins) { for (const pin of pins) drop(design, keyOf(pin)) },
    send,
    sendAll() { for (const design of going.keys()) void send(design) },
  }
}
