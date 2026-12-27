// Where the instruments of the music player come from.
import soundFontUrl from '@coderline/alphatab/soundfont/sonivox.sf2?url'
import { fetchWithTimeout } from '../../api/core'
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
export function fontWith({ bank, program }: Instrument, signal?: AbortSignal): Promise<FontFile> {
  // The browser keeps the file, and asks each time whether it is still the same.
  return fetchWithTimeout(`/api/v1/music/instruments/${bank}/${program}`, { cache: 'no-cache', signal }, TIMEOUT, async answer => {
    if (answer.ok) return { id: `${bank}:${program}`, bytes: new Uint8Array(await answer.arrayBuffer()) }
    const { code, error } = (await answer.json()) as { readonly code?: string; readonly error?: string }
    // Do not start a fallback after cancellation. A download already shared
    // with live playback belongs to the page, not an individual export.
    if (signal?.aborted) throw new DOMException('악기 음원 요청을 취소했습니다.', 'AbortError')
    if (code === NO_SOUNDFONT) return shippedFont()
    throw new Error(error ?? `악기를 받지 못했습니다. (${answer.status})`)
  })
}
