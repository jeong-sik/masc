import { useSignal, type Signal } from '@preact/signals-react'
import { createContext, useContext, useLayoutEffect, type ReactNode } from 'react'
import { html } from './html'
import type { PictureId } from './picture-names'
import { pictureChoice } from './user-prefs'

type Display = { readonly id: PictureId }
const OnScreen = createContext<Signal<Display | null> | null>(null)

/** The workspace and the shell beside it share one displayed picture.
 * A route can be loading while the previous workspace is still visible. */
export function WorkspacePictureScope({ children }: { children: ReactNode }) {
  const current = useSignal<Display | null>(null)
  return html`<${OnScreen.Provider} value=${current}>${children}<//>`
}

/** Publish only a mounted drawing. Suspense cleans up the layout effect
 * when it hides the drawing, including when its component stays mounted. */
export function useDisplayedPicture(id: PictureId | null) {
  const current = useContext(OnScreen)
  useLayoutEffect(() => {
    if (!current || !id) return
    const display = { id }
    current.value = display
    return () => { if (current.peek() === display) current.value = null }
  }, [current, id])
}

export function useShellArtwork() {
  const current = useContext(OnScreen)
  return pictureChoice(current?.value?.id).artwork
}
