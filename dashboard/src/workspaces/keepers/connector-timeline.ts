import {
  useCallback, useDeferredValue, useEffect, useId, useLayoutEffect, useMemo, useRef, useState,
  type ChangeEvent, type KeyboardEvent as ReactKeyboardEvent, type ReactNode,
} from 'react'
import {
  BellRing, ChartColumn, Columns3, PanelRightOpen, PanelTopClose, PanelTopOpen, ListChecks, ArrowDownLeft, ArrowUpRight, ArrowDownWideNarrow, Cable, Check, ChevronDown, Clock3, FileCode2, Layers3, List, ListFilter, MessageCircleQuestion, MessagesSquare, PanelsTopLeft, Search, Users, Webhook, Wrench, X,
} from 'lucide-react'
import { html } from '../../lib/html'
import { NAV_ACCESS_COPY, resolveCopy } from '../../lib/copy'
import { isDismissEscape } from '../../lib/keyboard'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { turnNumber } from '../../lib/turn-ref'
import type { ConnectorTimelineTarget } from '../../routes/paths'
import { changeRecovery, serviceKey, type ConnectorChanges } from './connector-change-feed'
import { ChangeManager } from './connector-change-panel'
import { flows, outcomes } from './connector-timeline-labels'
import { ServiceMark, TimelineEvent } from './connector-timeline-event'
import {
  approvalRuns, expansionKeys, itemForRow, leadingRow, repeatedCalls, streamItemId, streamItems,
  type StreamGroup, type StreamItem,
} from './connector-timeline-turns'
import type { ListReach } from './connector-stretch-read'
import { canCount, canShow, channelsOnly, countMatches, gapsFor, receiptOutcomes, stretchRead, type Gap, type ReceiptCount, type Unread } from './connector-timeline-unread'
import { isKept, lineAnchor, lineFor, stretchEnd, stretchItems, timelineLines, windowColumns, type TimelineLine, type TimeWindow } from './connector-timeline-windows'
import { ConversationCard } from './connector-conversation-card'
import { ActivityGroupRow, TurnRow, WindowHead, WindowRow } from './connector-timeline-turn'
import { SelectionContext, useTimelineSelection } from './connector-timeline-selection'
import { QuestionBar, TimelineQuestions } from './connector-timeline-questions'
import { OutputLine, OutputPanel } from './connector-timeline-reader'
import { ActivitySummaryPanel, periodLabel, type SummaryRange } from './activity-summary'
import type { FailureRange, TimelinePeriod } from './connector-call-window'
import { TimelineColumns, type ColumnMode, type TimeScale, type TimelineAccounts } from './connector-timeline-columns'
import { decisionConnections, decisionStates } from './connector-decision-model'
import { DecisionCoverage } from './connector-decision-coverage'
import type { DecisionControls } from './connector-decision-read'
import type { ChannelSelection } from './connector-activity-read'
import { channels, isChannel, isTenantChannel, providerAliases, providers, type SlackMentionCheck, type WebhookVisibility } from './external-activity'
import { SlackMentionChecks } from './connector-slack-mention-checks'
import { recentRange, rememberedScope, windowMinutes, type AskVisibility, type PatchVisibility, type RawToolVisibility, type TimelinePreferences } from './connector-timeline-preferences'
import { isChannelReceipt, onEventClock, receiptRow, rowKeeper, timelineOptions, toolServiceLabel, type TimelineCall, type TimelineOutcome, type TimelineRow, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { activityScope, connectionAccountScope, scopeGroups, webhookScope, type ActivityScope } from './connector-timeline-scope'
import { displayZone, HourPicker, HourSummary, hourLabel, scopeIndex, scopeName, ScopePicker } from './connector-timeline-facets'
import { useDeliverySummaries } from './connector-webhook-receipt'
import './connector-timeline.css'
import './connector-timeline-results.css'
import './connector-timeline-message.css'
import './connector-timeline-phone.css'
import './connector-timeline-ux.css'

function stickyControlsHeight(controls: HTMLElement | null): number {
  return controls && getComputedStyle(controls).position === 'sticky'
    ? Math.ceil(controls.getBoundingClientRect().height)
    : 0
}

function isInteractiveControl(target: EventTarget | null): boolean {
  return target instanceof Element
    && Boolean(target.closest('audio, video, button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"], [role="slider"]'))
}

const flowIcons = {
  in: ArrowDownLeft, out: ArrowUpRight, tool: Wrench, patch: Cable, decision: ListChecks, change: BellRing,
}
const choicesByFlow = (Object.keys(flows) as (keyof typeof flows)[])
  .map(id => ({ id, label: flows[id], Icon: flowIcons[id] }))

const dateLabel = new Intl.DateTimeFormat('ko-KR', { year: 'numeric', month: 'long', day: 'numeric', weekday: 'long' })
const momentLabel = new Intl.DateTimeFormat('ko-KR', { month: 'long', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
type RenderResult = (row: TimelineCall) => ReactNode
interface TimelineProps {
  readonly personal?: boolean
  readonly summaries?: boolean
  readonly accounts?: TimelineAccounts
  readonly changes?: ConnectorChanges
  readonly decisions?: DecisionControls
  readonly scopeSwitch?: ReactNode
  readonly target?: ConnectorTimelineTarget
  readonly preferences?: TimelinePreferences
  readonly directWebhook?: boolean
  readonly sources: readonly TimelineSource[]
  readonly rows: readonly TimelineRow[]
  /** What the rows leave out. The folded list marks and counts it. */
  readonly unread?: Unread
  /** Hears how far back the folded list goes, and nothing once it is unfolded. */
  readonly onReach?: (reach: ListReach | undefined) => void
  readonly renderResult: RenderResult
  readonly busy?: boolean
  readonly incomplete?: boolean
  readonly moreReceipts?: boolean
  readonly sourcesReady?: boolean
  readonly notice?: ReactNode
  readonly slackMentionChecks?: readonly SlackMentionCheck[]
  readonly refreshReceipts?: () => void
  readonly actions?: ReactNode
  readonly onResetTarget?: () => void
  readonly onKeeper?: (name: string) => void
  readonly onService?: (row: TimelineCall) => void
  readonly onSelection?: (filters: TimelineFilters, selection: ChannelSelection) => void
  readonly onFilter?: (rows: readonly TimelineCall[]) => void
}

function toggle(items: readonly string[] = [], id: string) {
  return items.includes(id) ? items.filter(item => item !== id) : [...items, id]
}

type Panel = 'keepers' | 'services' | 'scopes' | 'date'
const empty: TimelineFilters = {}

function periodTitle(period: TimelinePeriod) {
  switch (period.kind) {
    case 'failure-turn': return `실패가 있었던 턴 #${turnNumber(period.turnRef)}`
    case 'failures': return '커넥터 실패 · ' + periodLabel(period)
    case 'turn': return '이 턴 ' + periodLabel(period)
    case undefined: return periodLabel(period)
  }
}

function hasFilters(filters: TimelineFilters) {
  return !!(filters.query || filters.oldest || filters.tool || filters.flow || filters.messagesOnly || filters.keepers?.length
    || filters.services?.length || filters.scopes?.length || filters.from || filters.to
    || filters.hour !== undefined || filters.outcome || filters.period)
}

// Keep a link's exact selection visible while its first matching page is
// loading, and when it has no matches in the current history window.
function timelineEntry(target?: ConnectorTimelineTarget): { filters: TimelineFilters; scope?: ActivityScope } {
  switch (target?.kind) {
    case 'service': return { filters: { services: [target.service], keepers: target.keeper ? [target.keeper] : [] } }
    case 'tools': return { filters: { flow: 'tool', keepers: [target.keeper] } }
    case 'turn': return { filters: { flow: 'tool', keepers: [target.keeper], period: target } }
    case 'task':
    case 'patch':
    case 'webhook': {
      const scope = target.kind === 'webhook' ? webhookScope(target.installation, target.binding) : activityScope(target.kind, target.id)
      return { scope, filters: { scopes: [scope.key] } }
    }
    default: return { filters: empty }
  }
}

const askChoices = { unwithdrawn: 'AskUser 철회만 숨김', hidden: 'AskUser 숨김' } satisfies Record<Exclude<AskVisibility, 'all'>, string>
const batch = 40
const noCounts: readonly ReceiptCount[] = []
const noGaps: readonly Gap[] = []

/** When a local day begins, in Unix seconds. */
const dayStart = (day: string, add = 0) => {
  const [year, month, date] = day.split('-').map(Number)
  return new Date(year!, month! - 1, date! + add).getTime() / 1000
}

function revealCursor(container: HTMLElement | null) {
  container?.querySelector<HTMLElement>('[data-kbd-cursor="true"]')
    ?.scrollIntoView?.({ block: 'nearest' })
}

const groupOpen = (open: ReadonlySet<string>, group: StreamGroup | TimeWindow) =>
  open.size > 0 && expansionKeys(group).some(key => open.has(key))

const leadingOf = ({ item }: TimelineLine) => item.kind === 'window' ? item : leadingRow(item)

function useExpandedRows() {
  const [openRows, setOpenRows] = useState<ReadonlySet<string>>(() => new Set())
  const toggleRow = (id: string) => setOpenRows(prev => {
    const next = new Set(prev)
    if (next.has(id)) next.delete(id)
    else next.add(id)
    return next
  })
  return [openRows, toggleRow, setOpenRows] as const
}

export function ConnectorTimeline(props: TimelineProps) {
  // Each link supplies its own filters and starts a fresh view.
  const [compact, changeMode] = useState(() => props.preferences?.view.compact ?? false)
  const setCompact = (next: boolean) => {
    changeMode(next)
    props.preferences?.update({ compact: next })
  }
  return html`<${TimelineView} key=${JSON.stringify(props.target)} ...${props}
    compact=${compact} setCompact=${setCompact} />`
}

interface TimelineViewProps extends TimelineProps {
  readonly compact: boolean
  readonly setCompact: (compact: boolean) => void
}

function TimelineView({ target, sources, rows: initialRows, unread, onReach, renderResult, notice, slackMentionChecks, busy, incomplete, moreReceipts, sourcesReady,
  actions, refreshReceipts, onKeeper, onService, onSelection, onFilter, onResetTarget, compact, setCompact,
  preferences, directWebhook, personal, summaries, decisions, changes, scopeSwitch, accounts }: TimelineViewProps) {
  const [mode, setMode] = useState<ColumnMode | 'stream'>(() => {
    const saved = preferences?.view.columns
    return saved === 'runtime' && personal ? 'keeper' : saved ?? 'stream'
  })
  const [managerOpen, setManagerOpen] = useState(false)
  const linked = target?.kind === 'receipt'
  const [scale, setScale] = useState<TimeScale>(() => preferences?.view.scale ?? 'minute')
  const [minutes, setMinutes] = useState(() => preferences?.view.window)
  const [timeBasis, setTimeBasis] = useState(() => preferences?.view.clock ?? 'received')
  const { latest, remember } = useDeliverySummaries()
  const loaded = useMemo(() => initialRows.map(row => {
    if (row.flow !== 'in' || row.receipt.kind !== 'webhook_in') return row
    const next = latest(row.receipt)
    return next === row.receipt ? row : receiptRow(next)
  }), [initialRows, latest])
  const hasEventTimes = loaded.some(r => r.flow === 'in' && r.receipt.kind === 'webhook_in'
    && r.receipt.delivery?.cloudEvent?.occurredAt != null)
  const received = useMemo(() => timeBasis === 'occurred' ? loaded.map(onEventClock) : loaded, [loaded, timeBasis])
  const [entry] = useState(() => timelineEntry(target))
  const [filters, setFilters] = useState<TimelineFilters>(() => {
    if (target) return entry.filters
    // Returning from a link remounts this view without reading storage again.
    const saved = preferences?.view.filters ?? empty
    return saved.recentDays ? { ...saved, ...recentRange(saved.recentDays) } : saved
  })
  const failureSearch = filters.period?.kind === 'failures' || filters.period?.kind === 'failure-turn'
    ? filters.period : undefined
  const [beforeFailures, setBeforeFailures] = useState<TimelineFilters>(empty)
  // A patch, tools or turn link shows its own records whatever the saved choice.
  const directPatch = target?.kind === 'patch'
  const directTools = target?.kind === 'tools' || target?.kind === 'turn' || !!failureSearch
  const hidePatches = preferences?.view.patches === 'hidden' && !directPatch
  const hideRawTools = !summaries && preferences?.view.rawTools === 'hidden' && !directTools
  // A Task link shows its questions, and choosing what waits shows what waits.
  const directAsks = target?.kind === 'task'
  const askView: AskVisibility = directAsks || filters.outcome === 'waiting' ? 'all' : preferences?.view.asks ?? 'all'
  const { rows, hidden, hiddenRawTools, hiddenAsks } = useMemo(() => {
    if (!hidePatches && !hideRawTools && askView === 'all') return { rows: received, hidden: [], hiddenRawTools: [], hiddenAsks: [] }
    const visible: TimelineRow[] = []
    const hiddenPatchRows: TimelineRow[] = []
    const hiddenRawRows: TimelineRow[] = []
    const hiddenAskRows: TimelineRow[] = []
    for (const row of received) {
      if (hidePatches && row.flow === 'patch') hiddenPatchRows.push(row)
      else if (hideRawTools && row.flow === 'tool' && !row.operationKey) hiddenRawRows.push(row)
      else if (row.flow === 'decision' && row.source === 'asks'
        && (askView === 'hidden' || (askView === 'unwithdrawn' && row.outcome === 'withdrawn'))) hiddenAskRows.push(row)
      else visible.push(row)
    }
    return { rows: visible, hidden: hiddenPatchRows, hiddenRawTools: hiddenRawRows, hiddenAsks: hiddenAskRows }
  }, [received, hidePatches, hideRawTools, askView])
  // Compact 1-line header is the default on both desktop and phone unless a
  // link, an active filter without explicit preference, or the user opened the
  // full multi-facet bar. Explicit user toggles persist in preferences.
  const [focused, setFocusedState] = useState(() => {
    // The message switch stays visible even with the other filters folded.
    if (target || hasFilters({ ...filters, messagesOnly: undefined })) return false
    if (preferences?.view.focused !== undefined) return preferences.view.focused
    return true
  })
  const setFocused = (next: boolean) => {
    setFocusedState(next)
    preferences?.update({ focused: next })
  }
  const [panel, setPanel] = useState<Panel | null>(null)
  const [needle, setNeedle] = useState('')
  const [limit, setLimit] = useState(batch)
  const [cursorRow, setCursorRow] = useState<string | null>(null)
  // The panel follows a receipt even if an arriving message changes its
  // group or rank. Closing the reader leaves the list available on phones.
  const [reader, setReader] = useState<{ id: string | null } | null>(null)
  const [citation, setCitation] = useState<{ rowId: string } | null>(null)
  const origin = citation?.rowId ?? null
  const focusedCitation = useRef<typeof citation>(null)
  const returnScroll = useRef<{ top: number; left: number; columnTop: number } | null>(null)
  const [expanded, toggleRow, setExpanded] = useExpandedRows()
  const [openReceipts, toggleReceipt, setOpenReceipts] = useExpandedRows()
  const toggleGroup = (group: StreamGroup | TimeWindow) => {
    const reading = origin !== null && group.rows.some(row => row.id === origin)
    if (reading) setCitation(null)
    // Closing a stretch also closes the receipts read in it.
    const receipts = group.kind === 'window' ? group.rows.filter(row => openReceipts.has(row.id)) : []
    if (receipts.length) setOpenReceipts(prev => {
      const next = new Set(prev)
      for (const row of receipts) next.delete(row.id)
      return next
    })
    setExpanded(prev => {
      const next = new Set(prev)
      if (!reading && !receipts.length && !groupOpen(prev, group)) return next.add(group.id)
      for (const key of expansionKeys(group)) next.delete(key)
      return next
    })
  }
  const rowOpen = (row: TimelineRow) => row.id === origin || (row.flow === 'in' ? openReceipts : expanded).has(row.id)
  const toggleDetail = (row: TimelineRow) => {
    if (row.id === origin) {
      setCitation(null)
      if (!(row.flow === 'in' ? openReceipts : expanded).has(row.id)) return
    }
    if (row.flow === 'in') toggleReceipt(row.id)
    else toggleRow(row.id)
  }
  const [beforeWaiting, setBeforeWaiting] = useState<TimelineFilters | null>(null)
  const [summaryOpen, setSummaryOpen] = useState(false)
  const summaryKeepers = useMemo(() => sources.map(source => source.name), [sources])
  const waiting = useMemo(() => received.filter(row => row.outcome === 'waiting').length, [received])
  const bar = useRef<HTMLDivElement>(null)
  const returnTo = useRef<HTMLButtonElement | null>(null)
  const panelId = useId()
  const rail = useRef<HTMLElement>(null)
  const optionsId = useId()
  const [moreFilters, setMoreFilters] = useState(false)
  const next = useRef<HTMLButtonElement>(null)
  const close = () => { setPanel(null); setNeedle('') }
  const start = useRef<HTMLDivElement>(null)
  const pendingScroll = useRef(linked)
  const returnToStart = () => {
    setCitation(null)
    returnScroll.current = null
    pendingScroll.current = true
    setLimit(batch)
    setCursorRow(null)
  }
  useLayoutEffect(() => {
    // Keep the picker still during multi-select. Move the list once it
    // closes, including when closed with Escape or an outside click.
    if (panel || !pendingScroll.current) return
    pendingScroll.current = false
    const node = start.current
    const pane = node?.closest('.ct-pane')
    if (pane) pane.scrollTop = 0
    else if (node && node.getBoundingClientRect().top < 0) node.scrollIntoView?.({ block: 'start' })
  }, [filters, panel, timeBasis, preferences?.view.webhooks, preferences?.view.patches, preferences?.view.rawTools, preferences?.view.asks])
  const patch = (values: TimelineFilters, { stayOnLink = false } = {}) => {
    setBeforeWaiting(null)
    const updated = {
      ...filters,
      ...('flow' in values && values.flow !== 'decision' && filters.outcome && Object.hasOwn(decisionStates, filters.outcome)
        ? { outcome: undefined } : {}),
      ...(values.services || 'flow' in values ? { tool: undefined } : {}),
      ...('from' in values || 'to' in values ? { recentDays: undefined } : {}),
      // A day or hour pick replaces a summary period: together they could hide every row.
      ...('from' in values || 'to' in values || 'hour' in values ? { period: undefined } : {}),
      ...(filters.period?.kind && ('keepers' in values || 'flow' in values) ? { period: undefined } : {}),
      ...(failureSearch?.kind === 'failures' && 'outcome' in values ? { period: undefined } : {}),
      ...values,
    }
    // Removing the last chip returns to the saved view. Revealing hidden
    // patches must stay on the link even if the Keeper was its only filter.
    // Only the explicit reset button clears the saved filters.
    if (target && !stayOnLink && onResetTarget && !hasFilters(updated)) {
      onResetTarget()
      return
    }
    setFilters(updated)
    if (!target && !failureSearch && !('query' in values)) preferences?.update({ filters: updated })
    returnToStart()
  }
  const explore = (period: FailureRange | Extract<TimelinePeriod, { kind: 'failure-turn' }>) => {
    if (!failureSearch) setBeforeFailures(filters)
    setBeforeWaiting(null)
    setSummaryOpen(false)
    setFilters({ flow: 'tool', keepers: [period.keeper], period })
    returnToStart()
    close()
  }
  const leavePeriod = () => {
    if (!failureSearch) return patch({ period: undefined })
    setFilters(beforeFailures)
    returnToStart()
  }
  const reset = () => {
    setBeforeWaiting(null)
    setFilters(empty)
    preferences?.update({ filters: empty })
    returnToStart()
    close()
    if (target) onResetTarget?.()
  }
  const recent = (days: 1 | 7 | 30) => {
    patch(recentRange(days))
    close()
  }
  useEffect(() => {
    if (!panel) return
    const outside = (e: Event) => { if (!bar.current?.contains(e.target as Node)) close() }
    document.addEventListener('pointerdown', outside)
    document.addEventListener('focusin', outside)
    return () => {
      document.removeEventListener('pointerdown', outside)
      document.removeEventListener('focusin', outside)
    }
  }, [panel])

  useShortcutHandler(
    'workspace',
    (e) => {
      if (!isDismissEscape(e)) return false
      e.preventDefault()
      close()
      returnTo.current?.focus()
      return true
    },
    { id: 'keepers:connector-timeline-filter', enabled: Boolean(panel), allowInEditable: true },
  )
  useLayoutEffect(() => {
    const root = start.current
    const controls = bar.current
    if (!root || !controls) return
    const sync = () => {
      const nextValue = `${stickyControlsHeight(controls)}px`
      if (root.style.getPropertyValue('--ct-controls-h') === nextValue) return
      root.style.setProperty('--ct-controls-h', nextValue)
    }
    sync()
    window.addEventListener('resize', sync)
    if (typeof ResizeObserver === 'undefined') {
      return () => window.removeEventListener('resize', sync)
    }
    const observer = new ResizeObserver(sync)
    observer.observe(controls)
    return () => {
      observer.disconnect()
      window.removeEventListener('resize', sync)
    }
  }, [focused, moreFilters, mode, panel])
  const { services, switches, keeperNames } = useMemo(() => {
    const list = new Map<string, string>()
    const switches = new Map<string, TimelineSource['connections']>()
    for (const source of sources) {
      switches.set(source.name, source.connections)
      for (const c of source.connections) list.set(c.providerId, c.providerLabel)
    }
    const names = new Set(switches.keys())
    if (slackMentionChecks?.length) {
      list.set('slack', providers.slack)
      for (const check of slackMentionChecks) names.add(check.keeper)
    }
    // Labels also cover hidden patch rows, so a selected Patchbay chip keeps its name.
    for (const row of received) {
      if (row.flow === 'tool') continue
      const keeper = rowKeeper(row)
      if (keeper !== null) names.add(keeper)
      const { providerId, providerLabel } = row.connection
      if (!list.has(providerId)) list.set(providerId, providerLabel)
    }
    return { services: list, switches, keeperNames: [...names] }
  }, [sources, received, slackMentionChecks])
  // A detached tool can also be a channel. Keep its filter when there is
  // still a visible receipt, and while either source is loading or failed.
  const previousSources = useRef(sources)
  const linkedKeeper = useRef(entry.filters.keepers?.[0])
  const linkedService = useRef(entry.filters.services?.[0])
  useEffect(() => {
    // A link still describes the requested history after disconnection.
    // Once cleared, choosing the same value again is a regular picker choice.
    if (linkedKeeper.current && !filters.keepers?.includes(linkedKeeper.current)) linkedKeeper.current = undefined
    if (linkedService.current && !filters.services?.includes(linkedService.current)) linkedService.current = undefined
    if (!sourcesReady) return
    const previous = previousSources.current
    previousSources.current = sources
    const keepers = filters.keepers?.filter(name => name === linkedKeeper.current
      || keeperNames.includes(name) || !previous.some(s => s.name === name))
    const retained = (id: string) => id === linkedService.current || services.has(id) || (moreReceipts && isChannel(id))
      || !previous.some(s => s.connections.some(c => c.providerId === id))
    const selected = filters.services?.filter(retained)
    const retainedScopes = filters.scopes?.filter(key => {
      const service = rememberedScope(key)?.service
      // A receipt for a detached channel may still be on a later page.
      return !service || Object.hasOwn(providers, service) || retained(service)
    })
    const lostService = selected?.length !== filters.services?.length
    if (lostService || keepers?.length !== filters.keepers?.length || retainedScopes?.length !== filters.scopes?.length) {
      const updated = { ...filters, keepers, services: selected, scopes: retainedScopes, tool: lostService ? undefined : filters.tool }
      setFilters(updated)
      // Do not resurrect a confirmed detach on the next visit or link exit.
      if (!target) preferences?.update({ filters: updated })
    }
  }, [sourcesReady, sources, services, keeperNames, filters, target, preferences, moreReceipts])
  const later = useDeferredValue(filters)
  const messagesOnly = filters.messagesOnly === true
  const visibility = preferences?.view.webhooks
  const columnSelection = useMemo(() => ({ later, timeBasis, visibility, hidePatches, hideRawTools, askView }),
    [later, timeBasis, visibility, hidePatches, hideRawTools, askView])
  const scopes = useMemo(() => {
    const index = scopeIndex(messagesOnly ? rows.filter(isChannelReceipt) : rows)
    if (entry.scope && !index.has(entry.scope.key)) index.set(entry.scope.key, { scope: entry.scope, count: 0 })
    return index
  }, [rows, entry, messagesOnly])
  const { results, counts, tools, total, directions, hours, hiddenPatches } = useMemo(() => timelineOptions(rows, later, accounts?.personal), [rows, later, accounts?.personal])
  // The direction buttons count alternatives before the operation filter.
  // The folded phone summary describes only the messages still on screen.
  const shownIncoming = useMemo(() => {
    if (!messagesOnly || !focused || !later.messagesOnly || !results.length) return null
    return results.reduce((sum, row) => sum + Number(row.flow === 'in'), 0)
  }, [messagesOnly, focused, later.messagesOnly, results])
  // Run the same filters over the hidden rows. Whatever selects them (the patch
  // flow, the Patchbay service, a patch scope or a patch-only outcome), a match
  // means the saved choice, not the history, emptied the list.
  const hiddenScopes = useMemo(() => scopeIndex([...hidden, ...hiddenRawTools, ...hiddenAsks]), [hidden, hiddenRawTools, hiddenAsks])
  // A patch row the Keeper filter set aside still counts: showing patches is
  // the first step, and the Keeper notice offers the second.
  const hiddenMatches = useMemo(() => {
    if (!hidden.length) return 0
    const matched = timelineOptions(hidden, later)
    return matched.results.length + matched.hiddenPatches
  }, [hidden, later])
  const hiddenRawMatches = useMemo(() => {
    if (!hiddenRawTools.length) return 0
    return timelineOptions(hiddenRawTools, later, accounts?.personal).results.length
  }, [hiddenRawTools, later, accounts?.personal])
  const hiddenAskMatches = useMemo(() => {
    if (!hiddenAsks.length) return 0
    return timelineOptions(hiddenAsks, later, accounts?.personal).results.length
  }, [hiddenAsks, later, accounts?.personal])
  // Reveal a restored service horizontally without moving the page or focus.
  useLayoutEffect(() => {
    const nav = rail.current
    if (!nav || (filters.services?.length ?? 0) > 1) return
    const current = nav.querySelector('button[aria-pressed="true"]')
    if (!current) return
    const reveal = () => {
      if (nav.scrollWidth <= nav.clientWidth) return
      const bounds = nav.getBoundingClientRect()
      const button = current.getBoundingClientRect()
      if (button.left < bounds.left) nav.scrollLeft += Math.floor(button.left - bounds.left)
      else if (button.right > bounds.right) nav.scrollLeft += Math.ceil(button.right - bounds.right)
    }
    reveal()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(reveal)
    observer.observe(nav)
    return () => observer.disconnect()
  }, [filters.services, counts])
  // Page the display items. The loaded members of a turn or a thread can
  // be far apart in time, but its checkbox must reach them on the first page.
  // Approval boundaries precede filtering. A direct receipt stays addressable.
  const runs = useMemo(() => approvalRuns(received), [received])
  // Anchor the cursor and citation to their containing item across live
  // inserts and layout changes. Keep a neighbour for the return arrow key.
  // A link, the waiting list and a failure list were opened to read each of
  // their records, so those stay one by one.
  const foldable = mode === 'stream' && !target && !failureSearch && !beforeWaiting
  const stretch = foldable ? minutes : undefined
  const groupReceipts = !linked && !directWebhook
  const ordered = useMemo<StreamItem[]>(() => mode !== 'stream' ? results.map(row => ({ kind: 'row' as const, row }))
    : stretch === undefined ? streamItems(results, groupReceipts, runs) : stretchItems(results, stretch, groupReceipts, runs),
  [mode, results, stretch, groupReceipts, runs])
  const byOccurrence = timeBasis === 'occurred'
  // A count knows when its receipts arrived, not when their events happened.
  const countable = stretch !== undefined && !byOccurrence && canCount(later)
  const unreadReceipts = unread?.receipts
  const unreadCounts = useMemo(() => countable && unreadReceipts?.counts.length
    ? unreadReceipts.counts.filter(count => countMatches(count, later)) : noCounts, [countable, unreadReceipts, later])
  const receiptServices = useMemo(() => new Set<string>(visibility === 'hidden' ? channels : [...channels, 'webhook']), [visibility])
  const gaps = useMemo(() => {
    if (stretch === undefined || !unread) return noGaps
    const until = unreadReceipts && (countable ? unreadReceipts.countedFrom : unreadReceipts.readFrom)
    const all: readonly Gap[] = until === undefined || until === -Infinity ? unread.gaps
      : [...unread.gaps, { kind: 'receipt', until, services: receiptServices }]
    // What is missing from before the chosen dates is not missing from the list.
    const begins = later.from ? dayStart(later.from) : -Infinity
    return gapsFor(all, later).filter(gap => gap.until > begins
      && (askView !== 'hidden' || !gap.services?.has(decisionConnections.asks.providerId)))
  }, [stretch, unread, unreadReceipts, countable, receiptServices, later, askView])
  const readGaps = useMemo(() => gaps.filter(gap => gap.kind !== 'receipt'), [gaps])
  const lines = useMemo(() => timelineLines(ordered, stretch, span =>
    groupOpen(expanded, span) || span.rows.some(row => row.id === origin || openReceipts.has(row.id)), unreadCounts, later.oldest),
  [ordered, stretch, expanded, openReceipts, origin, unreadCounts, later.oldest])
  const cursorIndex = useMemo(() => cursorRow === null ? -1 : lineFor(lines, cursorRow), [lines, cursorRow])
  const sourceGroup = useMemo(() => origin === null ? -1 : lineFor(lines, origin), [lines, origin])
  const browsing = reader !== null && origin === null
  const readerIndex = useMemo(() => reader?.id ? itemForRow(ordered, reader.id) : -1, [ordered, reader?.id])
  const readerLine = useMemo(() => reader?.id ? lineFor(lines, reader.id) : -1, [lines, reader?.id])
  const extent = Math.max(limit, cursorIndex + 2, sourceGroup + 1, readerLine + 1)
  // A page never ends between an open window and its first line.
  const items = useMemo(() => {
    const split = lines[extent - 1]?.open && lines[extent]?.nested === true
    return lines.slice(0, split ? extent + 1 : extent)
  }, [lines, extent])
  // An open window's rows come with its own lines.
  const shown = useMemo(() => items.flatMap<TimelineRow>(({ item, open }) =>
    item.kind === 'row' ? [item.row] : open ? [] : item.rows), [items])
  // The folded list is read and counted as many stretches back as it may show
  // lines. It starts at the newest record of any kind or at the end of the
  // chosen dates, and not at the newest match: that can be a month old, and
  // everything since would be read to reach it. Such a line says what it
  // leaves out instead.
  const newest = useMemo(() => stretch === undefined ? undefined
    : received.reduce<number | undefined>((last, { instant }) => instant
      ? Math.max(last ?? -Infinity, instant.getTime() / 1000) : last, undefined) ?? unread?.newestEnd,
  [stretch, received, unread?.newestEnd])
  const reach = useMemo(() => {
    if (stretch === undefined) return null
    const until = later.to ? dayStart(later.to, 1) : undefined
    const start = newest === undefined ? undefined : Math.min(stretchEnd(newest, stretch), until ?? Infinity)
    return { until, span: batch * stretch * 60,
      from: start && Math.max(later.from ? dayStart(later.from) : 0, start - limit * stretch * 60) }
  }, [stretch, newest, later, limit])
  const wantsReceipts = countable && visibility !== undefined && gapsFor([{ kind: 'receipt', until: Infinity, services: receiptServices }], later).length > 0
  const reachFrom = reach?.from
  const reachUntil = reach?.until
  const reachSpan = reach?.span
  useEffect(() => {
    onReach?.(reachSpan === undefined ? undefined
      : { from: reachFrom, until: reachUntil, span: reachSpan, filters: later, counted: wantsReceipts })
  }, [onReach, reachFrom, reachUntil, reachSpan, later, wantsReceipts])
  useEffect(() => () => onReach?.(undefined), [onReach])
  const selection = useTimelineSelection(received, shown, accounts)
  const reading = browsing && !selection.open ? ordered[readerIndex] : undefined
  const readItem = (item: StreamItem) => {
    const { id } = leadingRow(item)
    selection.setOpen(false)
    setReader({ id })
    // Show the record being read among its neighbours in the list.
    const line = lines[lineFor(lines, id)]?.item
    if (line?.kind === 'window') setExpanded(prev => new Set(prev).add(line.id))
  }
  useLayoutEffect(() => {
    if (reader?.id && readerIndex < 0) setReader({ id: null })
  }, [reader, readerIndex])
  const readingId = reading && reader?.id
  const returnToRow = useRef<HTMLButtonElement | null>(null)
  const closeReader = () => {
    returnToRow.current = start.current?.querySelector<HTMLButtonElement>('.ct-output-line [aria-current]') ?? null
    setReader({ id: null })
  }
  useEffect(() => {
    // DialogOverlay restores its original opener on unmount. An explicit
    // close after navigating should instead return to the last record read.
    const target = returnToRow.current
    returnToRow.current = null
    if (!readingId && target?.isConnected) {
      target.focus({ preventScroll: true })
      target.scrollIntoView?.({ block: 'nearest' })
    }
  }, [readingId])
  useLayoutEffect(() => {
    if (readingId) start.current?.querySelector('.ct-output-line [aria-current]')?.scrollIntoView?.({ block: 'nearest' })
  }, [readingId])
  const loadedIds = useMemo(() => new Set(received.map(row => row.id)), [received])
  const loadMore = useCallback(() => setLimit(n => Math.max(n, items.length) + batch), [items.length])
  const outsideSource = origin && sourceGroup < 0 ? received.find(row => row.id === origin) : undefined
  const reveal = (id: string) => {
    const pane = start.current?.closest('.ct-pane')
    const columns = start.current?.querySelector('.ct-column-scroll')
    returnScroll.current ??= { top: pane?.scrollTop ?? 0, left: columns?.scrollLeft ?? 0, columnTop: columns?.scrollTop ?? 0 }
    setCitation({ rowId: id })
  }
  // Looking up a citation never changes the saved filters, the selection or
  // the original disclosure state. A filtered-out source is shown separately.
  useLayoutEffect(() => {
    if (!origin) {
      const saved = returnScroll.current
      if (!saved) return
      returnScroll.current = null
      const pane = start.current?.closest('.ct-pane')
      const columns = start.current?.querySelector('.ct-column-scroll')
      if (pane) pane.scrollTop = saved.top
      if (columns) { columns.scrollLeft = saved.left; columns.scrollTop = saved.columnTop }
      return
    }
    // An observer refresh can move the row without starting a new visit.
    if (focusedCitation.current === citation) return
    const source = start.current?.querySelector<HTMLElement>('[data-cited]')
    if (!source) return
    focusedCitation.current = citation
    source.focus({ preventScroll: true })
    source.scrollIntoView?.({ block: 'center', inline: 'nearest' })
  }, [citation, origin, items, outsideSource])
  const repeats = useMemo(() => repeatedCalls(results), [results])
  const folded = useMemo(() => new Set(items.flatMap(({ item, open }, i) =>
    (item.kind === 'window' && !open)
      || (item.kind === 'turn' && i !== sourceGroup && !groupOpen(expanded, item)) ? item.rows.map(row => row.id) : [])), [items, expanded, sourceGroup])
  const remaining = lines.length - items.length
  const lineCount = useMemo(() => lines.reduce((sum, line) => sum + Number(!line.nested), 0), [lines])
  const grouped = stretch !== undefined || lineCount < results.length
  const unreadCount = useMemo(() => unreadCounts.reduce((sum, { count }) => sum + count, 0), [unreadCounts])
  // Every line is on the page and the list still does not reach its beginning.
  const readBackTo = remaining === 0 && reach?.from !== undefined
    && reach.from > (later.from ? dayStart(later.from) : 0) && gaps.some(gap => gap.from === undefined && gap.until <= reach.from! && gap.until > -Infinity) ? reach.from : undefined
  const columns = useMemo(() => windowColumns(lines), [lines])
  // Each day names the columns above its first window.
  const heads = useMemo(() => {
    const days = new Map<string, TimelineLine>()
    for (const line of lines) {
      const { day } = leadingOf(line)
      if (line.item.kind === 'window' && !days.has(day)) days.set(day, line)
    }
    return new Set(days.values())
  }, [lines])
  // A receipt can arrive, disappear or fold into a thread between keys.
  // Never open the new occupant of an old position.
  const navCount = items.length
  useLayoutEffect(() => {
    if (cursorRow !== null && cursorIndex < 0) setCursorRow(null)
  }, [cursorRow, cursorIndex])
  // Changing the layout or the time unit is an explicit action. A new
  // page may move the selected row while the reader is looking elsewhere.
  useLayoutEffect(() => {
    if (cursorRow !== null) revealCursor(start.current)
  }, [cursorRow, mode, scale, stretch])
  useShortcutHandler(
    'workspace',
    (event) => {
      if (isInteractiveControl(event.target)) return false

      // Alt+ArrowUp / Alt+ArrowDown jumps between sticky day headers.
      if (event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey
        && (event.key === 'ArrowDown' || event.key === 'ArrowUp')) {
        const headers = Array.from(start.current?.querySelectorAll<HTMLElement>('.ct-day') ?? [])
        if (headers.length === 0) return false
        event.preventDefault()
        const pane = start.current?.closest('.ct-pane')
        const anchorTop = (pane ? pane.getBoundingClientRect().top : 0) + stickyControlsHeight(bar.current)
        const forward = event.key === 'ArrowDown'
        const targetDay = forward
          ? headers.find((el) => el.getBoundingClientRect().top > anchorTop + 4) ?? headers[headers.length - 1]
          : [...headers].reverse().find((el) => el.getBoundingClientRect().top < anchorTop - 4) ?? headers[0]
        targetDay?.scrollIntoView?.({ block: 'start' })
        return true
      }

      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return false
      if (event.code === 'KeyF') {
        event.preventDefault()
        setFocused(!focused)
        close()
        return true
      }

      if (navCount === 0) return false

      const moveTo = (index: number) => {
        const line = items[index]
        if (!line) return
        if (index === cursorIndex) revealCursor(start.current)
        else setCursorRow(lineAnchor(line))
      }
      if (event.code === 'KeyJ' || event.code === 'ArrowDown') {
        event.preventDefault()
        const nextIdx = Math.min(navCount - 1, cursorIndex + 1)
        moveTo(nextIdx)
        if (remaining > 0 && nextIdx === navCount - 1) {
          loadMore()
        }
        return true
      }

      if (event.code === 'KeyK' || event.code === 'ArrowUp') {
        event.preventDefault()
        moveTo(Math.max(0, cursorIndex - 1))
        return true
      }

      if (event.code === 'Home') {
        event.preventDefault()
        moveTo(0)
        return true
      }

      if (event.code === 'End') {
        event.preventDefault()
        moveTo(navCount - 1)
        if (remaining > 0) loadMore()
        return true
      }

      const item = items[cursorIndex]?.item
      if ((event.key === ' ' || event.key === 'Enter') && item) {
        event.preventDefault()
        if (event.repeat) return true
        if (item.kind === 'window') toggleGroup(item)
        else if (browsing) readItem(item)
        else if (item.kind !== 'row') toggleGroup(item)
        else toggleDetail(item.row)
        return true
      }
      return false
    },
    { id: 'keepers:connector-timeline' },
  )
  useLayoutEffect(() => {
    if (!openReceipts.size) return
    const kept = new Set<string>()
    for (const row of results) {
      if (row.flow === 'in' && openReceipts.has(row.id)) kept.add(row.id)
      if (kept.size === openReceipts.size) return
    }
    setOpenReceipts(kept)
  }, [results, openReceipts, setOpenReceipts])
  const lastChoice = useRef<{ later: TimelineFilters; timeBasis: typeof timeBasis; compact: boolean; stretch: typeof stretch; expanded: ReadonlySet<string>; reader: string | null | undefined } | null>(null)
  const readTarget = browsing ? reading && reader ? reader.id : null : undefined
  useEffect(() => {
    const prior = lastChoice.current
    if (!onFilter || (prior?.later === later && prior.timeBasis === timeBasis && prior.compact === compact
      && prior.stretch === stretch && prior.expanded === expanded && prior.reader === readTarget)) return
    // A route change remounts this list but keeps the result reader. Hand it
    // the first matching rows once, without cancelling on each arriving page.
    const candidates: readonly TimelineRow[] = reading ? (reading.kind === 'row' ? [reading.row] : reading.rows) : browsing ? [] : shown
    const visible = candidates.filter((row): row is TimelineCall =>
      row.flow === 'tool' && !row.summary && (browsing || (!folded.has(row.id) && (!compact || expanded.has(row.id)))))
    if (!prior && busy && !visible.length) return
    lastChoice.current = { later, timeBasis, compact, stretch, expanded, reader: readTarget }
    onFilter(visible)
  }, [later, timeBasis, compact, stretch, expanded, shown, folded, onFilter, busy, readTarget, reading, browsing])
  useEffect(() => {
    if (remaining <= 0 || !next.current || typeof IntersectionObserver !== 'function') return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) loadMore()
    }, { rootMargin: '360px 0px' })
    observer.observe(next.current)
    return () => observer.disconnect()
  }, [remaining, loadMore, mode])
  const input = (e: ChangeEvent<HTMLInputElement | HTMLSelectElement>) => e.currentTarget.value
  const chip = (key: string, label: string, remove: () => void) => html`
    <button type="button" key=${key} aria-label=${label + ' 필터 해제'} onClick=${remove}>
      <bdi>${label}</bdi><${X} size=${13} aria-hidden="true" />
    </button>`
  const togglePanel = (id: Panel, button: HTMLButtonElement) => {
    returnTo.current = button
    setNeedle('')
    setPanel(panel === id ? null : id)
  }
  const picker = (id: Panel, label: string, count: number, Icon: typeof Users) => html`
    <button type="button" aria-expanded=${panel === id} aria-controls=${panel === id ? panelId : undefined}
      data-active=${count > 0} onClick=${(e: { currentTarget: HTMLButtonElement }) => togglePanel(id, e.currentTarget)}>
      <${Icon} size=${16} aria-hidden="true" />${label} ${count > 0 && html`<b>${count}</b>`}
      <${ChevronDown} size=${14} aria-hidden="true" />
    </button>`
  // The picker can ask for a supported messenger before its first receipt
  // arrives. Only observed sources supply counts, attachments and tenants.
  const serviceLabel = (id: string) => services.get(id)
    ?? (Object.hasOwn(providers, id) ? providers[id as keyof typeof providers] : toolServiceLabel(id))
  const optionIds = panel === 'keepers' ? keeperNames : panel === 'services' ? Array.from(services.keys()) : []
  if (panel === 'services' && (moreReceipts || filters.services?.some(isChannel))) {
    for (const id of channels) if (!services.has(id)) optionIds.push(id)
  }
  const choices = optionIds.filter(id => {
    if (panel === 'services' && messagesOnly && !isChannel(id) && !filters.services?.includes(id)) return false
    const label = panel === 'services'
      ? serviceLabel(id) + (isChannel(id) ? ' ' + providerAliases[id] : '')
      : accounts?.personal.get(id) ?? ''
    return (id + ' ' + label).toLowerCase().includes(needle.trim().toLowerCase())
  })
  const selected = panel === 'keepers' ? filters.keepers : filters.services
  const hasDates = !!(filters.from || filters.to)
  const hasHour = filters.hour !== undefined
  const pickedScopes = (filters.scopes ?? []).map((key, index) => {
    const scope = (scopes.get(key) ?? hiddenScopes.get(key))?.scope
    const { group, service, account } = scope ?? rememberedScope(key) ?? {}
    // A saved filter identifies an alias. It does not authorize an account.
    const choice = account && changes?.choices.get(serviceKey(account))
    const channel = group === 'tenant' && isTenantChannel(service) ? service : null
    const label = scope ? scopeName(scope, services) : choice && account
      ? scopeName(connectionAccountScope(account.keeper, account.provider, account.account), services)
      : `${group ? scopeGroups[group] : '범위'} · 목록 밖 ${index + 1}`
    return { key, label, channel, account: choice ? account : undefined, event: group === 'eventSource', webhook: group === 'installation' || group === 'binding' || group === 'eventSource' }
  })
  const recovery = changeRecovery(changes, filters)
  const canMatchReceipts = canShow('receipt', filters)
  const webhookOperation = filters.tool?.startsWith('receipt:webhook_')
  const canMatchChannels = canMatchReceipts && !webhookOperation
    && (!filters.services?.length || filters.services.some(isChannel))
    && (!pickedScopes.length || pickedScopes.some(s => s.channel
      && (!filters.services?.length || filters.services.includes(s.channel))))
  const canMatchWebhooks = !messagesOnly && canMatchReceipts && (!filters.tool || webhookOperation)
    && (!filters.services?.length || filters.services.includes('webhook'))
    && (!pickedScopes.length || pickedScopes.some(s => s.webhook))
  const canPageReceipts = moreReceipts && (canMatchChannels || canMatchWebhooks)
  const onlyWebhooks = !directWebhook && canMatchWebhooks
    && (filters.services?.length === 1 || (pickedScopes.length > 0 && pickedScopes.every(s => s.webhook)))
  // The next tool and receipt reads follow the committed selection, even
  // when the deferred list still shows the preceding filter.
  const channelSelection: ChannelSelection = !canMatchChannels ? 'none' : !canMatchWebhooks ? 'only'
    : filters.services?.some(isChannel) || pickedScopes.some(s => s.channel) ? 'mixed' : 'none'
  useLayoutEffect(() => {
    onSelection?.({ keepers: filters.keepers, services: filters.services, period: filters.period, outcome: filters.outcome }, channelSelection)
  }, [filters.keepers, filters.services, filters.period, filters.outcome, channelSelection, onSelection])
  // Successful inbound receipts have their own operation. A rejection is a
  // separate operation and must remain selectable under the problems view.
  const successfulOnly = filters.outcome === 'succeeded' || filters.tool === 'receipt:webhook_in'
    || (pickedScopes.length > 0 && pickedScopes.every(s => s.event))
  const webhookConflict = !onlyWebhooks ? null
    : visibility === 'hidden' ? '웹훅 숨김 설정으로 선택한 기록을 볼 수 없습니다.'
    : visibility === 'problems' && successfulOnly ? '웹훅 문제만 표시하면 완료된 기록은 보이지 않습니다.'
    : null
  const showWebhooks = (webhooks: WebhookVisibility) => {
    preferences?.update({ webhooks })
    returnToStart()
  }
  const showPatches = (patches: PatchVisibility) => {
    preferences?.update({ patches })
    returnToStart()
  }
  const showRawTools = (rawTools: RawToolVisibility) => {
    preferences?.update({ rawTools })
    returnToStart()
  }
  const showAsks = (asks: AskVisibility) => {
    preferences?.update({ asks })
    returnToStart()
  }
  const reversedDates = filters.from && filters.to && filters.from > filters.to
  const count = (stretch === undefined ? results.length : results.filter(isKept).length) + unreadCount
  const countLabel = count === 0 && (busy || incomplete || gaps.length > 0)
    ? busy ? '조회 중' : '조회 불완전'
    : count.toLocaleString() + '건'
  const active = hasFilters(filters)
  const turnAction = (row: TimelineRow) => {
    if (failureSearch?.kind !== 'failures' || row.flow !== 'tool' || row.summary || row.outcome !== 'failed'
      || row.entry.keeper !== failureSearch.keeper) return undefined
    const turnRef = row.entry.turn_ref
    if (!turnRef) return undefined
    return () => explore({ kind: 'failure-turn', keeper: failureSearch.keeper, turnRef, back: failureSearch })
  }
  const renderEvent = (row: TimelineRow) => html`<${TimelineEvent} key=${row.id} row=${row}
    cursor=${mode !== 'stream' && cursorRow === row.id}
    selected=${linked && (row.flow === 'in' || row.flow === 'out') && target.id === row.receipt.id}
    names=${accounts?.personal} services=${services} decisions=${decisions} personal=${personal} compact=${compact && !browsing}
    state=${row.flow === 'tool' ? switches.get(row.source.name)?.find(c => c.providerId === row.connection.providerId)?.state : undefined}
    renderResult=${renderResult} patch=${patch} onKeeper=${onKeeper} onService=${onService} onTurn=${turnAction(row)}
    byOccurrence=${timeBasis === 'occurred'} remember=${remember} inKeeperColumn=${mode === 'keeper'}
    cited=${row.id === origin} open=${rowOpen(row)} toggle=${() => toggleDetail(row)} />`
  const renderItem = (item: StreamItem, open: boolean) => {
    if (item.kind === 'row') return renderEvent(item.row)
    const toggle = () => browsing ? closeReader() : toggleGroup(item)
    if (item.kind === 'chat') return html`<${ConversationCard}
      group=${item} services=${services} names=${accounts?.personal} personal=${personal}
      compact=${compact && !browsing} byOccurrence=${timeBasis === 'occurred'} newestFirst=${!filters.oldest}
      open=${open} toggle=${toggle} citedId=${origin} rowOpen=${rowOpen} onToggleRow=${toggleDetail}
      patch=${patch} onKeeper=${onKeeper} />`
    return html`<${item.kind === 'turn' ? TurnRow : ActivityGroupRow} group=${item} names=${accounts?.personal}
      repeats=${repeats} open=${open} toggle=${toggle}>
      ${open && item.rows.map(row => renderEvent(row))}
    <//>`
  }
  const more = remaining > 0 && html`<button type="button" className="ct-next" ref=${next} onClick=${loadMore}>
    더 보기 · ${remaining}${grouped ? '줄' : '건'} 남음
  </button>`
  // Earlier stretches come in where the list has its oldest line.
  const readBack = readBackTo !== undefined && html`<button type="button" className="ct-next" onClick=${loadMore}>
    ${momentLabel.format(readBackTo * 1000)} 이전 더 보기
  </button>`
  const messagesOnlyRead = channelsOnly(later)
  const renderWindow = (span: TimeWindow, open: boolean) => {
    const uncounted = gaps.some(gap => gap.kind === 'receipt' && gap.until > span.from)
    const left = span.unread.length > 0 || uncounted
    // The webhooks of everyone stand between the few messages of one Keeper.
    // The count says whether any of them is among the records to read.
    const withoutWebhooks = messagesOnlyRead || (!uncounted && left && span.unread.every(({ service }) => isChannel(service)))
    const held = unreadReceipts && !byOccurrence ? stretchRead(unreadReceipts.stretches, span, withoutWebhooks) : undefined
    const read = unreadReceipts?.read
    const toRead = read && !byOccurrence && left && held?.next !== null
    return html`<${WindowRow} span=${span} columns=${columns} names=${accounts?.personal} open=${open} toggle=${() => toggleGroup(span)}
      gaps=${held?.next === null ? readGaps : gaps}
      held=${held} readMore=${toRead ? () => read(span, withoutWebhooks) : undefined} />`
  }
  const feed = mode !== 'stream' && shown.length > 0 ? html`
        <${TimelineColumns} rows=${shown} mode=${mode} scale=${scale} accounts=${accounts}
          selection=${columnSelection} all=${results} revealThrough=${(index: number) => setLimit(n => Math.max(n, index + 1))}
          onKeeper=${(name: string) => patch({ keepers: [name] })}
          onProvider=${(id: string) => patch({ services: [id] })} render=${renderEvent} more=${more}
          mark=${(id: string, label: string) => html`<${ServiceMark} id=${id} label=${label} />`} />
      ` : html`
        <div className="ct-stream">
        ${later.oldest && readBack}
        <div className="ct-list">
          ${items.map((line, i) => {
            const { item, nested, open: openWindow } = line
            const lead = leadingOf(line)
            const before = items[i - 1]
            const previous = before && leadingOf(before)
            const open = item.kind !== 'window' && item.kind !== 'row' && (i === sourceGroup || groupOpen(expanded, item))
            return html`<div key=${item.kind === 'window' ? item.id : streamItemId(item)} data-nested=${nested || undefined}>
              ${(!previous || previous.day !== lead.day) && html`<h2 className="ct-day">
                ${lead.instant ? dateLabel.format(lead.instant) : '시각 미기록'}
                ${lead.instant && html`<small>${displayZone}</small>`}
              </h2>`}
              ${heads.has(line) && html`<${WindowHead} columns=${columns} />`}
              <div
                data-ct-nav-index=${i}
                data-kbd-cursor=${cursorIndex === i ? 'true' : undefined}>
                ${item.kind === 'window' ? renderWindow(item, openWindow)
                  : browsing ? html`<${OutputLine} item=${item} current=${item === reading} names=${accounts?.personal} onOpen=${() => readItem(item)} />`
                  : renderItem(item, open)}
              </div>
            </div>`
          })}
        </div>
        ${more}
        ${!later.oldest && readBack}
        </div>
      `
  return html`
    <${SelectionContext.Provider} value=${selection}>
    <div className="ct-view" data-focused=${focused} data-layout=${mode} data-more=${moreFilters} data-compact=${compact} ref=${start}>
      <div className="ct-controls" ref=${bar}>
        <div className="ct-title">
          <h1><${Clock3} size=${20} aria-hidden="true" />${linked ? '수발신 기록' : resolveCopy(NAV_ACCESS_COPY.connectorTimeline)}</h1>
          <span className="ct-count" aria-live="polite">${countLabel}${grouped && ' · ' + lineCount.toLocaleString() + '줄'}</span>
          ${scopeSwitch}
          ${!linked && summaryKeepers.length > 0 && html`<button type="button" className="ct-summary" aria-pressed=${summaryOpen}
            title="기간 요약" onClick=${() => setSummaryOpen(!summaryOpen)}>
            <${ChartColumn} size=${15} aria-hidden="true" />요약
          </button>`}
          ${decisions && (waiting > 0 || beforeWaiting) && html`
            <button className="ct-waiting" type="button" aria-pressed=${!!beforeWaiting} onClick=${() => {
              setFilters(beforeWaiting ?? { flow: 'decision', outcome: 'waiting' })
              setBeforeWaiting(beforeWaiting ? null : filters)
              returnToStart()
              close()
            }}>
              <${ListChecks} size=${15} aria-hidden="true" />${beforeWaiting ? '이전 보기' : '응답 대기'} <b>${waiting}</b>
            </button>`}
          <div className="ct-actions">
            ${!personal && changes && (managerOpen || changes.choices.size > 0 || changes.feeds.length > 0) && html`<${ChangeManager} changes=${changes} open=${managerOpen} setOpen=${setManagerOpen}
              preferred=${pickedScopes.length === 1 ? pickedScopes[0]?.account : undefined} />`}
            ${actions}
            <button className="ct-focus" type="button" aria-pressed=${focused} data-filtered=${focused && active}
              title=${focused && active ? '상세 필터 적용 중 · 펼치기 (f)' : focused ? '상세 필터 펼치기 (f)' : '상세 필터 접기 (f)'}
              aria-label=${focused ? '필터 펼치기' : '필터 접기'}
              onClick=${() => { setFocused(!focused); close() }}>
              <${focused ? PanelTopOpen : PanelTopClose} size=${16} aria-hidden="true" />
              <span className="ct-focus-label">필터</span>
              <kbd className="ct-focus-key" aria-hidden="true">f</kbd>
            </button>
          </div>
        </div>
        <div className="ct-display">
          <div className="ct-flows ap-scroll-shadow-x" role="group" aria-label="활동 유형">
            <button type="button" aria-label=${messagesOnly ? '전체 대화' : '전체 활동'} aria-pressed=${!filters.flow} onClick=${() => patch({ flow: undefined })}>
              ${messagesOnly ? '전체 대화' : '전체'} <small>${Object.values(directions).reduce((sum, n) => sum + n, 0).toLocaleString()}</small>
            </button>
            ${choicesByFlow.filter(({ id }) => linked || messagesOnly ? id === 'in' || id === 'out'
              : !personal || (id !== 'patch' && id !== 'change')).map(({ id, label, Icon }) => html`
              <button type="button" key=${id} aria-label=${label} aria-pressed=${filters.flow === id}
                title=${id === 'patch' ? '케이블별 마지막 신호, 대기 및 미전달 상태입니다. 개별 통과는 기록에서 확인하세요.' : undefined}
                onClick=${() => patch({ flow: filters.flow === id ? undefined : id })}>
                <${Icon} size=${15} aria-hidden="true" />
                ${id === 'change' || id === 'tool' ? html`
                  <span className="ct-flow-full">${label}</span><span className="ct-flow-short">${id === 'change' ? '알림' : '도구'}</span>` : label}
                <small>${id === 'patch' && hidePatches ? '숨김' : directions[id].toLocaleString()}</small>
              </button>`)}
          </div>
          <${HourSummary} counts=${hours} selected=${filters.hour} open=${panel === 'date'} panelId=${panelId}
            toggle=${(button: HTMLButtonElement) => togglePanel('date', button)} />
          <div className="ct-layout">
            <label>
              <${Columns3} size=${15} aria-hidden="true" />
              <select aria-label="열 나누기" value=${mode} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const columns = input(e)
                if (columns !== 'stream' && columns !== 'keeper' && columns !== 'account'
                  && columns !== 'service' && columns !== 'runtime') return
                setReader(null)
                setMode(columns)
                preferences?.update({ columns })
              }}>
                <option value="stream">한 열</option>
                <option value="keeper">Keeper별</option>
                <option value="account">계정별</option>
                <option value="service">서비스별</option>
                ${!personal && html`<option value="runtime">모델 계정별</option>`}
              </select>
            </label>
            ${mode !== 'stream' && html`
              <select aria-label="시간축 단위" value=${scale} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const value = input(e)
                if (value !== 'second' && value !== 'minute' && value !== 'ten_minutes' && value !== 'hour') return
                setScale(value)
                preferences?.update({ scale: value })
              }}>
                <option value="second">1초</option>
                <option value="minute">1분</option>
                <option value="ten_minutes">10분</option>
                <option value="hour">1시간</option>
              </select>`}
            ${mode === 'stream' && !linked && html`<label title="한 열 목록을 시간대별로 묶습니다.">
              <${Clock3} size=${15} aria-hidden="true" /><span className="ct-layout-name">시간 묶음</span>
              <select aria-label="시간 묶음" disabled=${!foldable} value=${stretch ?? ''}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  const value = input(e)
                  const next = windowMinutes.find(n => String(n) === value)
                  setMinutes(next)
                  preferences?.update({ window: next })
                }}>
                <option value="">매번</option>
                ${windowMinutes.map(n => html`<option key=${n} value=${n}>${n}분</option>`)}
              </select>
            </label>`}
          </div>
          ${!linked && html`<div className="ct-density" role="group" aria-label="타임라인 표시 방식">
            <button type="button" aria-pressed=${!browsing && !compact} onClick=${() => { setReader(null); setCompact(false) }}>
              <${PanelsTopLeft} size=${14} aria-hidden="true" /> 상세
            </button>
            <button type="button" aria-pressed=${!browsing && compact} onClick=${() => { setReader(null); setCompact(true) }}>
              <${List} size=${15} aria-hidden="true" /> 목록
            </button>
            ${mode === 'stream' && !origin && html`<button type="button" aria-pressed=${browsing}
              onClick=${() => {
                // A stretch known only by its count has no record to show.
                const [item] = [...items.slice(Math.max(0, cursorIndex)), ...items].flatMap(({ item }) =>
                  item.kind === 'window' ? item.items.slice(0, 1) : [item])
                if (item) readItem(item)
                else setReader({ id: null })
              }}><${PanelRightOpen} size=${15} aria-hidden="true" /> 결과 패널</button>`}
          </div>`}
        </div>
        <div className="ct-options">
          <label className="ct-search">
            <${Search} size=${16} aria-hidden="true" />
            <input type="search" data-shortcut-search="true" aria-label=${linked ? '수발신 검색' : 'Keeper, 서비스, 작업 검색'}
              placeholder=${linked ? 'Keeper, 채널, 상태 검색' : '서비스, 채널, 작업, 질문과 결정 검색'}
              value=${filters.query ?? ''} onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ query: input(e) })}
              onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                if (!isDismissEscape(e)) return
                if ((filters.query ?? '') !== '') {
                  e.preventDefault()
                  e.stopPropagation()
                  patch({ query: '' })
                } else {
                  e.currentTarget.blur()
                }
              }} />
          </label>
          <button className="ct-more-filters" type="button" aria-controls=${optionsId}
            aria-expanded=${moreFilters} aria-label="필터" onClick=${() => { close(); setMoreFilters(!moreFilters) }}>
            <${ListFilter} size=${14} aria-hidden="true" />필터<${ChevronDown} size=${14} aria-hidden="true" />
          </button>
          <div id=${optionsId} className="ct-advanced" data-open=${moreFilters}>
            ${picker('keepers', 'Keeper', filters.keepers?.length ?? 0, Users)}
            ${!linked && picker('services', '서비스', filters.services?.length ?? 0, ListFilter)}
            ${picker('scopes', '범위', filters.scopes?.length ?? 0, Layers3)}
            ${picker('date', '기간', Number(hasDates) + Number(hasHour) + Number(!!filters.period), Clock3)}
            <select aria-label="활동 상태" value=${filters.outcome ?? ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
              patch({ outcome: (input(e) || undefined) as TimelineOutcome | undefined })}>
              <option value="">모든 상태</option>
              ${Object.entries(outcomes).filter(([id]) => linked || messagesOnly ? receiptOutcomes.has(id) : !personal || id !== 'observed').map(([id, name]) => html`<option key=${id} value=${id}>${name}</option>`)}
            </select>
            ${(tools.size > 1 || filters.tool) && html`
              <select aria-label="작업" value=${filters.tool ?? ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
                patch({ tool: input(e) || undefined })}>
                <option value="">모든 작업</option>
                ${Array.from(tools, ([id, name]) => html`<option key=${id} value=${id} title=${id}>${name}</option>`)}
              </select>`}
            <button type="button" className="ct-sort" onClick=${() => patch({ oldest: !filters.oldest })}>
              <${ArrowDownWideNarrow} size=${16} aria-hidden="true" /> ${filters.oldest ? '오래된 순' : '최신순'}
            </button>
          </div>
        </div>
        ${panel && html`<div className="ct-panel" id=${panelId}>
          <div className="ct-panel-head">
            ${panel === 'date' ? html`<strong>활동일</strong>` : html`
              <input type="search" aria-label="필터 내 검색" value=${needle} placeholder=${panel === 'keepers' ? 'Keeper 찾기' : panel === 'scopes' ? '작업 공간, 프로젝트, 패치, Task 찾기' : '서비스 찾기'}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setNeedle(input(e))}
                onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                  if (!isDismissEscape(e)) return
                  if (needle !== '') {
                    e.preventDefault()
                    e.stopPropagation()
                    setNeedle('')
                  }
                }} />
            `}
            <button type="button" onClick=${() => {
              if (panel === 'date') patch({ from: '', to: '', hour: undefined })
              else patch({ [panel]: [] })
            }}>전체</button>
            <button type="button" onClick=${() => { close(); returnTo.current?.focus() }}>완료</button>
          </div>
          ${panel === 'date' ? html`
            <div className="ct-dates">
              <button type="button" onClick=${() => recent(1)}>오늘</button>
              <button type="button" onClick=${() => recent(7)}>최근 7일</button>
              <button type="button" onClick=${() => recent(30)}>최근 30일</button>
            </div>
            <div className="ct-dates">
              <label>시작일<input type="date" aria-label="시작일" value=${filters.from ?? ''}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ from: input(e) })} /></label>
              <label>종료일<input type="date" aria-label="종료일" value=${filters.to ?? ''}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ to: input(e) })} /></label>
            </div>
            <${HourPicker} counts=${hours} selected=${filters.hour} choose=${(hour?: number) => patch({ hour })} />
          ` : panel === 'scopes' ? html`
            <${ScopePicker} key=${needle} index=${scopes} services=${services} selected=${filters.scopes ?? []} needle=${needle}
              toggle=${(key: string) => patch({ scopes: toggle(filters.scopes, key) })} />
          ` : html`
            <div className="ct-choices">
              ${choices.map(id => html`
                <button key=${id} type="button" data-provider=${panel === 'services' ? id : undefined} aria-pressed=${!!selected?.includes(id)}
                  onClick=${() => patch({ [panel]: toggle(selected, id) })}>
                  ${panel === 'services' && html`<${ServiceMark} id=${id} label=${serviceLabel(id)} />`}
                  <bdi>${panel === 'keepers' ? accounts?.personal.get(id) ?? id : serviceLabel(id)}</bdi>
                  ${panel === 'services' && services.has(id) && html`<small aria-hidden="true">${counts.get(id) ?? 0}</small>`}
                  ${selected?.includes(id) && html`<${Check} size=${15} aria-hidden="true" />`}
                </button>`)}
              ${choices.length === 0 && html`<span>일치하는 항목이 없습니다.</span>`}
            </div>
          `}
        </div>`}
        ${(active || (target && !linked)) && html`
          <div className="ct-picked">
            ${filters.keepers?.map(name => chip('keeper:' + name, accounts?.personal.get(name) ?? name, () => patch({ keepers: toggle(filters.keepers, name) })))}
            ${filters.services?.map(id => chip('service:' + id, serviceLabel(id), () => patch({ services: toggle(filters.services, id) })))}
            ${pickedScopes.map(({ key, label }) =>
              chip('scope:' + key, label, () => patch({ scopes: toggle(filters.scopes, key) })))}
            ${filters.hour !== undefined && chip('hour', hourLabel(filters.hour), () => patch({ hour: undefined }))}
            ${filters.tool && chip('tool', tools.get(filters.tool) ?? filters.tool, () => patch({ tool: undefined }))}
            ${hasDates && chip('date', (filters.from || '처음') + ' – ' + (filters.to || '끝'), () => patch({ from: '', to: '' }))}
            ${filters.period && chip('period', periodTitle(filters.period), leavePeriod)}
            ${failureSearch?.kind === 'failure-turn' && html`
              <button type="button" onClick=${() => explore(failureSearch.back)}>기간의 실패 목록으로</button>`}
            ${filters.outcome && chip('outcome', outcomes[filters.outcome], () => patch({ outcome: undefined }))}
            ${target && onResetTarget && html`<button type="button" onClick=${onResetTarget}>내 보기로</button>`}
            <button type="button" className="ct-reset" onClick=${reset}>필터 초기화</button>
          </div>
        `}
      </div>
      ${summaryOpen && !linked && html`<${ActivitySummaryPanel} keepers=${summaryKeepers} waiting=${decisions ? waiting : 0}
        onWaiting=${() => {
          setFilters({ flow: 'decision', outcome: 'waiting' })
          setBeforeWaiting(beforeWaiting ?? filters)
          returnToStart()
          close()
        }}
        label=${(name: string) => accounts?.personal.get(name) ?? name}
        onFailures=${(keeper: string, range: SummaryRange) => explore({ ...range, keeper, kind: 'failures' })}
        onKeeper=${(name: string, period: SummaryRange) => {
          // The period replaces the day and hour picks, as they replace it in patch.
          patch({ keepers: [name], period, from: '', to: '', hour: undefined })
          returnToStart()
        }} />`}
      ${counts.size > 1 && html`
        <nav className="ct-services ap-scroll-shadow-x" ref=${rail} aria-label="서비스별 활동">
          <button type="button" aria-pressed=${!filters.services?.length} onClick=${() => patch({ services: [] })}>
            모든 서비스 <small>${total.toLocaleString()}</small>
          </button>
          ${Array.from(counts, ([id, count]) => html`
            <button type="button" key=${id} data-provider=${id}
              aria-pressed=${!!filters.services?.includes(id)} onClick=${() => patch({ services: [id] })}>
              <${ServiceMark} id=${id} label=${services.get(id)} />
              ${services.get(id)} <small>${count.toLocaleString()}</small>
            </button>`)}
        </nav>`}
      <div className="ct-notice">
        ${preferences && directWebhook && visibility !== 'all' && html`
          <span role="status">이 링크를 보는 동안 웹훅을 모두 표시합니다.</span>`}
        ${preferences && !directWebhook && !linked && (messagesOnly || canMatchChannels) && html`
          <button type="button" className="ct-messages" aria-pressed=${messagesOnly}
            title="메신저에서 주고받은 기록과 채널 관찰만 표시합니다."
            onClick=${() => patch({ messagesOnly: messagesOnly ? undefined : true })}>
            <${MessagesSquare} size=${15} aria-hidden="true" />대화만
            ${messagesOnly && html`<${X} size=${14} aria-hidden="true" />`}
          </button>
          ${shownIncoming !== null && html`
            <span className="ct-message-counts">${later.flow ? flows[later.flow] + ' ' + results.length.toLocaleString() + '건'
              : '수신 ' + shownIncoming.toLocaleString() + '건 · 발신 ' + (results.length - shownIncoming).toLocaleString() + '건'}</span>`}`}
        ${preferences && !directWebhook && !linked && !messagesOnly && html`
          <div className="ct-webhook-filter">
          <label className="ct-webhook-mode" data-pinned="true" data-quiet=${preferences.view.webhooks !== 'all'}
            title="표시할 기록만 고릅니다. 웹훅 수신·발신과 트리거는 계속 동작합니다.">
            <${Webhook} size=${14} aria-hidden="true" />
            <select value=${preferences.view.webhooks} aria-label="웹훅 표시"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const webhooks = input(e)
                if (webhooks === 'all' || webhooks === 'problems' || webhooks === 'hidden') showWebhooks(webhooks)
              }}>
              <option value="all">웹훅 모두</option>
              <option value="problems">웹훅 문제만</option>
              <option value="hidden">웹훅 숨김</option>
            </select>
          </label>
          <button type="button" aria-label=${visibility === 'problems' ? '웹훅 모두 보기' : '웹훅 문제만'}
            onClick=${() => showWebhooks(visibility === 'problems' ? 'all' : 'problems')}>
            ${visibility === 'problems' ? '모두 보기' : '문제만'}
          </button>
          </div>`}
        ${hasEventTimes && !linked && !messagesOnly && html`
          <label className="ct-webhook-mode" data-quiet=${timeBasis === 'occurred'}
            title="불러온 CloudEvents의 정렬, 날짜, 시간대 필터에 적용합니다. 발생 시각이 없으면 수신 시각을 씁니다.">
            <${Clock3} size=${14} aria-hidden="true" />
            <select value=${timeBasis} aria-label="이벤트 시간 기준"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const clock = input(e) === 'occurred' ? 'occurred' : 'received'
                setTimeBasis(clock)
                preferences?.update({ clock })
                returnToStart()
              }}>
              <option value="received">수신 시각</option>
              <option value="occurred">발생 시각</option>
            </select>
          </label>`}
        ${hasEventTimes && !messagesOnly && timeBasis === 'occurred' && html`<span>불러온 이벤트 기준 · 발생 시각이 없으면 수신 시각을 사용합니다.</span>`}
        ${preferences && directPatch && preferences.view.patches !== 'all' && html`
          <span role="status">이 링크를 보는 동안 Patchbay를 모두 표시합니다.</span>`}
        ${preferences && !personal && !directPatch && !messagesOnly && html`
          <label className="ct-webhook-mode" data-pinned=${hidePatches} data-quiet=${hidePatches}
            title="표시할 기록만 고릅니다. 패치 케이블은 계속 신호를 전합니다.">
            <${Cable} size=${14} aria-hidden="true" />
            <select value=${preferences.view.patches} aria-label="Patchbay 표시"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const patches = input(e)
                if (patches === 'all' || patches === 'hidden') showPatches(patches)
              }}>
              <option value="all">Patchbay 모두</option>
              <option value="hidden">Patchbay 숨김${hidden.length > 0 ? ` · ${hidden.length.toLocaleString()}건` : ''}</option>
            </select>
          </label>`}
        ${preferences && !summaries && directTools && preferences.view.rawTools !== 'all' && html`
          <span role="status">이 링크를 보는 동안 원문 전용 호출을 모두 표시합니다.</span>`}
        ${preferences && !summaries && !directTools && !messagesOnly && html`
          <label className="ct-webhook-mode" data-quiet=${preferences.view.rawTools !== 'all'}
            title="표시할 기록만 고릅니다. 카드 템플릿이 없는 호출도 계속 기록됩니다.">
            <${FileCode2} size=${14} aria-hidden="true" />
            <select value=${preferences.view.rawTools} aria-label="원문 전용 호출 표시"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const rawTools = input(e)
                if (rawTools === 'all' || rawTools === 'hidden') showRawTools(rawTools)
              }}>
              <option value="all">원문 전용 모두</option>
              <option value="hidden">원문 전용 숨김${hiddenRawTools.length > 0 ? ` · ${hiddenRawTools.length.toLocaleString()}건` : ''}</option>
            </select>
          </label>`}
        ${preferences && decisions && directAsks && preferences.view.asks !== 'all' && html`
          <span role="status">이 링크를 보는 동안 AskUser를 모두 표시합니다.</span>`}
        ${preferences && decisions && !linked && !directAsks && !messagesOnly && html`
          <label className="ct-webhook-mode ct-ask-mode" data-pinned="true" data-quiet=${preferences.view.asks !== 'all'}
            title="표시할 기록만 고릅니다. 숨긴 질문도 계속 답을 기다립니다.">
            <${MessageCircleQuestion} size=${14} aria-hidden="true" />
            <select value=${preferences.view.asks} aria-label="AskUser 표시"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const asks = input(e)
                if (asks === 'all' || asks === 'unwithdrawn' || asks === 'hidden') showAsks(asks)
              }}>
              <option value="all">AskUser 모두</option>
              ${(['unwithdrawn', 'hidden'] as const).map(id => html`<option key=${id} value=${id}>
                ${askChoices[id] + (askView === id && hiddenAsks.length > 0 ? ` · ${hiddenAsks.length.toLocaleString()}건` : '')}</option>`)}
            </select>
          </label>`}
        ${decisions && !linked && !messagesOnly && (!filters.flow || filters.flow === 'decision') && html`
          <${DecisionCoverage} controls=${decisions} rows=${results} filters=${filters} sources=${sources}
            questionsHidden=${askView === 'hidden' || (askView === 'unwithdrawn' && filters.outcome === 'withdrawn')}
            onHistory=${() => {
              decisions.setIncludeEarlier(!decisions.includeEarlier)
              returnToStart()
            }}
            onReject=${() => patch({ outcome: filters.outcome === 'rejected' ? undefined : 'rejected' })} />`}
        ${!personal && !linked && !directWebhook
          ? html`<${SlackMentionChecks} checks=${slackMentionChecks} filters=${filters} refresh=${refreshReceipts} />` : null}
        ${notice}
        ${preferences?.saveFailed && html`<span role="status" className="ct-partial">이 기기에 보기 설정을 저장할 수 없습니다.</span>`}
      </div>
      ${reversedDates ? html`<p role="alert">종료일을 시작일과 같거나 더 늦게 선택하세요.</p>`
        : !results.length && !lines.length && (!linked || active) && html`<div className="ct-empty" role="status">
          ${webhookConflict ? html`
            ${webhookConflict}
            <button type="button" className="ct-next" onClick=${() => showWebhooks('all')}>웹훅 모두로 변경</button>`
            : hiddenMatches > 0 ? html`
              Patchbay 숨김 설정으로 일치하는 패치 기록 ${hiddenMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showPatches('all')}>Patchbay 모두로 변경</button>`
            : hiddenRawMatches > 0 ? html`
              원문 전용 숨김 설정으로 일치하는 템플릿 없는 호출 ${hiddenRawMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showRawTools('all')}>원문 전용 모두로 변경</button>`
            : hiddenAskMatches > 0 ? html`
              AskUser 표시 설정으로 일치하는 질문 ${hiddenAskMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showAsks('all')}>AskUser 모두로 변경</button>`
            : hiddenPatches > 0 && later === filters ? html`
              패치 활동은 Keeper별로 나뉘지 않습니다. 필터를 해제하면 ${hiddenPatches.toLocaleString()}건을 볼 수 있습니다.
              <button type="button" className="ct-next" onClick=${() => patch({ keepers: [] }, { stayOnLink: true })}>Keeper 필터 해제</button>`
            : recovery
              ? recovery.live ? '선택한 구독에서 아직 변경 알림을 받지 않았습니다.'
                : recovery.opening ? '서비스에서 구독을 확인하고 있습니다…'
                  : html`선택한 범위에 수신 중인 구독이 없습니다. 알림을 받으려면 계정을 선택하세요.
                      <button type="button" className="ct-next" aria-haspopup="dialog"
                        onClick=${() => setManagerOpen(true)}>구독 설정 열기</button>`
            : busy ? '외부 활동을 확인하고 있습니다…'
            : incomplete ? '조회가 불완전합니다. 위의 목록과 기록 상태를 확인하세요.'
              : failureSearch?.kind === 'failures' && !filters.query && !filters.tool && !filters.services?.length && !filters.scopes?.length
                ? '이 기간에 보관된 기록에서 현재 연결된 도구의 실패를 찾지 못했습니다.'
              : canPageReceipts ? '불러온 기록에 일치하는 활동이 없습니다. 이전 수발신 더 보기로 범위를 넓혀 보세요.'
              : gaps.length > 0 ? '불러온 기록에 일치하는 활동이 없습니다. 확인하지 못한 기록이 있습니다.'
                : active ? '불러온 기록에 일치하는 활동이 없습니다.' : '조회한 기록에 외부 활동이 없습니다.'}
        </div>`}
      ${outsideSource && html`<section className="ct-cited-outside"><strong>현재 필터 밖 원본</strong>
        ${renderEvent(outsideSource)}</section>`}
      ${origin && !loadedIds.has(origin) && html`<p role="status">원래 기록이 현재 조회 범위에서 벗어났습니다.</p>`}
      ${feed}
      <${QuestionBar} selection=${selection} shown=${shown} returnToChat=${origin ? () => {
        setCitation(null)
        selection.setOpen(true)
      } : undefined} />
    </div>
    <${TimelineQuestions} selection=${selection} view=${start} reveal=${reveal} loaded=${loadedIds} personal=${personal} />
    ${reading && readingId && html`<${OutputPanel} view=${start} item=${reading} readingId=${readingId} selection=${selection}
      previous=${readerIndex > 0 ? () => readItem(ordered[readerIndex - 1]!) : undefined}
      next=${readerIndex + 1 < ordered.length ? () => readItem(ordered[readerIndex + 1]!) : undefined}
      close=${closeReader}>${renderItem(reading, true)}<//>`}
    <//>
  `
}
