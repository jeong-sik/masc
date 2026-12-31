import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { loadChatBlockPrefs, saveChatBlockPrefs, type ChatBlockPrefs } from './chat-blocks'
import { executionKey } from './chat-tool-reading'
import type { ChatScope } from './keeper-chat-scope'
import { copyTextToClipboard } from './tool-result-state'

const COPIED_MARK_MS = 1500

type OpenByKey = Readonly<Record<string, boolean>>

/** How the reader set one input or result section of a tool card. */
interface ToolSectionView {
  readonly folded?: boolean
  readonly fullHeight?: boolean
  readonly tree?: boolean
  readonly rawSource?: boolean
}

/** Which kinds of block the chat shows, and what the reader opened, folded or copied in them. */
export interface TranscriptExpansion {
  readonly prefs: ChatBlockPrefs
  readonly currentPrefs: () => ChatBlockPrefs
  /** Saves the choice. A new tools or thinking mode forgets the cards opened under the old one. */
  readonly updatePrefs: (update: (cur: ChatBlockPrefs) => ChatBlockPrefs) => void

  readonly cards: OpenByKey
  readonly currentCards: () => OpenByKey
  /** `executionId` keeps the choice when the card's own key changes. */
  readonly setCard: (cardKey: string, open: boolean, executionId?: string) => void
  /** Opens a group for the reader, until the reader closes it. */
  readonly openGroup: (groupKey: string) => void
  readonly isGroupAutoOpen: (groupKey: string) => boolean
  readonly thinking: OpenByKey
  readonly setThinking: (key: string, open: boolean) => void
  /** Hoisted open/closed state for memory recall, autonomous turn, and delegation disclosures. */
  readonly details: OpenByKey
  readonly setDetail: (key: string, open: boolean) => void
  readonly pruneDetails: (update: (prev: OpenByKey) => OpenByKey) => void

  readonly sections: Readonly<Record<string, ToolSectionView>>
  readonly setSection: (sectionKey: string, change: ToolSectionView) => void
  readonly copiedSection: string | null
  readonly copySection: (sectionKey: string, text: string) => Promise<void>

  /** Notes how a `<details>` is drawn, for `toggledTo`. */
  readonly noteDrawn: (key: string, open: boolean) => void
  /** The state the reader toggled a `<details>` to. `null` when the event only
   *  reports the `open` that was drawn: browsers send one for that too, and
   *  taking it for a choice would load every card at once when the mode changes. */
  readonly toggledTo: (key: string, event: SyntheticEvent<HTMLDetailsElement>) => boolean | null

  readonly reset: () => void
}

export function useTranscriptExpansion({ isMounted }: ChatScope): TranscriptExpansion {
  const [prefs, setPrefs] = useState<ChatBlockPrefs>(() => loadChatBlockPrefs())
  const [cards, setCards] = useState<OpenByKey>({})
  const [thinking, setThinkingKeys] = useState<OpenByKey>({})
  const [details, setDetailKeys] = useState<OpenByKey>({})
  const [sections, setSections] = useState<Readonly<Record<string, ToolSectionView>>>({})
  const [copiedSection, setCopiedSection] = useState<string | null>(null)
  const prefsRef = useRef(prefs)
  prefsRef.current = prefs
  const cardsRef = useRef(cards)
  cardsRef.current = cards
  const autoOpenGroups = useRef<Set<string>>(new Set())
  const drawnOpen = useRef<Map<string, boolean>>(new Map())
  const copyTimer = useRef<ReturnType<typeof setTimeout> | null>(null)

  const clearCopyTimer = useCallback(() => {
    if (copyTimer.current) clearTimeout(copyTimer.current)
    copyTimer.current = null
  }, [])
  useEffect(() => clearCopyTimer, [clearCopyTimer])

  const forgetCards = useCallback(() => {
    autoOpenGroups.current.clear()
    drawnOpen.current.clear()
    cardsRef.current = {}
    setCards({})
  }, [])

  const updatePrefs = useCallback((update: (cur: ChatBlockPrefs) => ChatBlockPrefs) => {
    const cur = prefsRef.current
    const next = update(cur)
    prefsRef.current = next
    saveChatBlockPrefs(next)
    setPrefs(next)
    if (next.tools !== cur.tools) forgetCards()
    if (next.thinking !== cur.thinking) setThinkingKeys({})
  }, [forgetCards])

  const setCard = useCallback((cardKey: string, open: boolean, executionId?: string) => {
    const execution = executionId?.trim() || ''
    const execKey = execution ? executionKey(execution) : ''
    const withChoice = (prev: OpenByKey): OpenByKey => {
      if (prev[cardKey] === open && (!execKey || prev[execKey] === open)) return prev
      return execKey ? { ...prev, [cardKey]: open, [execKey]: open } : { ...prev, [cardKey]: open }
    }
    // The stream reads the choice back before React draws it.
    cardsRef.current = withChoice(cardsRef.current)
    setCards((prev) => {
      const next = withChoice(prev)
      if (next !== prev) cardsRef.current = next
      return next
    })
  }, [])

  const setThinking = useCallback((key: string, open: boolean) => {
    setThinkingKeys((prev) => (prev[key] === open ? prev : { ...prev, [key]: open }))
  }, [])

  const setDetail = useCallback((key: string, open: boolean) => {
    setDetailKeys((prev) => (prev[key] === open ? prev : { ...prev, [key]: open }))
  }, [])

  const pruneDetails = useCallback((update: (prev: OpenByKey) => OpenByKey) => {
    setDetailKeys(update)
  }, [])

  const setSection = useCallback((sectionKey: string, change: ToolSectionView) => {
    setSections((prev) => ({ ...prev, [sectionKey]: { ...prev[sectionKey], ...change } }))
  }, [])

  const copySection = useCallback(async (sectionKey: string, text: string) => {
    const ok = await copyTextToClipboard(text)
    if (!ok || !isMounted()) return
    setCopiedSection(sectionKey)
    clearCopyTimer()
    copyTimer.current = setTimeout(() => {
      copyTimer.current = null
      if (isMounted()) setCopiedSection(null)
    }, COPIED_MARK_MS)
  }, [isMounted, clearCopyTimer])

  const reset = useCallback(() => {
    forgetCards()
    setThinkingKeys({})
    setDetailKeys({})
    setSections({})
    setCopiedSection(null)
    clearCopyTimer()
  }, [forgetCards, clearCopyTimer])

  return {
    prefs,
    currentPrefs: useCallback(() => prefsRef.current, []),
    updatePrefs,
    cards,
    currentCards: useCallback(() => cardsRef.current, []),
    setCard,
    openGroup: useCallback((groupKey: string) => {
      autoOpenGroups.current.add(groupKey)
    }, []),
    isGroupAutoOpen: useCallback((groupKey: string) => autoOpenGroups.current.has(groupKey), []),
    thinking,
    setThinking,
    details,
    setDetail,
    pruneDetails,
    sections,
    setSection,
    copiedSection,
    copySection,
    noteDrawn: useCallback((key: string, open: boolean) => {
      drawnOpen.current.set(key, open)
    }, []),
    toggledTo: useCallback((key: string, event: SyntheticEvent<HTMLDetailsElement>) => {
      const { open } = event.currentTarget
      if (open === drawnOpen.current.get(key)) return null
      drawnOpen.current.set(key, open)
      return open
    }, []),
    reset,
  }
}
