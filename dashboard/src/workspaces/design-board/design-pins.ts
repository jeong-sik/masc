/** The words that people leave at places of the drafts. Each goes to the studio as soon as it is left. Until the studio is
 *  known to have it, this browser keeps it. */

import { signal, type Signal } from '@preact/signals-react'
import { readPersistedValue } from '../../lib/persisted-ui-signal'
import { Schema, type WireSchema } from '../../lib/wire-schema'
import type { Pin, Word } from './design-answers'
import type { Line } from './design-line'
import type { DesignStore } from './design-store'

/** How far a word has come. Nothing says whether a `lost` one is there. */
type Way =
  | { readonly kind: 'kept'; readonly pin: Pin }
  | { readonly kind: 'sending' }
  | { readonly kind: 'refused' | 'lost'; readonly say: string }

/** A word as the screen shows it. */
export interface Left extends Word {
  readonly key: string
  readonly way: Way
}

interface Going { readonly word: Word; readonly way: Exclude<Way, { readonly kind: 'kept' }> }

/** The same words at the same place are one. */
const keyOf = ({ draft, frame, x, y, say }: Word) => JSON.stringify([draft, frame, x, y, say])
const wordOf = ({ draft, frame, x, y, say }: Word): Word => ({ draft, frame, x, y, say })

const WordShape: WireSchema<Word> = Schema.Struct({
  draft: Schema.Int, frame: Schema.String, x: Schema.Int, y: Schema.Int, say: Schema.String,
})
const readWord = Schema.decodeUnknownSync(WordShape)
const readWords = Schema.decodeUnknownSync(Schema.Array(WordShape))

export interface Pins {
  /** Every word of a design. */
  of(design: string): readonly Left[]
  leave(design: string, word: Word): void
  /** Takes a word back. Says why when it is still there. */
  takeBack(design: string, word: Left): Promise<string | null>
  /** Sends once more what is not known to be there. */
  send(design: string): Promise<void>
  /** The same for every design that was open. */
  sendAll(): void
}

export function openPins(installationId: string, line: Line, store: DesignStore): Pins {
  const going = new Map<string, Signal<readonly Going[]>>()
  const storageKey = (design: string) => `dashboard:design-pins:${JSON.stringify([installationId, design])}`

  const wordPrefix = (design: string) => `${storageKey(design)}:`
  const wordKey = (design: string, key: string) => `${wordPrefix(design)}${key}`

  function goingOf(design: string): Signal<readonly Going[]> {
    const had = going.get(design)
    if (had !== undefined) return had
    let kept: readonly Word[] = []
    try {
      const storage = window.localStorage
      const legacyKey = storageKey(design)
      const words = new Map<string, Word>()
      for (const key of Object.keys(storage)) {
        if (!key.startsWith(wordPrefix(design))) continue
        const word = readPersistedValue<Word | null>(storage.getItem(key), null, raw => readWord(JSON.parse(raw)))
        if (word !== null) words.set(keyOf(word), word)
      }
      const legacy = readPersistedValue(storage.getItem(legacyKey), [], raw => readWords(JSON.parse(raw)))
      for (const word of legacy) words.set(keyOf(word), word)
      kept = [...words.values()]
      if (legacy.length > 0) {
        for (const word of legacy) storage.setItem(wordKey(design, keyOf(word)), JSON.stringify(word))
        storage.removeItem(legacyKey)
      }
    } catch {
      // A browser that lets nothing be stored has kept nothing.
    }
    const words = signal<readonly Going[]>(kept.map(word => ({ word, way: { kind: 'lost', say: '' } })))
    going.set(design, words)
    return words
  }

  function change(design: string, to: (words: readonly Going[]) => readonly Going[]): void {
    const words = goingOf(design)
    words.value = to(words.peek())
  }

  function drop(design: string, key: string): void {
    change(design, had => had.filter(({ word }) => keyOf(word) !== key))
    try {
      window.localStorage.removeItem(wordKey(design, key))
    } catch {
      // The browser does not allow access to the store.
    }
  }
  const turn = (design: string, word: Word, way: Going['way']) =>
    change(design, had => had.map(one => (keyOf(one.word) === keyOf(word) ? { word, way } : one)))

  function wordsOf(design: string): readonly Left[] {
    const known = store.design(design).value
    const words = new Map<string, Left>()
    for (const { word, way } of goingOf(design).value) words.set(keyOf(word), { ...word, key: keyOf(word), way })
    if (known.kind !== 'known') return [...words.values()]
    for (const pin of known.value.pins) words.set(keyOf(pin), { ...wordOf(pin), key: keyOf(pin), way: { kind: 'kept', pin } })
    return [...words.values()]
  }

  async function sendOne(design: string, word: Word): Promise<void> {
    const became = await line.act('pin', { design, ...word })
    if (became.kind !== 'done') { turn(design, word, became); return }
    const { value: pin } = became
    // Until the design is known, the word has no other place on the screen.
    if (store.design(design).peek().kind !== 'known') await store.readDesign(design)
    store.amend(design, had => ({ ...had, pins: [...had.pins.filter(({ id }) => id !== pin.id), pin] }))
    drop(design, keyOf(word))
    // The way is open again, for those that were lost before this one too.
    void send(design)
  }

  /** A word whose answer was lost may be there. So the design is read before it is sent once more. */
  async function send(design: string): Promise<void> {
    const words = goingOf(design).peek().filter(({ way }) => way.kind === 'lost').map(({ word }) => word)
    if (words.length === 0) return
    for (const word of words) turn(design, word, { kind: 'sending' })
    await store.readDesign(design)
    const known = store.design(design).peek()
    const say = known.kind === 'failed' ? known.say : known.kind === 'known' ? known.trouble : undefined
    const there = new Set(known.kind === 'known' ? known.value.pins.map(keyOf) : [])
    for (const word of words) {
      if (there.has(keyOf(word))) drop(design, keyOf(word))
      else if (say !== undefined) turn(design, word, { kind: 'lost', say })
      else void sendOne(design, word)
    }
  }

  return {
    of: wordsOf,
    leave(design, word) {
      if (wordsOf(design).some(({ key }) => key === keyOf(word))) return
      try {
        window.localStorage.setItem(wordKey(design, keyOf(word)), JSON.stringify(word))
      } catch {
        // It is sent all the same, as long as the page is open.
      }
      change(design, had => [...had, { word, way: { kind: 'sending' } }])
      void sendOne(design, word)
    },
    async takeBack(design, { key, way }) {
      if (way.kind === 'kept') {
        const { id } = way.pin
        const became = await line.act('unpin', { design, id })
        if (became.kind !== 'done') return became.say
        store.amend(design, had => ({ ...had, pins: had.pins.filter(pin => pin.id !== id) }))
      }
      // Also when the studio had it: a word whose answer was lost would be sent again.
      drop(design, key)
      return null
    },
    send,
    sendAll() { for (const design of going.keys()) void send(design) },
  }
}
