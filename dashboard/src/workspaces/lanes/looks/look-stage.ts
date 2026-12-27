/** Loads the chosen look, opens it on the stage and closes the one before it. */

import { useEffect, useRef, useState, type ComponentType, type RefObject } from 'react'
import type { LookEntry, LookId } from '../../../flow-views/catalogue'
import { NoGpu, type Drawing } from '../../../flow-views/look'
import type { AskCardProps } from './look-card-ask'
import { openStage, type StageProps } from '../../../flow-views/open-stage'

/**
 * Why no look is on the stage.
 * - `files`: they could not be read. After an install the server no longer has the files of the build this page runs.
 * - `gpu`: the browser gives no WebGL2 context, or took it away.
 * - `drawing`: the look threw.
 */
export type LookFailure = 'files' | 'gpu' | 'drawing'

export interface LaneLook extends LookEntry {
  readonly id: LookId
  readonly loadCards: () => Promise<string>
}

export interface WornLook {
  readonly drawing: RefObject<Drawing | null>
  /** The look on the stage. Null until the first one draws. */
  readonly worn: LaneLook | null
  /** The files of the chosen look could not be read, so the one before it goes on. */
  readonly kept: boolean
  /** It brings the Markdown renderer, so it arrives with a look and not with the list. */
  readonly AskCard: ComponentType<AskCardProps> | null
  readonly cardStyle: string | undefined
}

export function useWornLook(
  look: LaneLook,
  box: RefObject<HTMLElement | null>,
  stage: Omit<StageProps, 'signal' | 'onReady' | 'onFail'>,
  onFail: (why: LookFailure) => void,
): WornLook {
  const drawing = useRef<Drawing | null>(null)
  const ending = useRef<AbortController | null>(null)
  const [active, setActive] = useState<Pick<WornLook, 'worn' | 'AskCard' | 'cardStyle'>>({
    worn: null, AskCard: null, cardStyle: undefined,
  })
  const [missing, setMissing] = useState<LookEntry | null>(null)
  const latest = useRef({ stage, onFail })
  latest.current = { stage, onFail }

  useEffect(() => {
    const mine = new AbortController()
    const open = async () => {
      // Everything a look can need is here before it draws: a file asked for days later may be gone by then.
      const [module, asks, style] = await Promise.all([look.load(), import('./look-card-ask'), look.loadCards()])
      if (mine.signal.aborted || box.current === null) return
      const made = await openStage(box.current, module, {
        ...latest.current.stage,
        signal: mine.signal,
        onReady: () => {
          ending.current?.abort()
          ending.current = mine
          drawing.current = null
          // The pointer was on a thing of the look that ended.
          latest.current.stage.hand.point(null)
          setActive({ worn: look, AskCard: asks.AskCard, cardStyle: style })
          setMissing(null)
        },
        onFail: (error) => {
          if (mine.signal.aborted) return
          console.error(error)
          latest.current.onFail(error instanceof NoGpu ? 'gpu' : 'drawing')
        },
      })
      if (ending.current === mine) drawing.current = made
    }
    open().catch((error: unknown) => {
      if (mine.signal.aborted) return
      console.error(error)
      if (ending.current === null) latest.current.onFail('files')
      else setMissing(look)
    })
    return () => { if (ending.current !== mine) mine.abort() }
  }, [look, box])
  useEffect(() => () => ending.current?.abort(), [])

  return { drawing, kept: missing === look, ...active }
}
