import { useEffect, useRef, useState } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { readDiscordOperator, type DiscordReplyAuthority } from './discord-reply'
import type { ChatTranscriptEntry } from './types'

/** Answering a Discord message from its transcript row, as the Keeper's account. */
export interface DiscordReply {
  /** Who the answer goes out as; `null` while this account cannot answer. */
  readonly authority: DiscordReplyAuthority | null
  readonly openEntryId: string | null
  readonly toggle: (entryId: string, trigger: HTMLButtonElement) => void
  /** Closes the panel and gives the focus back to the button that opened it. */
  readonly close: () => void
}

export function useDiscordReply(epoch: number, canReply: boolean, entries: readonly ChatTranscriptEntry[]): DiscordReply {
  const [openEntryId, setOpenEntryId] = useState<string | null>(null)
  const trigger = useRef<HTMLButtonElement | null>(null)
  const [read, setRead] = useState<(DiscordReplyAuthority & { readonly epoch: number }) | null>(null)
  const hasSource = entries.some((entry) => entry.discordReplyOrigin)
  useEffect(() => {
    if (!canReply || !hasSource) return
    let live = true
    void readDiscordOperator().then((authority) => {
      if (authority && live && isEpochCurrent(epoch)) setRead({ ...authority, epoch })
    })
    return () => {
      live = false
    }
  }, [epoch, canReply, hasSource])

  return {
    authority: canReply && read?.epoch === epoch ? read : null,
    openEntryId,
    toggle: (entryId, button) => {
      trigger.current = button
      setOpenEntryId((id) => (id === entryId ? null : entryId))
    },
    close: () => {
      setOpenEntryId(null)
      trigger.current?.focus()
    },
  }
}
