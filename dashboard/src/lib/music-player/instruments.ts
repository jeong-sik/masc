// Where the instruments of the music player come from.
import soundFontUrl from '@coderline/alphatab/soundfont/sonivox.sf2?url'
import { fetchWithTimeout } from '../../api/core'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { FontFile } from './player'
import type { Instrument } from './song'

const TIMEOUT = 120_000
/** The server's answer where no SoundFont is set (server_routes_http_routes_music.ml). */
const NO_SOUNDFONT = 'no_soundfont'

let shipped: Promise<FontFile> | null = null

/** The small font that comes with the page, with all of its instruments. */
function shippedFont(): Promise<FontFile> {
  shipped ??= fetch(soundFontUrl).then(async answer => {
    if (!answer.ok) throw new Error(`음원을 받지 못했습니다. (${answer.status})`)
    return { id: 'shipped', bytes: new Uint8Array(await answer.arrayBuffer()) }
  }).catch((error: unknown) => {
    shipped = null
    throw error
  })
  return shipped
}

/** The instrument from the workspace's SoundFont, or the page's own font where none is set. */
function requested({ bank, program }: Instrument): Promise<FontFile> {
  // The browser keeps the file, and asks once for each page whether it is still the same.
  return fetchWithTimeout(`/api/v1/music/instruments/${bank}/${program}`, { cache: 'no-cache' }, TIMEOUT, async answer => {
    if (answer.ok) return { id: `${bank}:${program}`, bytes: new Uint8Array(await answer.arrayBuffer()) }
    const { code, error } = (await answer.json()) as { readonly code?: string; readonly error?: string }
    if (code === NO_SOUNDFONT) return shippedFont()
    throw new Error(error ?? `악기를 받지 못했습니다. (${answer.status})`)
  })
}

/** Workspace instruments are shared by players in the same session generation. */
let heldEpoch = currentSessionEpoch()
const held = new Map<string, Promise<FontFile>>()

/** A caller that gives up stops waiting. The download goes on for the others. */
export function fontWith(instrument: Instrument, signal?: AbortSignal): Promise<FontFile> {
  const epoch = currentSessionEpoch()
  if (heldEpoch !== epoch) {
    held.clear()
    heldEpoch = epoch
  }
  const name = `${instrument.bank}:${instrument.program}`
  let file = held.get(name)
  if (file === undefined) {
    const pending = requested(instrument).then(font => {
      if (!isEpochCurrent(epoch)) {
        throw new DOMException('세션이 바뀌어 악기 음원 요청을 취소했습니다.', 'AbortError')
      }
      return font
    })
    held.set(name, pending)
    void pending.catch(() => {
      if (held.get(name) === pending) held.delete(name)
    })
    file = pending
  }
  if (signal === undefined) return file
  const shared = file
  return new Promise((resolve, reject) => {
    const abort = () => reject(new DOMException('악기 음원 요청을 취소했습니다.', 'AbortError'))
    if (signal.aborted) return abort()
    signal.addEventListener('abort', abort, { once: true })
    shared.then(resolve, reject).finally(() => signal.removeEventListener('abort', abort))
  })
}

/** Brings instruments before anything is played. One that does not come is asked for again
 * when it is played, and the player says then why it is missing. */
export function bringInstruments(instruments: readonly Instrument[]): void {
  for (const instrument of instruments) fontWith(instrument).catch(() => undefined)
}
