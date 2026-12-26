/** The Keepers' portraits as pictures a look can draw, read when one is first asked for and a few at a time. */

import { signal } from '@preact/signals-react'
import { keeperPortraitUrl } from '../../../components/keeper-badge'
import { subscribeObserverReconnect } from '../../../core/observer'
import { loadAuthenticatedPortrait } from '../../../lib/portrait-cache'
import type { Faces } from '../../../flow-views/open-stage'

const FACE_PX = 160
/** The server draws a portrait it does not hold, and it holds only some of them. */
const AT_ONCE = 4

async function readFace(keeper: string, ended: AbortSignal): Promise<HTMLImageElement | null> {
  const src = await loadAuthenticatedPortrait(keeperPortraitUrl(keeper, FACE_PX), globalThis.fetch, ended)
  if (src === null) return null
  return new Promise((resolve) => {
    const image = new Image()
    image.onload = () => resolve(image)
    image.onerror = () => resolve(null)
    image.src = src
  })
}

export function createFaces(ended: AbortSignal): Faces {
  const loaded = signal<ReadonlyMap<string, HTMLImageElement>>(new Map())
  const asked = new Set<string>()
  const waiting: string[] = []
  let reading = 0

  const readNext = () => {
    while (reading < AT_ONCE && !ended.aborted) {
      const keeper = waiting.shift()
      if (keeper === undefined) return
      reading += 1
      void readFace(keeper, ended).then((image) => {
        reading -= 1
        if (ended.aborted) return
        if (image !== null) loaded.value = new Map(loaded.peek()).set(keeper, image)
        readNext()
      })
    }
  }
  // A look asks again at each drawing, so a face that could not be read is not read again before the server is back.
  const stop = subscribeObserverReconnect(() => {
    for (const keeper of asked) if (!loaded.peek().has(keeper) && !waiting.includes(keeper)) asked.delete(keeper)
  })
  ended.addEventListener('abort', stop, { once: true })

  return {
    loaded,
    want: (keeper) => {
      if (asked.has(keeper) || ended.aborted) return
      asked.add(keeper)
      waiting.push(keeper)
      readNext()
    },
  }
}
