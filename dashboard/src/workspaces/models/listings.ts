/** Asks accounts which models they can call, for as long as the list to choose one from is open. */

import { useEffect, useRef, useState } from 'react'
import { listModels, type ListedAnswer } from './connect/listed-models'

export type Listing = { readonly kind: 'asking' } | ListedAnswer

/** What each account that was asked has said. */
export type Listings = ReadonlyMap<string, Listing>

export function useListings(): { readonly listings: Listings; readonly askForModels: (account: string) => void } {
  const [listings, setListings] = useState<Listings>(new Map())
  const open = useRef<AbortController | null>(null)
  useEffect(() => {
    const mine = new AbortController()
    open.current = mine
    return () => mine.abort()
  }, [])
  const put = (account: string, listing: Listing) => setListings((now) => new Map(now).set(account, listing))
  const askForModels = (account: string) => {
    const { signal } = open.current ?? {}
    if (!signal || listings.get(account)?.kind === 'asking') return
    put(account, { kind: 'asking' })
    void listModels(account, signal).then((answer) => { if (!signal.aborted) put(account, answer) })
  }
  return { listings, askForModels }
}
