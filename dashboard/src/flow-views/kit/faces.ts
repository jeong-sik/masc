/** Keepers' faces: as an element, and redrawn in a look's own hand. */

import { el } from './elements'
import { hashOf } from './seeds'
import { tailStart } from './words'

type Portrait = (keeper: string) => HTMLImageElement | null

/** Two letters of what tells a Keeper's name from the others. They stand where its picture will be. */
export function initialsOf(keeper: string): string {
  return keeper.slice(tailStart(keeper)).slice(0, 2) || keeper.slice(0, 2)
}

export interface Faces {
  /** An element of the class `face`, with its diameter in `--size` and a hue of the Keeper's own in `--hue`. */
  readonly make: (keeper: string, size: number) => HTMLElement
  /** Puts in the pictures that have come since. */
  readonly refresh: () => void
}

export function facesWith(portrait: Portrait): Faces {
  const waiting = new Set<{ readonly keeper: string; readonly face: WeakRef<HTMLElement> }>()
  const fill = (keeper: string, face: HTMLElement): boolean => {
    const picture = portrait(keeper)
    if (picture === null) return false
    const image = new Image()
    image.src = picture.src
    image.alt = ''
    image.draggable = false
    face.replaceChildren(image)
    return true
  }
  return {
    make(keeper, size) {
      const face = el('span', 'face', initialsOf(keeper))
      face.style.setProperty('--size', `${size}px`)
      face.style.setProperty('--hue', String(hashOf(keeper) % 360))
      if (!fill(keeper, face)) waiting.add({ keeper, face: new WeakRef(face) })
      return face
    },
    refresh() {
      for (const entry of waiting) {
        const face = entry.face.deref()
        if (face === undefined || fill(entry.keeper, face)) waiting.delete(entry)
      }
    },
  }
}
