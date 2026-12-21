import {
  useDeferredValue, useEffect, useId, useLayoutEffect, useMemo, useRef, useState,
  type ChangeEvent, type KeyboardEvent as ReactKeyboardEvent, type ReactNode,
} from 'react'
import {
  BellRing, ChartColumn, Columns3, PanelsLeftBottom, PanelTopClose, PanelTopOpen, ListChecks, ArrowDownLeft, ArrowUpRight, ArrowDownWideNarrow, Cable, Check, ChevronDown, Clock3, FileCode2, Layers3, List, ListFilter, PanelsTopLeft, Search, Users, Webhook, Wrench, X,
} from 'lucide-react'
import { html } from '../../lib/html'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import type { ConnectorTimelineTarget } from '../../routes/paths'
import { changeRecovery, serviceKey, type ConnectorChanges } from './connector-change-feed'
import { ChangeManager } from './connector-change-panel'
import { flows, outcomes } from './connector-timeline-labels'
import { ServiceMark, TimelineEvent } from './connector-timeline-event'
import { repeatedCalls, streamItems, type TurnGroup } from './connector-timeline-turns'
import { ConversationRow, TurnRow } from './connector-timeline-turn'
import { WorkTimeline, useConnectorWork } from './connector-work-view'
import { ActivitySummaryPanel, periodLabel, type SummaryRange } from './activity-summary'
import { TimelineColumns, type ColumnMode, type TimeScale, type TimelineAccounts } from './connector-timeline-columns'
import { decisionStates } from './connector-decision-model'
import type { DecisionControls } from './connector-decision-read'
import type { ChannelSelection } from './connector-activity-read'
import { channels, isChannel, isTenantChannel, providerAliases, providers, type WebhookVisibility } from './external-activity'
import { recentRange, rememberedScope, type PatchVisibility, type RawToolVisibility, type TimelinePreferences } from './connector-timeline-preferences'
import { onEventClock, receiptRow, rowKeeper, timelineOptions, type TimelineOutcome, type TimelineCall, type TimelineRow, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { activityScope, connectionAccountScope, scopeGroups, webhookScope, type ActivityScope } from './connector-timeline-scope'
import { displayZone, HourPicker, HourSummary, hourLabel, scopeIndex, scopeName, ScopePicker } from './connector-timeline-facets'
import { useDeliverySummaries } from './connector-webhook-receipt'
import './connector-timeline.css'
import './connector-timeline-results.css'
import './connector-timeline-message.css'
import './connector-timeline-phone.css'
import './connector-timeline-ux.css'

function isPlainTimelineKeyCode(event: KeyboardEvent, code: string): boolean {
  return !event.defaultPrevented
    && !isImeComposing(event)
    && !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey
    && !isEditableTarget(event.target)
    && !document.querySelector('[role="dialog"][aria-modal="true"]')
    && event.code === code
}

function isInteractiveControl(target: EventTarget | null): boolean {
  return target instanceof Element
    && Boolean(target.closest('button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'))
}

const flowIcons = {
  in: ArrowDownLeft, out: ArrowUpRight, tool: Wrench, patch: Cable, decision: ListChecks, change: BellRing,
}
const choicesByFlow = (Object.keys(flows) as (keyof typeof flows)[])
  .map(id => ({ id, label: flows[id], Icon: flowIcons[id] }))

const dateLabel = new Intl.DateTimeFormat('ko-KR', { year: 'numeric', month: 'long', day: 'numeric', weekday: 'long' })
type RenderResult = (row: TimelineCall) => ReactNode
interface TimelineProps {
  readonly personal?: boolean
  readonly summaries?: boolean
  readonly accounts?: TimelineAccounts
  readonly changes?: ConnectorChanges
  readonly decisions?: DecisionControls
  readonly scopeSwitch?: (work?: ConnectorTimelineTarget) => ReactNode
  readonly onWorkTarget?: (work: ConnectorTimelineTarget) => void
  readonly target?: ConnectorTimelineTarget
  readonly preferences?: TimelinePreferences
  readonly directWebhook?: boolean
  readonly sources: readonly TimelineSource[]
  readonly rows: readonly TimelineRow[]
  readonly renderResult: RenderResult
  readonly busy?: boolean
  readonly incomplete?: boolean
  readonly moreReceipts?: boolean
  readonly sourcesReady?: boolean
  readonly notice?: ReactNode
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

function hasFilters(filters: TimelineFilters) {
  return !!(filters.query || filters.oldest || filters.tool || filters.flow || filters.keepers?.length
    || filters.services?.length || filters.scopes?.length || filters.from || filters.to
    || filters.hour !== undefined || filters.outcome || filters.period)
}

// Keep a link's exact selection visible while its first matching page is
// loading, and when it has no matches in the current history window.
function timelineEntry(target?: ConnectorTimelineTarget): { filters: TimelineFilters; scope?: ActivityScope } {
  switch (target?.kind) {
    case 'service': return { filters: { services: [target.service], keepers: target.keeper ? [target.keeper] : [] } }
    case 'tools': return { filters: { flow: 'tool', keepers: [target.keeper] } }
    case 'patch':
    case 'webhook': {
      const scope = target.kind === 'patch' ? activityScope('patch', target.id) : webhookScope(target.installation, target.binding)
      return { scope, filters: { scopes: [scope.key] } }
    }
    default: return { filters: empty }
  }
}

const receiptOutcomes = new Set<string>(['succeeded', 'failed', 'unsettled'] satisfies TimelineOutcome[])
const batch = 40

// A call opened before its turn folded keeps the turn open, so loading more
// rows never hides what the reader opened.
const turnOpen = (open: ReadonlySet<string>, group: TurnGroup) =>
  open.has(group.id) || group.rows.some(row => open.has(row.id))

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
  // Following a Task or Goal changes the selected item inside the same
  // view. Other links supply a new set of filters and start a fresh view.
  const [compact, changeMode] = useState(() => props.preferences?.view.compact ?? false)
  const setCompact = (next: boolean) => {
    changeMode(next)
    props.preferences?.update({ compact: next })
  }
  const key = props.target?.kind === 'task' || props.target?.kind === 'goal' ? 'work' : JSON.stringify(props.target)
  return html`<${TimelineView} key=${key} ...${props}
    compact=${compact} setCompact=${setCompact} />`
}

interface TimelineViewProps extends TimelineProps {
  readonly compact: boolean
  readonly setCompact: (compact: boolean) => void
}

function TimelineView({ target, sources, rows: initialRows, renderResult, notice, busy, incomplete, moreReceipts, sourcesReady,
  actions, onKeeper, onService, onSelection, onFilter, onResetTarget, compact, setCompact,
  preferences, directWebhook, personal, summaries, decisions, changes, scopeSwitch, onWorkTarget, accounts }: TimelineViewProps) {
  const [mode, setMode] = useState<ColumnMode | 'stream'>(() => {
    const saved = preferences?.view.columns
    return saved === 'runtime' && personal ? 'keeper' : saved ?? 'stream'
  })
  const [managerOpen, setManagerOpen] = useState(false)
  const linked = target?.kind === 'receipt'
  const workLink = target?.kind === 'task' || target?.kind === 'goal'
  const [byWork, setByWork] = useState(() => workLink || (!target && !!preferences?.view.work))
  const [scale, setScale] = useState<TimeScale>(() => preferences?.view.scale ?? 'minute')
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
  // A patch or tools link shows its own records whatever the saved choice.
  const directPatch = target?.kind === 'patch'
  const directTools = target?.kind === 'tools'
  const hidePatches = preferences?.view.patches === 'hidden' && !directPatch
  const hideRawTools = !summaries && preferences?.view.rawTools === 'hidden' && !directTools
  const { rows, hidden, hiddenRawTools } = useMemo(() => {
    if (!hidePatches && !hideRawTools) return { rows: received, hidden: [], hiddenRawTools: [] }
    const visible: TimelineRow[] = []
    const hiddenPatchRows: TimelineRow[] = []
    const hiddenRawRows: TimelineRow[] = []
    for (const row of received) {
      if (hidePatches && row.flow === 'patch') hiddenPatchRows.push(row)
      else if (hideRawTools && row.flow === 'tool' && !row.operationKey) hiddenRawRows.push(row)
      else visible.push(row)
    }
    return { rows: visible, hidden: hiddenPatchRows, hiddenRawTools: hiddenRawRows }
  }, [received, hidePatches, hideRawTools])
  const [filters, setFilters] = useState<TimelineFilters>(() => {
    if (target) return entry.filters
    // Returning from a link remounts this view without reading storage again.
    const saved = preferences?.view.filters ?? empty
    return saved.recentDays ? { ...saved, ...recentRange(saved.recentDays) } : saved
  })
  // Compact 1-line header is the default on both desktop and phone unless a
  // link, an active filter without explicit preference, or the user opened the
  // full multi-facet bar. Explicit user toggles persist in preferences.
  const [focused, setFocusedState] = useState(() => {
    if (target || hasFilters(filters)) return false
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
  const [cursorIndex, setCursorIndex] = useState(-1)
  const [expanded, toggleRow, setExpanded] = useExpandedRows()
  const toggleTurn = (group: TurnGroup) => setExpanded(prev => {
    const next = new Set(prev)
    if (!turnOpen(prev, group)) return next.add(group.id)
    next.delete(group.id)
    for (const row of group.rows) next.delete(row.id)
    return next
  })
  const [openReceipts, toggleReceipt, setOpenReceipts] = useExpandedRows()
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
    pendingScroll.current = true
    setLimit(batch)
    setCursorIndex(-1)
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
  }, [filters, panel, timeBasis, preferences?.view.webhooks, preferences?.view.patches, preferences?.view.rawTools])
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
      ...values,
    }
    // Removing the last chip returns to the saved view. Revealing hidden
    // patches must stay on the link even if the Keeper was its only filter.
    // Only the explicit reset button clears the saved filters.
    if (target && !workLink && !stayOnLink && onResetTarget && !hasFilters(updated)) {
      onResetTarget()
      return
    }
    setFilters(updated)
    if (!target && !('query' in values)) preferences?.update({ filters: updated })
    returnToStart()
  }
  const reset = () => {
    setBeforeWaiting(null)
    setFilters(empty)
    if (!workLink) preferences?.update({ filters: empty })
    returnToStart()
    close()
    if (target && !workLink) onResetTarget?.()
  }
  const recent = (days: 1 | 7 | 30) => {
    patch(recentRange(days))
    close()
  }
  useEffect(() => {
    if (!panel) return
    const outside = (e: Event) => { if (!bar.current?.contains(e.target as Node)) close() }
    const escape = (e: KeyboardEvent) => {
      if (!isDismissEscape(e)) return
      e.preventDefault()
      close()
      returnTo.current?.focus()
    }
    document.addEventListener('keydown', escape)
    document.addEventListener('pointerdown', outside)
    document.addEventListener('focusin', outside)
    return () => {
      document.removeEventListener('keydown', escape)
      document.removeEventListener('pointerdown', outside)
      document.removeEventListener('focusin', outside)
    }
  }, [panel])
  const { services, switches, keeperNames } = useMemo(() => {
    const list = new Map<string, string>()
    const switches = new Map<string, TimelineSource['connections']>()
    for (const source of sources) {
      switches.set(source.name, source.connections)
      for (const c of source.connections) list.set(c.providerId, c.providerLabel)
    }
    const names = new Set(switches.keys())
    // Labels also cover hidden patch rows, so a selected Patchbay chip keeps its name.
    for (const row of received) {
      if (row.flow === 'tool') continue
      const keeper = rowKeeper(row)
      if (keeper !== null) names.add(keeper)
      const { providerId, providerLabel } = row.connection
      if (!list.has(providerId)) list.set(providerId, providerLabel)
    }
    return { services: list, switches, keeperNames: [...names] }
  }, [sources, received])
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
  const visibility = preferences?.view.webhooks
  const columnSelection = useMemo(() => ({ later, timeBasis, visibility, hidePatches, hideRawTools }),
    [later, timeBasis, visibility, hidePatches, hideRawTools])
  const scopes = useMemo(() => {
    const index = scopeIndex(rows)
    if (entry.scope && !index.has(entry.scope.key)) index.set(entry.scope.key, { scope: entry.scope, count: 0 })
    return index
  }, [rows, entry])
  const { results, counts, tools, total, directions, hours, hiddenPatches } = useMemo(() => timelineOptions(rows, later, accounts?.personal), [rows, later, accounts?.personal])
  // Run the same filters over the hidden rows. Whatever selects them (the patch
  // flow, the Patchbay service, a patch scope or a patch-only outcome), a match
  // means the saved choice, not the history, emptied the list.
  const hiddenScopes = useMemo(() => scopeIndex(hidden), [hidden])
  const hiddenRawScopes = useMemo(() => scopeIndex(hiddenRawTools), [hiddenRawTools])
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
  const work = useConnectorWork(byWork && !beforeWaiting, results, target, workLink ? onWorkTarget : undefined, busy)
  const matching = work.rows
  const selectionKey = work.active ? work.choice?.key : null
  const shown = useMemo(() => matching.slice(0, limit), [matching, limit])
  // The one-column list shows a turn's calls behind one line; columns keep
  // every call in its own cell so a column stays a column.
  // A direct receipt link always keeps its target at the top level.
  const items = useMemo(() => mode === 'stream' ? streamItems(shown, !linked) : null, [mode, shown, linked])
  const repeats = useMemo(() => repeatedCalls(matching), [matching])
  const folded = useMemo(() => new Set(items?.flatMap(item =>
    item.kind === 'turn' && !turnOpen(expanded, item) ? item.rows.map(row => row.id) : []) ?? []), [items, expanded])
  useLayoutEffect(() => setLimit(batch), [selectionKey])
  const remaining = matching.length - shown.length
  const navCount = mode === 'stream' ? (items?.length ?? 0) : shown.length
  useEffect(() => {
    if (cursorIndex < 0) return
    const node = start.current?.querySelector<HTMLElement>(`[data-ct-nav-index="${cursorIndex}"]`)
    node?.scrollIntoView?.({ block: 'nearest' })
  }, [cursorIndex, navCount])
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (isEditableTarget(event.target)) return
      if (document.querySelector('[role="dialog"][aria-modal="true"]')) return

      // Alt+ArrowUp / Alt+ArrowDown jumps between sticky day headers.
      if (event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey
        && (event.key === 'ArrowDown' || event.key === 'ArrowUp')) {
        const headers = Array.from(start.current?.querySelectorAll<HTMLElement>('.ct-day') ?? [])
        if (headers.length === 0) return
        event.preventDefault()
        const pane = start.current?.closest('.ct-pane')
        const anchorTop = pane ? pane.getBoundingClientRect().top : 0
        const forward = event.key === 'ArrowDown'
        const targetDay = forward
          ? headers.find((el) => el.getBoundingClientRect().top > anchorTop + 4) ?? headers[headers.length - 1]
          : [...headers].reverse().find((el) => el.getBoundingClientRect().top < anchorTop - 4) ?? headers[0]
        targetDay?.scrollIntoView?.({ block: 'start' })
        return
      }

      if (isPlainTimelineKeyCode(event, 'KeyF')) {
        event.preventDefault()
        setFocused(!focused)
        close()
        return
      }

      if (navCount === 0) return

      if (isPlainTimelineKeyCode(event, 'KeyJ') || isPlainTimelineKeyCode(event, 'ArrowDown')) {
        event.preventDefault()
        const nextIdx = Math.min(navCount - 1, cursorIndex + 1)
        setCursorIndex(nextIdx)
        if (remaining > 0 && nextIdx >= navCount - 3) {
          setLimit((n) => n + batch)
        }
        return
      }

      if (isPlainTimelineKeyCode(event, 'KeyK') || isPlainTimelineKeyCode(event, 'ArrowUp')) {
        event.preventDefault()
        setCursorIndex((prev) => (prev <= 0 ? 0 : prev - 1))
        return
      }

      if (isPlainTimelineKeyCode(event, 'Home')) {
        event.preventDefault()
        setCursorIndex(0)
        return
      }

      if (isPlainTimelineKeyCode(event, 'End')) {
        event.preventDefault()
        const endIdx = navCount - 1
        setCursorIndex(endIdx)
        if (remaining > 0) setLimit((n) => n + batch)
        return
      }

      if ((event.key === ' ' || event.key === 'Enter')
        && !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey
        && cursorIndex >= 0 && cursorIndex < navCount
        && !isInteractiveControl(event.target)) {
        event.preventDefault()
        if (mode === 'stream' && items) {
          const entryItem = items[cursorIndex]
          if (!entryItem) return
          if (entryItem.kind === 'chat') toggleRow(entryItem.id)
          else if (entryItem.kind === 'turn') toggleTurn(entryItem)
          else if (entryItem.row.flow === 'in') toggleReceipt(entryItem.row.id)
          else toggleRow(entryItem.row.id)
        } else {
          const row = shown[cursorIndex]
          if (!row) return
          if (row.flow === 'in') toggleReceipt(row.id)
          else toggleRow(row.id)
        }
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [focused, navCount, remaining, cursorIndex, mode, items, shown])
  useEffect(() => {
    if (!openReceipts.size) return
    const visible = new Set(shown.map(row => row.id))
    const kept = [...openReceipts].filter(id => visible.has(id))
    if (kept.length !== openReceipts.size) setOpenReceipts(new Set(kept))
  }, [shown, openReceipts, setOpenReceipts])
  const lastChoice = useRef<{ later: TimelineFilters; timeBasis: typeof timeBasis; group?: string | null; compact: boolean; expanded: ReadonlySet<string> } | null>(null)
  useEffect(() => {
    const prior = lastChoice.current
    if (!onFilter || (prior?.later === later && prior.timeBasis === timeBasis && prior.group === selectionKey && prior.compact === compact && prior.expanded === expanded)) return
    // A route change remounts this list but keeps the result reader. Hand it
    // the first matching rows once, without cancelling on each arriving page.
    const visible = shown.filter((row): row is TimelineCall =>
      row.flow === 'tool' && !row.summary && !folded.has(row.id) && (!compact || expanded.has(row.id)))
    if (!prior && busy && !visible.length) return
    lastChoice.current = { later, timeBasis, group: selectionKey, compact, expanded }
    onFilter(visible)
  }, [later, timeBasis, compact, expanded, shown, folded, onFilter, busy, selectionKey])
  useEffect(() => {
    if (remaining <= 0 || !next.current || typeof IntersectionObserver !== 'function') return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) setLimit(n => n + batch)
    }, { rootMargin: '360px 0px' })
    observer.observe(next.current)
    return () => observer.disconnect()
  }, [remaining, limit, mode, selectionKey])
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
  const serviceLabel = (id: string) => services.get(id) ?? (Object.hasOwn(providers, id) ? providers[id as keyof typeof providers] : id)
  const optionIds = panel === 'keepers' ? keeperNames : panel === 'services' ? Array.from(services.keys()) : []
  if (panel === 'services' && (moreReceipts || filters.services?.some(isChannel))) {
    for (const id of channels) if (!services.has(id)) optionIds.push(id)
  }
  const choices = optionIds.filter(id => {
    const label = panel === 'services'
      ? serviceLabel(id) + (isChannel(id) ? ' ' + providerAliases[id] : '')
      : accounts?.personal.get(id) ?? ''
    return (id + ' ' + label).toLowerCase().includes(needle.trim().toLowerCase())
  })
  const selected = panel === 'keepers' ? filters.keepers : filters.services
  const hasDates = !!(filters.from || filters.to)
  const hasHour = filters.hour !== undefined
  const pickedScopes = (filters.scopes ?? []).map((key, index) => {
    const scope = (scopes.get(key) ?? hiddenScopes.get(key) ?? hiddenRawScopes.get(key))?.scope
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
  const canMatchReceipts = (!filters.flow || filters.flow === 'in' || filters.flow === 'out')
    && (!filters.tool || filters.tool.startsWith('receipt:'))
    && (!filters.outcome || receiptOutcomes.has(filters.outcome))
  const webhookOperation = filters.tool?.startsWith('receipt:webhook_')
  const canMatchChannels = canMatchReceipts && !webhookOperation
    && (!filters.services?.length || filters.services.some(isChannel))
    && (!pickedScopes.length || pickedScopes.some(s => s.channel
      && (!filters.services?.length || filters.services.includes(s.channel))))
  const canMatchWebhooks = canMatchReceipts && (!filters.tool || webhookOperation)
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
    onSelection?.({ keepers: filters.keepers, services: filters.services, period: filters.period }, channelSelection)
  }, [filters.keepers, filters.services, filters.period, channelSelection, onSelection])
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
  const reversedDates = filters.from && filters.to && filters.from > filters.to
  const active = hasFilters(filters)
  const renderEvent = (row: TimelineRow, playing = false) => html`<${TimelineEvent} key=${row.id} row=${row} playing=${playing}
    selected=${linked && (row.flow === 'in' || row.flow === 'out') && target.id === row.receipt.id}
    names=${accounts?.personal} services=${services} decisions=${decisions} personal=${personal} compact=${compact}
    state=${row.flow === 'tool' ? switches.get(row.entry.keeper)?.find(c => c.providerId === row.connection.providerId)?.state : undefined}
    renderResult=${renderResult} patch=${patch} onKeeper=${onKeeper} onService=${onService}
    byOccurrence=${timeBasis === 'occurred'} remember=${remember} inKeeperColumn=${mode === 'keeper'}
    open=${row.flow === 'in' ? openReceipts.has(row.id) : expanded.has(row.id)}
    toggle=${row.flow === 'in' ? toggleReceipt : toggleRow} />`
  const more = remaining > 0 && html`<button type="button" className="ct-next" ref=${next} onClick=${() => setLimit(n => n + batch)}>
    더 보기 · ${remaining}건 남음
  </button>`
  const feed = mode !== 'stream' && shown.length > 0 ? html`
        <${TimelineColumns} rows=${shown} mode=${mode} scale=${scale} accounts=${accounts} workKey=${selectionKey}
          selection=${columnSelection} all=${matching} revealThrough=${(index: number) => setLimit(n => Math.max(n, index + 1))}
          onKeeper=${(name: string) => patch({ keepers: [name] })}
          onProvider=${(id: string) => patch({ services: [id] })} render=${renderEvent} more=${more}
          mark=${(id: string, label: string) => html`<${ServiceMark} id=${id} label=${label} />`} />
      ` : html`
        <div className=${work.active ? 'ct-work-stream' : 'ct-stream'}>
        <div className="ct-list">
          ${(items ?? []).map((item, i) => {
            const lead = item.kind === 'row' ? item.row : item.rows[0]
            const before = items?.[i - 1]
            const previous = before && (before.kind === 'row' ? before.row : before.rows[0])
            return html`<div key=${item.kind === 'row' ? item.row.id : item.id}>
              ${(!previous || previous.day !== lead.day) && html`<h3 className="ct-day">
                ${lead.instant ? dateLabel.format(lead.instant) : '시각 미기록'}
                ${lead.instant && html`<small>${displayZone}</small>`}
              </h3>`}
              <div
                data-ct-nav-index=${i}
                data-kbd-cursor=${cursorIndex === i ? 'true' : undefined}>
                ${item.kind === 'row' ? renderEvent(item.row) : item.kind === 'chat' ? html`
                  <${ConversationRow} group=${item} open=${expanded.has(item.id)}
                    toggle=${() => toggleRow(item.id)} render=${renderEvent} />
                ` : html`<${TurnRow} group=${item} names=${accounts?.personal}
                  repeats=${repeats} open=${turnOpen(expanded, item)} toggle=${() => toggleTurn(item)}>
                  ${item.rows.map(row => renderEvent(row))}
                <//>`}
              </div>
            </div>`
          })}
        </div>
        ${more}
        </div>
      `
  return html`
    <div className="ct-view" data-work=${work.active} data-focused=${focused} data-layout=${mode} data-more=${moreFilters} data-compact=${compact} ref=${start}>
      <div className="ct-controls" ref=${bar}>
        <div className="ct-title">
          <h2><${Clock3} size=${20} aria-hidden="true" />${linked ? '수발신 기록' : '커넥터 타임라인'}</h2>
          <span className="ct-count" aria-live="polite">${results.length.toLocaleString()}건</span>
          ${scopeSwitch?.(work.active ? work.link : workLink ? target : undefined)}
          ${!linked && !beforeWaiting && html`<button type="button" className="ct-by-work" aria-pressed=${work.active}
            title=${workLink ? '내 보기로' : '작업별 보기'}
            onClick=${() => {
              if (workLink && work.active) { onResetTarget?.(); return }
              setByWork(!work.active)
              if (!target) preferences?.update({ work: !work.active })
              close()
              returnToStart()
            }}>
            <${PanelsLeftBottom} size=${15} aria-hidden="true" />${workLink ? '내 보기로' : '작업별 보기'}
          </button>`}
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
            <button type="button" aria-label="전체 활동" aria-pressed=${!filters.flow} onClick=${() => patch({ flow: undefined })}>
              전체 <small>${Object.values(directions).reduce((sum, n) => sum + n, 0).toLocaleString()}</small>
            </button>
            ${choicesByFlow.filter(({ id }) => linked ? id === 'in' || id === 'out'
              : !personal || (id !== 'patch' && id !== 'change')).map(({ id, label, Icon }) => html`
              <button type="button" key=${id} aria-label=${label} aria-pressed=${filters.flow === id}
                onClick=${() => patch({ flow: filters.flow === id ? undefined : id })}>
                <${Icon} size=${15} aria-hidden="true" />
                ${id === 'change' || id === 'tool' ? html`
                  <span className="ct-flow-full">${label}</span><span className="ct-flow-short">${id === 'change' ? '알림' : '도구'}</span>` : label}
                <small>${directions[id].toLocaleString()}</small>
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
                setMode(columns)
                preferences?.update({ columns })
              }}>
                <option value="stream">한 열</option>
                <option value="keeper">Keeper별</option>
                <option value="account">계정별</option>
                <option value="service">서비스별</option>
                ${!personal && html`<option value="runtime">실행 계정별</option>`}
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
          </div>
          ${!linked && html`<div className="ct-density" role="group" aria-label="타임라인 표시 방식">
            <button type="button" aria-pressed=${!compact} onClick=${() => setCompact(false)}>
              <${PanelsTopLeft} size=${14} aria-hidden="true" /> 상세
            </button>
            <button type="button" aria-pressed=${compact} onClick=${() => setCompact(true)}>
              <${List} size=${15} aria-hidden="true" /> 목록
            </button>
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
              ${Object.entries(outcomes).filter(([id]) => linked ? receiptOutcomes.has(id) : !personal || id !== 'observed').map(([id, name]) => html`<option key=${id} value=${id}>${name}</option>`)}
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
              <input type="search" aria-label="필터 내 검색" value=${needle} placeholder=${panel === 'keepers' ? 'Keeper 찾기' : panel === 'scopes' ? '워크스페이스, 프로젝트, 패치, Task 찾기' : '서비스 찾기'}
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
            ${filters.period && chip('period', periodLabel(filters.period), () => patch({ period: undefined }))}
            ${filters.outcome && chip('outcome', outcomes[filters.outcome], () => patch({ outcome: undefined }))}
            ${target && !workLink && onResetTarget && html`<button type="button" onClick=${onResetTarget}>내 보기로</button>`}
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
        ${preferences && !directWebhook && html`
          <label className="ct-webhook-mode" data-quiet=${preferences.view.webhooks !== 'all'}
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
          </label>`}
        ${hasEventTimes && !linked && html`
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
        ${hasEventTimes && timeBasis === 'occurred' && html`<span>불러온 이벤트 기준 · 발생 시각이 없으면 수신 시각을 사용합니다.</span>`}
        ${preferences && directPatch && preferences.view.patches !== 'all' && html`
          <span role="status">이 링크를 보는 동안 패치베이를 모두 표시합니다.</span>`}
        ${preferences && !personal && !directPatch && html`
          <label className="ct-webhook-mode" data-quiet=${preferences.view.patches !== 'all'}
            title="표시할 기록만 고릅니다. 패치 케이블은 계속 신호를 전합니다.">
            <${Cable} size=${14} aria-hidden="true" />
            <select value=${preferences.view.patches} aria-label="패치베이 표시"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const patches = input(e)
                if (patches === 'all' || patches === 'hidden') showPatches(patches)
              }}>
              <option value="all">패치베이 모두</option>
              <option value="hidden">패치베이 숨김${hidden.length > 0 ? ` · ${hidden.length.toLocaleString()}건` : ''}</option>
            </select>
          </label>`}
        ${preferences && !summaries && directTools && preferences.view.rawTools !== 'all' && html`
          <span role="status">이 링크를 보는 동안 원문 전용 호출을 모두 표시합니다.</span>`}
        ${preferences && !summaries && !directTools && html`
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
        ${notice}
        ${preferences?.saveFailed && html`<span role="status" className="ct-partial">이 기기에 보기 설정을 저장할 수 없습니다.</span>`}
      </div>
      ${reversedDates ? html`<p role="alert">종료일을 시작일과 같거나 더 늦게 선택하세요.</p>`
        : !results.length && (!linked || active) && html`<div className="ct-empty" role="status">
          ${webhookConflict ? html`
            ${webhookConflict}
            <button type="button" className="ct-next" onClick=${() => showWebhooks('all')}>웹훅 모두로 변경</button>`
            : hiddenMatches > 0 ? html`
              패치베이 숨김 설정으로 일치하는 패치 기록 ${hiddenMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showPatches('all')}>패치베이 모두로 변경</button>`
            : hiddenRawMatches > 0 ? html`
              원문 전용 숨김 설정으로 일치하는 템플릿 없는 호출 ${hiddenRawMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showRawTools('all')}>원문 전용 모두로 변경</button>`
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
              : canPageReceipts ? '불러온 기록에 일치하는 활동이 없습니다. 이전 수발신 더 보기로 범위를 넓혀 보세요.'
                : active ? '불러온 기록에 일치하는 활동이 없습니다.' : '조회한 기록에 외부 활동이 없습니다.'}
        </div>`}
      ${work.active && results.length ? html`
        <${WorkTimeline} work=${work} names=${accounts?.personal} personal=${personal}>${feed}<//>` : feed}
    </div>
  `
}
