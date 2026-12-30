/** What each account said while choosing a model from one revision of the settings. */

import { useLayoutEffect, useMemo, useRef, useState } from 'react'
import { listModels, type ListedAnswer } from './connect/listed-models'
import { say } from './words'

export type Listing = { readonly kind: 'asking' } | ListedAnswer
export type Listings = ReadonlyMap<string, Listing>

interface Selection { readonly revision: string | null; readonly fileChanged: AbortSignal }
interface Active {
  readonly selection: Selection
  readonly controller: AbortController
  readonly pending: Set<string>
}

const empty: Listings = new Map()

/** `fileChanged` tells a file that was restored (A → B → A) from one that stayed: a new selection needs its own replies. */
export function useListings(revision: string | null, fileChanged: AbortSignal): {
  readonly listings: Listings
  readonly askForModels: (account: string) => void
} {
  const selection = useMemo(() => ({ revision, fileChanged }), [revision, fileChanged])
  const [read, setRead] = useState<{ selection: Selection; listings: Listings } | null>(null)
  const open = useRef<Active | null>(null)
  useLayoutEffect(() => {
    const controller = new AbortController()
    open.current = { selection, controller, pending: new Set() }
    return () => {
      open.current = null
      controller.abort()
    }
  }, [selection])

  const askForModels = (account: string) => {
    const active = open.current
    if (active?.selection !== selection || active.pending.has(account)) return
    const put = (listing: Listing) => setRead((now) => ({
      selection, listings: new Map(now?.selection === selection ? now.listings : empty).set(account, listing),
    }))
    if (revision === null) {
      put({ kind: 'failed', message: say('설정을 새로 읽고 다시 선택하세요.', 'Refresh settings and choose again.') })
      return
    }
    active.pending.add(account)
    put({ kind: 'asking' })
    void listModels(account, revision, active.controller.signal).then((answer) => {
      active.pending.delete(account)
      if (open.current === active) put(answer)
    })
  }
  return { listings: read?.selection === selection ? read.listings : empty, askForModels }
}
