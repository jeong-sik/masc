/** What each account said while choosing a model from one revision of the settings. */

import { useLayoutEffect, useMemo, useRef, useState } from 'react'
import { listModels, type ListedAnswer } from './connect/listed-models'
import { say } from './words'

export type Listing = { readonly kind: 'asking' } | ListedAnswer
export type Listings = ReadonlyMap<string, Listing>

interface Selection { readonly revision: string | null; readonly changed: AbortController }
interface Active {
  readonly selection: Selection
  readonly controller: AbortController
  readonly pending: Set<string>
}

const empty: Listings = new Map()

export function useListings(revision: string | null): {
  readonly listings: Listings
  readonly changed: AbortSignal
  readonly askForModels: (account: string) => void
} {
  // A queued save can outlive this picker. Invalidate its selection on an
  // observed change of file, including A → B → A, independently of closing.
  const selection = useMemo(() => ({ revision, changed: new AbortController() }), [revision])
  const previous = useRef<Selection | null>(null)
  const [read, setRead] = useState<{ selection: Selection; listings: Listings } | null>(null)
  const open = useRef<Active | null>(null)
  useLayoutEffect(() => {
    if (previous.current !== selection) previous.current?.changed.abort()
    previous.current = selection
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
  return { listings: read?.selection === selection ? read.listings : empty, changed: selection.changed.signal, askForModels }
}
