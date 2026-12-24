import { useCallback, useRef } from 'react'
import { useEagerState } from '../../lib/eager-state'
import type { EntryUpdate } from './chat-assistant-stream'
import type { ChatTranscriptEntry } from './types'

type Entries = readonly ChatTranscriptEntry[]
type EntriesChange = (entries: Entries) => Entries

const NO_ENTRIES: Entries = []

interface OwnedEntries {
  readonly keeperName: string
  readonly entries: Entries
}

/** The rows of the conversation on screen. Every change names the Keeper it is for. */
export interface ChatMessages {
  readonly entries: Entries
  /** The rows held still belong to the Keeper shown before. */
  readonly isSwitching: boolean
  /** The rows as last drawn, or none when they belong to another Keeper. */
  readonly drawn: (keeperName: string) => Entries
  /** Changes the rows of this Keeper and leaves another Keeper's alone.
   *  Returning the same list changes nothing. */
  readonly edit: (keeperName: string, change: EntriesChange) => void
  /** Changes the rows of this Keeper, starting from none when another's are held. */
  readonly write: (keeperName: string, change: EntriesChange) => void
  readonly updateEntry: (entryId: string, update: EntryUpdate) => void
}

export function useChatMessages(keeperName: string): ChatMessages {
  // A stream marks its own record (entryCreated, terminal) inside the changes it
  // makes here and reads the marks right after, so each change runs when it is made.
  const [state, setState] = useEagerState<OwnedEntries>(() => ({ keeperName, entries: NO_ENTRIES }))
  const drawnRef = useRef(state)
  drawnRef.current = state
  const isSwitching = state.keeperName !== keeperName

  const drawn = useCallback((owner: string) =>
    drawnRef.current.keeperName === owner ? drawnRef.current.entries : NO_ENTRIES, [])

  const edit = useCallback((owner: string, change: EntriesChange) => {
    setState((prev) => {
      if (prev.keeperName !== owner) return prev
      const entries = change(prev.entries)
      return entries === prev.entries ? prev : { keeperName: owner, entries }
    })
  }, [setState])

  const write = useCallback((owner: string, change: EntriesChange) => {
    setState((prev) => ({ keeperName: owner, entries: change(prev.keeperName === owner ? prev.entries : NO_ENTRIES) }))
  }, [setState])

  const updateEntry = useCallback((entryId: string, update: EntryUpdate) => {
    edit(keeperName, (entries) => {
      const index = entries.findIndex((entry) => entry.id === entryId)
      if (index < 0) return entries
      const current = entries[index]!
      const next = update(current)
      if (next === current) return entries
      const changed = entries.slice()
      changed[index] = next
      return changed
    })
  }, [keeperName, edit])

  return { entries: isSwitching ? NO_ENTRIES : state.entries, isSwitching, drawn, edit, write, updateEntry }
}
