import {
  memo, useDeferredValue, useEffect, useId, useLayoutEffect, useMemo, useRef, useState,
  type ChangeEvent, type ReactNode,
} from 'react'
import {
  MessageCircleQuestion, ShieldCheck, ListChecks, ArrowDownLeft, ArrowUpRight, ArrowDownWideNarrow, Cable, Check, ChevronDown, Clock3, Copy, FileCode2, Layers3, List, ListFilter, PanelsTopLeft, Search, Settings2, Users, Webhook, Wrench, X,
} from 'lucide-react'
import { html } from '../../lib/html'
import { addonSettingsPath, entityPath, keeperToolsPath, patchbayPath, ROUTE, settingsConnectorsPath, type ConnectorTimelineTarget } from '../../routes/paths'
import { isOperatorKeeper } from './keeper-access'
import { DecisionPanel } from './connector-decision-panel'
import { decisionStates } from './connector-decision-model'
import type { DecisionControls } from './connector-decision-read'
import { IdentityMark } from '../../components/common/identity-mark'
import {
  ACTIVITY_DETAIL_LABELS,
  fetchWebhookReceipt, providers,
  type WebhookReceiptEvidence, type WebhookVisibility,
} from './external-activity'
import { recentRange, rememberedScope, type PatchVisibility, type RawToolVisibility, type TimelinePreferences } from './connector-timeline-preferences'
import { receiptStatus, rowKeeper, timelineOptions, type TimelineOutcome, type TimelineCall, type TimelineRow, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { activityScope, scopeGroups, webhookScope, type ActivityScope } from './connector-timeline-scope'
import { displayZone, HourPicker, HourSummary, hourLabel, scopeIcons, scopeIndex, scopeName, ScopePicker } from './connector-timeline-facets'
import { formatPayloadPreview, WebhookOutput } from './connector-webhook-output'
import './connector-timeline.css'

const outcomes = {
  ...decisionStates,
  succeeded: '완료', failed: '실패', deferred: '보류', unsettled: '미확정', malformed: '상태 확인 불가',
  signal: '마지막 신호', pending: 'Keeper 큐에 남음', attention: '전하지 않음',
} satisfies Record<TimelineOutcome, string>

const choicesByFlow = [
  { id: 'in', label: '수신', Icon: ArrowDownLeft },
  { id: 'out', label: '발신', Icon: ArrowUpRight },
  { id: 'tool', label: '도구 호출', Icon: Wrench },
  { id: 'patch', label: '패치', Icon: Cable },
  { id: 'decision', label: '결정', Icon: ListChecks },
] as const

function ServiceMark({ id, label }: { id: string; label: string }) {
  if (id === 'masc-ask') return html`<${MessageCircleQuestion} size=${18} aria-hidden="true" />`
  if (id === 'masc-approval' || id === 'masc-gate') return html`<${ShieldCheck} size=${18} aria-hidden="true" />`
  if (id === 'patchbay') return html`<${Cable} size=${18} aria-hidden="true" />`
  return id === 'webhook' ? html`<${Webhook} size=${18} aria-hidden="true" />`
    : html`<${IdentityMark} providerId=${id} providerLabel=${label} />`
}

const dateLabel = new Intl.DateTimeFormat('ko-KR', { year: 'numeric', month: 'long', day: 'numeric', weekday: 'long' })
const clock = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' })
type RenderResult = (row: TimelineCall) => ReactNode
interface TimelineProps {
  readonly personal?: boolean
  readonly decisions?: DecisionControls
  readonly scopeSwitch?: ReactNode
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
  readonly onSelection?: (filters: TimelineFilters) => void
  readonly onFilter?: (rows: readonly TimelineCall[]) => void
}

// Mount the actual inspector only near the visible page. Once activated it
// remains mounted so scrolling past a table does not lose its sort or page.
const TimelineBody = memo(function TimelineBody({ row, renderResult }: {
  readonly row: TimelineCall
  readonly renderResult: RenderResult
}) {
  const node = useRef<HTMLDivElement>(null)
  const [seen, show] = useState(() => typeof IntersectionObserver !== 'function')
  useEffect(() => {
    if (seen || !node.current) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) show(true)
    }, { rootMargin: '420px 0px' })
    observer.observe(node.current)
    return () => observer.disconnect()
  }, [seen])
  return html`<div className="ct-content" ref=${node}>
    ${seen ? renderResult(row) : html`<button type="button" className="ct-reveal" onClick=${() => show(true)}>결과 보기</button>`}
  </div>`
})

const WebhookReceiptPanel = memo(function WebhookReceiptPanel({ receiptId }: { readonly receiptId: string }) {
  const [state, setState] = useState<
    | { readonly kind: 'loading' }
    | { readonly kind: 'loaded'; readonly data: WebhookReceiptEvidence }
    | { readonly kind: 'error'; readonly message: string }
  >({ kind: 'loading' })
  const [copied, setCopied] = useState(false)
  const copyTimerRef = useRef<number | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    setState({ kind: 'loading' })
    void fetchWebhookReceipt(receiptId, controller.signal).then(
      data => {
        if (!controller.signal.aborted && data !== null) setState({ kind: 'loaded', data })
      },
      err => {
        if (!controller.signal.aborted) {
          setState({ kind: 'error', message: err instanceof Error ? err.message : '원문을 불러오지 못했습니다.' })
        }
      },
    )
    return () => {
      controller.abort()
      if (copyTimerRef.current !== null) window.clearTimeout(copyTimerRef.current)
    }
  }, [receiptId])

  if (state.kind === 'loading') {
    return html`<div className="ct-receipt-body" role="status">서명된 Webhook 영수증 원문을 불러오는 중…</div>`
  }
  if (state.kind === 'error') {
    return html`<div className="ct-receipt-body ct-receipt-error" role="alert">${state.message}</div>`
  }
  const { data } = state
  const { full, preview } = formatPayloadPreview(data.payload)
  const copyPayload = () => {
    void navigator.clipboard?.writeText(full).then(
      () => {
        setCopied(true)
        if (copyTimerRef.current !== null) window.clearTimeout(copyTimerRef.current)
        copyTimerRef.current = window.setTimeout(() => setCopied(false), 1600)
      },
      () => {},
    )
  }
  return html`
    <div className="ct-receipt-body">
      <div className="ct-receipt-meta">
        <span>프로토콜 <code>${data.protocol}</code></span>
        <span>출력 포트 <code>out.${data.outputId}</code></span>
        <span>전달 ID <code>${data.deliveryId}</code></span>
        <span>SHA-256 <code>${data.bodySha256.slice(0, 12)}…</code></span>
        <button type="button" className="ct-receipt-copy" onClick=${copyPayload}>
          <${Copy} size=${13} aria-hidden="true" /> ${copied ? '복사됨' : 'JSON 복사'}
        </button>
      </div>
      <${WebhookOutput} evidence=${data} preview=${preview} className="ct-receipt-json" />
    </div>
  `
})

function toggle(items: readonly string[] = [], id: string) {
  return items.includes(id) ? items.filter(item => item !== id) : [...items, id]
}

type Panel = 'keepers' | 'services' | 'scopes' | 'date'
const empty: TimelineFilters = {}

function hasFilters(filters: TimelineFilters) {
  return !!(filters.query || filters.oldest || filters.tool || filters.flow || filters.keepers?.length
    || filters.services?.length || filters.scopes?.length || filters.from || filters.to
    || filters.hour !== undefined || filters.outcome)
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

const batch = 12

function useExpandedRows() {
  const [openRows, setOpenRows] = useState<ReadonlySet<string>>(() => new Set())
  const toggleRow = (id: string) => setOpenRows(prev => {
    const next = new Set(prev)
    if (next.has(id)) next.delete(id)
    else next.add(id)
    return next
  })
  return [openRows, toggleRow] as const
}

export function ConnectorTimeline(props: TimelineProps) {
  // A link changes the selection, never the display mode or expanded rows
  // of the previous target. Only the display mode survives the remount.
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

function TimelineView({ target, sources, rows: received, renderResult, notice, busy, incomplete, moreReceipts, sourcesReady,
  actions, onKeeper, onService, onSelection, onFilter, onResetTarget, compact, setCompact,
  preferences, directWebhook, personal, decisions, scopeSwitch }: TimelineViewProps) {
  const [entry] = useState(() => timelineEntry(target))
  // A patch or tools link shows its own records whatever the saved choice.
  const directPatch = target?.kind === 'patch'
  const directTools = target?.kind === 'tools'
  const hidePatches = preferences?.view.patches === 'hidden' && !directPatch
  const hideRawTools = preferences?.view.rawTools === 'hidden' && !directTools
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
  const [panel, setPanel] = useState<Panel | null>(null)
  const [needle, setNeedle] = useState('')
  const [limit, setLimit] = useState(batch)
  const [openReceipts, toggleReceipt] = useExpandedRows()
  const [openTools, toggleTool] = useExpandedRows()
  const [openDecisions, toggleDecision] = useExpandedRows()
  const [beforeWaiting, setBeforeWaiting] = useState<TimelineFilters | null>(null)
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
  const pendingScroll = useRef(false)
  const returnToStart = () => {
    pendingScroll.current = true
    setLimit(batch)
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
  }, [filters, panel, preferences?.view.webhooks, preferences?.view.patches, preferences?.view.rawTools])
  const patch = (values: TimelineFilters, { stayOnLink = false } = {}) => {
    setBeforeWaiting(null)
    const updated = {
      ...filters,
      ...('flow' in values && values.flow !== 'decision' && filters.outcome && Object.hasOwn(decisionStates, filters.outcome)
        ? { outcome: undefined } : {}),
      ...(values.services || 'flow' in values ? { tool: undefined } : {}),
      ...('from' in values || 'to' in values ? { recentDays: undefined } : {}),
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
    if (!target && !('query' in values)) preferences?.update({ filters: updated })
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
    const escape = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.isComposing) return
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
    const retained = (id: string) => id === linkedService.current || services.has(id)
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
  }, [sourcesReady, sources, services, keeperNames, filters, target, preferences])
  // Give the next history slot to the committed picker choice, even if the
  // list is still rendering. Only retire result reads once their rows leave.
  useLayoutEffect(() => {
    onSelection?.({ keepers: filters.keepers, services: filters.services })
  }, [filters.keepers, filters.services, onSelection])
  const later = useDeferredValue(filters)
  const scopes = useMemo(() => {
    const index = scopeIndex(rows)
    if (entry.scope && !index.has(entry.scope.key)) index.set(entry.scope.key, { scope: entry.scope, count: 0 })
    return index
  }, [rows, entry])
  const { results, counts, tools, total, directions, hours, hiddenPatches } = useMemo(() => timelineOptions(rows, later), [rows, later])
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
    return timelineOptions(hiddenRawTools, later).results.length
  }, [hiddenRawTools, later])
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
  const shown = useMemo(() => results.slice(0, limit), [results, limit])
  const lastChoice = useRef<{ later: TimelineFilters; compact: boolean; openTools: ReadonlySet<string> } | null>(null)
  useEffect(() => {
    const prior = lastChoice.current
    if (!onFilter || (prior?.later === later && prior.compact === compact && prior.openTools === openTools)) return
    // A route change remounts this list but keeps the result reader. Hand it
    // the first matching rows once, without cancelling on each arriving page.
    const visible = shown.filter((row): row is TimelineCall =>
      row.flow === 'tool' && !row.summary && (!compact || openTools.has(row.id)))
    if (!prior && busy && !visible.length) return
    lastChoice.current = { later, compact, openTools }
    onFilter(visible)
  }, [later, compact, openTools, shown, onFilter, busy])
  const remaining = results.length - shown.length
  useEffect(() => {
    if (remaining <= 0 || !next.current || typeof IntersectionObserver !== 'function') return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) setLimit(n => n + batch)
    }, { rootMargin: '360px 0px' })
    observer.observe(next.current)
    return () => observer.disconnect()
  }, [remaining, limit])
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
  const optionIds = panel === 'keepers' ? keeperNames : panel === 'services' ? Array.from(services.keys()) : []
  const choices = optionIds.filter(id =>
    (id + (panel === 'services' ? services.get(id) : '')).toLowerCase().includes(needle.trim().toLowerCase()))
  const selected = panel === 'keepers' ? filters.keepers : filters.services
  const hasDates = !!(filters.from || filters.to)
  const hasHour = filters.hour !== undefined
  const pickedScopes = (filters.scopes ?? []).map((key, index) => {
    const scope = (scopes.get(key) ?? hiddenScopes.get(key) ?? hiddenRawScopes.get(key))?.scope
    const { group, service } = scope ?? rememberedScope(key) ?? {}
    const channel = group === 'tenant' && (service === 'slack' || service === 'discord')
    const label = scope ? scopeName(scope, services) : `${group ? scopeGroups[group] : '범위'} · 목록 밖 ${index + 1}`
    return { key, label, channel, webhook: group === 'installation' || group === 'binding' }
  })
  const canMatchReceipts = filters.flow !== 'decision' && filters.flow !== 'tool' && filters.flow !== 'patch'
    && (!filters.tool || filters.tool.startsWith('receipt:'))
    && (!filters.outcome || ['succeeded', 'failed', 'unsettled'].includes(filters.outcome))
  const canPageReceipts = moreReceipts && canMatchReceipts
    && (!filters.services?.length || filters.services.some(id => Object.hasOwn(providers, id)))
    && (!pickedScopes.length || pickedScopes.some(s => s.channel || s.webhook))
  const onlyWebhooks = canMatchReceipts && !directWebhook
    && (!filters.tool || filters.tool.startsWith('receipt:webhook_'))
    && (!filters.services?.length || filters.services.includes('webhook'))
    && (!pickedScopes.length || pickedScopes.some(s => s.webhook))
    && (filters.services?.length === 1 || (pickedScopes.length > 0 && pickedScopes.every(s => s.webhook)))
  const visibility = preferences?.view.webhooks
  // Successful inbound receipts have their own operation. A rejection is a
  // separate operation and must remain selectable under the problems view.
  const successfulOnly = filters.outcome === 'succeeded' || filters.tool === 'receipt:webhook_in'
  const webhookConflict = !onlyWebhooks ? null
    : visibility === 'hidden' ? 'Webhook 숨김 설정으로 선택한 기록을 볼 수 없습니다.'
    : visibility === 'problems' && successfulOnly ? 'Webhook 문제만 표시하면 완료된 기록은 보이지 않습니다.'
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
  return html`
    <div className="ct-view" data-compact=${compact} ref=${start}>
      <div className="ct-controls" ref=${bar}>
        <div className="ct-title">
          <h2><${Clock3} size=${20} aria-hidden="true" />커넥터 타임라인</h2>
          <span className="ct-count" aria-live="polite">${results.length.toLocaleString()}건</span>
          ${scopeSwitch}
          ${decisions && (waiting > 0 || beforeWaiting) && html`
            <button className="ct-waiting" type="button" aria-pressed=${!!beforeWaiting} onClick=${() => {
              setFilters(beforeWaiting ?? { flow: 'decision', outcome: 'waiting' })
              setBeforeWaiting(beforeWaiting ? null : filters)
              returnToStart()
              close()
            }}>
              <${ListChecks} size=${15} aria-hidden="true" />${beforeWaiting ? '이전 보기' : '응답 대기'} <b>${waiting}</b>
            </button>`}
          <div className="ct-actions">${actions}</div>
        </div>
        <div className="ct-display">
          <div className="ct-flows" role="group" aria-label="활동 유형">
            <button type="button" aria-label="전체 활동" aria-pressed=${!filters.flow} onClick=${() => patch({ flow: undefined })}>
              전체 <small>${Object.values(directions).reduce((sum, n) => sum + n, 0).toLocaleString()}</small>
            </button>
            ${choicesByFlow.filter(({ id }) => !personal || id !== 'patch').map(({ id, label, Icon }) => html`
              <button type="button" key=${id} aria-label=${label} aria-pressed=${filters.flow === id}
                onClick=${() => patch({ flow: filters.flow === id ? undefined : id })}>
                <${Icon} size=${15} aria-hidden="true" />${label} <small>${directions[id].toLocaleString()}</small>
              </button>`)}
          </div>
          <${HourSummary} counts=${hours} selected=${filters.hour} open=${panel === 'date'} panelId=${panelId}
            toggle=${(button: HTMLButtonElement) => togglePanel('date', button)} />
          <div className="ct-density" role="group" aria-label="타임라인 표시 방식">
            <button type="button" aria-pressed=${!compact} onClick=${() => setCompact(false)}>
              <${PanelsTopLeft} size=${14} aria-hidden="true" /> 상세
            </button>
            <button type="button" aria-pressed=${compact} onClick=${() => setCompact(true)}>
              <${List} size=${15} aria-hidden="true" /> 목록
            </button>
          </div>
        </div>
        <div className="ct-options">
          <label className="ct-search">
            <${Search} size=${16} aria-hidden="true" />
            <input type="search" aria-label="Keeper, 서비스, 작업 검색" placeholder="서비스, 채널, 작업, 질문과 결정 검색"
              value=${filters.query ?? ''} onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ query: input(e) })} />
          </label>
          <button className="ct-more-filters" type="button" aria-controls=${optionsId}
            aria-expanded=${moreFilters} aria-label="필터" onClick=${() => { close(); setMoreFilters(!moreFilters) }}>
            <${ListFilter} size=${14} aria-hidden="true" />필터<${ChevronDown} size=${14} aria-hidden="true" />
          </button>
          <div id=${optionsId} className="ct-advanced" data-open=${moreFilters}>
            ${picker('keepers', 'Keeper', filters.keepers?.length ?? 0, Users)}
            ${picker('services', '서비스', filters.services?.length ?? 0, ListFilter)}
            ${picker('scopes', '범위', filters.scopes?.length ?? 0, Layers3)}
            ${picker('date', '기간', Number(hasDates) + Number(hasHour), Clock3)}
            <select aria-label="활동 상태" value=${filters.outcome ?? ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
              patch({ outcome: (input(e) || undefined) as TimelineOutcome | undefined })}>
              <option value="">모든 상태</option>
              ${Object.entries(outcomes).map(([id, name]) => html`<option key=${id} value=${id}>${name}</option>`)}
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
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setNeedle(input(e))} />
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
                <button key=${id} type="button" aria-pressed=${!!selected?.includes(id)}
                  onClick=${() => patch({ [panel]: toggle(selected, id) })}>
                  ${panel === 'services' && html`<${ServiceMark} id=${id} label=${services.get(id)} />`}
                  <bdi>${panel === 'keepers' ? id : services.get(id)}</bdi>
                  ${panel === 'services' && html`<small aria-hidden="true">${counts.get(id) ?? 0}</small>`}
                  ${selected?.includes(id) && html`<${Check} size=${15} aria-hidden="true" />`}
                </button>`)}
              ${choices.length === 0 && html`<span>일치하는 항목이 없습니다.</span>`}
            </div>
          `}
        </div>`}
        ${(active || target) && html`
          <div className="ct-picked">
            ${filters.keepers?.map(name => chip('keeper:' + name, name, () => patch({ keepers: toggle(filters.keepers, name) })))}
            ${filters.services?.map(id => chip('service:' + id, services.get(id) ?? (Object.hasOwn(providers, id) ? providers[id as keyof typeof providers] : id), () => patch({ services: toggle(filters.services, id) })))}
            ${pickedScopes.map(({ key, label }) =>
              chip('scope:' + key, label, () => patch({ scopes: toggle(filters.scopes, key) })))}
            ${filters.hour !== undefined && chip('hour', hourLabel(filters.hour), () => patch({ hour: undefined }))}
            ${filters.tool && chip('tool', tools.get(filters.tool) ?? filters.tool, () => patch({ tool: undefined }))}
            ${hasDates && chip('date', (filters.from || '처음') + ' – ' + (filters.to || '끝'), () => patch({ from: '', to: '' }))}
            ${filters.outcome && chip('outcome', outcomes[filters.outcome], () => patch({ outcome: undefined }))}
            ${target && onResetTarget && html`<button type="button" onClick=${onResetTarget}>내 보기로</button>`}
            <button type="button" className="ct-reset" onClick=${reset}>필터 초기화</button>
          </div>
        `}
      </div>
      ${counts.size > 1 && html`
        <nav className="ct-services" ref=${rail} aria-label="서비스별 활동">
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
          <span role="status">이 링크를 보는 동안 Webhook을 모두 표시합니다.</span>`}
        ${preferences && !directWebhook && html`
          <label className="ct-webhook-mode" data-quiet=${preferences.view.webhooks !== 'all'}
            title="표시할 기록만 고릅니다. Webhook 수신·발신과 트리거는 계속 동작합니다.">
            <${Webhook} size=${14} aria-hidden="true" />
            <select value=${preferences.view.webhooks} aria-label="Webhook 표시"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const webhooks = input(e)
                if (webhooks === 'all' || webhooks === 'problems' || webhooks === 'hidden') showWebhooks(webhooks)
              }}>
              <option value="all">Webhook 모두</option>
              <option value="problems">Webhook 문제만</option>
              <option value="hidden">Webhook 숨김</option>
            </select>
          </label>`}
        ${preferences && directPatch && preferences.view.patches !== 'all' && html`
          <span role="status">이 링크를 보는 동안 Patchbay를 모두 표시합니다.</span>`}
        ${preferences && !personal && !directPatch && html`
          <label className="ct-webhook-mode" data-quiet=${preferences.view.patches !== 'all'}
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
        ${preferences && directTools && preferences.view.rawTools !== 'all' && html`
          <span role="status">이 링크를 보는 동안 원문 전용 호출을 모두 표시합니다.</span>`}
        ${preferences && !directTools && html`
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
        : !shown.length && html`<div className="ct-empty" role="status">
          ${webhookConflict ? html`
            ${webhookConflict}
            <button type="button" className="ct-next" onClick=${() => showWebhooks('all')}>Webhook 모두로 변경</button>`
            : hiddenMatches > 0 ? html`
              Patchbay 숨김 설정으로 일치하는 패치 기록 ${hiddenMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showPatches('all')}>Patchbay 모두로 변경</button>`
            : hiddenRawMatches > 0 ? html`
              원문 전용 숨김 설정으로 일치하는 템플릿 없는 호출 ${hiddenRawMatches.toLocaleString()}건을 볼 수 없습니다.
              <button type="button" className="ct-next" onClick=${() => showRawTools('all')}>원문 전용 모두로 변경</button>`
            : hiddenPatches > 0 && later === filters ? html`
              패치 활동은 Keeper별로 나뉘지 않습니다. 필터를 해제하면 ${hiddenPatches.toLocaleString()}건을 볼 수 있습니다.
              <button type="button" className="ct-next" onClick=${() => patch({ keepers: [] }, { stayOnLink: true })}>Keeper 필터 해제</button>`
            : busy ? '외부 활동을 확인하고 있습니다…'
            : incomplete ? '조회가 불완전합니다. 위의 목록과 기록 상태를 확인하세요.'
              : canPageReceipts ? '불러온 기록에 일치하는 활동이 없습니다. 이전 수발신 더 보기로 범위를 넓혀 보세요.'
                : active ? '불러온 기록에 일치하는 활동이 없습니다.' : '조회한 기록에 외부 활동이 없습니다.'}
        </div>`}
      <div className="ct-list">
        ${shown.map((row, i) => {
          const { connection, instant, outcome } = row
          const keeper = rowKeeper(row)
          const receipt = row.flow === 'in' || row.flow === 'out' ? row.receipt : null
          const label = connection.providerLabel
          const settings = personal ? null : row.flow === 'tool' && isOperatorKeeper(row.source.ownership)
            ? keeperToolsPath(row.source.name, connection.providerId)
            : receipt && receipt.service !== 'webhook'
              ? settingsConnectorsPath({ connector: receipt.service, keeper: receipt.keeper }) : null
          const state = row.flow === 'tool'
            ? switches.get(row.entry.keeper)?.find(c => c.providerId === connection.providerId)?.state : null
          const status = receipt ? receiptStatus[receipt.state] : row.flow === 'patch' ? row.status
            : row.flow === 'decision' ? outcomes[outcome] : '호출 ' + outcomes[outcome]
          const day = instant ? dateLabel.format(instant) : '시각 미기록'
          const operation = row.operation
          return html`<div key=${row.id}>
            ${(i === 0 || shown[i - 1]?.day !== row.day) && html`<h3 className="ct-day">${day}
              ${instant && html`<small>${displayZone}</small>`}
            </h3>`}
            <article className="ct-row" data-flow=${row.flow} aria-label=${(row.flow === 'patch' ? row.patchId : keeper ?? '공용') + ' · ' + label + ' · ' + operation}>
              <div className="ct-line">
                <time dateTime=${instant?.toISOString()} title=${instant?.toISOString()}>${instant ? clock.format(instant) : '—'}</time>
                <button type="button" className="ct-service" data-provider=${connection.providerId} aria-label=${label + '만 보기'}
                  onClick=${() => patch({ services: [connection.providerId] })}>
                  <${ServiceMark} id=${connection.providerId} label=${label} /><bdi>${label}</bdi>
                </button>
                <span className="ct-operation" title=${row.flow === 'tool' ? row.entry.tool : undefined}>
                  ${receipt && html`<${row.flow === 'in' ? ArrowDownLeft : ArrowUpRight} size=${15} aria-hidden="true" />`}
                  ${receipt?.service === 'webhook'
                    ? html`<span className="sr-only">${operation}</span>` : operation}
                </span>
                ${row.flow === 'patch' ? html`
                  ${row.patchName !== row.patchId && html`<strong className="ct-patch-name"><bdi>${row.patchName}</bdi></strong>`}
                ` : keeper === null ? html`<span className="ct-scope">공용</span>` : html`
                  <button type="button" className="ct-keeper" aria-label=${keeper + ' Keeper만 보기'}
                    onClick=${() => patch({ keepers: [keeper] })}>@<bdi>${keeper}</bdi></button>`}
                ${row.flow === 'tool' && state?.kind !== 'on' && html`<small>${state?.kind === 'off' ? '현재 꺼짐' : '연결 상태 미확인'}</small>`}
                ${row.scopes.map(scope => html`
                  <button className="ct-ref" type="button" key=${scope.key} aria-label=${scopeName(scope, services) + ' 범위만 보기'}
                    title=${scopeName(scope, services) + ' 범위만 보기'}
                    onClick=${() => patch({ scopes: [scope.key] })}>
                    ${scope.group !== 'binding' && html`<${scopeIcons[scope.group]} size=${14} aria-hidden="true" />`}
                    <bdi>${scope.rowLabel ?? scope.label}</bdi>
                  </button>`)}
                ${receipt?.label && receipt.service !== 'webhook' && html`
                  <span className="ct-destination"><bdi>#${receipt.label}</bdi></span>`}
                ${row.flow === 'patch' && html`<bdi className="ct-destination">${row.cableId}</bdi>`}
                ${outcome !== 'signal' && html`<span className="ct-outcome" data-state=${outcome}>${status}</span>`}
                ${row.flow === 'patch' && html`<a className="ct-webhook-link ct-patch-open" href=${'#' + patchbayPath(row.patchId)}
                  aria-label=${row.patchId + ' 패치 열기'}>패치 열기</a>`}
                ${receipt?.service === 'webhook' && receipt.detail && html`
                  <span className="ct-detail" data-state=${outcome}>${ACTIVITY_DETAIL_LABELS[receipt.detail]}</span>
                `}
                ${receipt && receipt.http !== null && html`<code className="ct-http">HTTP ${receipt.http}</code>`}
                ${receipt?.service === 'webhook' && receipt.receiptId && html`
                  <button
                    type="button"
                    className="ct-go ct-receipt-toggle"
                    aria-expanded=${openReceipts.has(row.id)}
                    onClick=${() => toggleReceipt(row.id)}
                  >
                    <${FileCode2} size=${14} aria-hidden="true" />
                    ${openReceipts.has(row.id) ? '원문 닫기' : '원문 보기'}
                  </button>
                `}
                ${!personal && receipt?.service === 'webhook' && html`
                  <a className="ct-webhook-link" href=${'#' + addonSettingsPath(receipt.installation)}
                    aria-label=${'Webhook 설정 · ' + receipt.installation + ' / ' + receipt.label}>Webhook 설정</a>
                `}
                ${row.flow === 'tool' && !row.summary && row.scopes.some(s => s.group === 'task') && row.entry.task_id && html`
                  <a className="ct-webhook-link" href=${'#' + entityPath(ROUTE.workTasks, row.entry.task_id)}>Task 열기</a>`}
                ${row.flow === 'tool' && row.summary && html`<small>요약${row.entry.duration_ms === null ? '' : ' · ' + row.entry.duration_ms.toLocaleString() + ' ms'}</small>`}
                ${compact && row.flow === 'decision' && row.outcome !== 'waiting' && html`
                  <button type="button" className="ct-go" aria-expanded=${openDecisions.has(row.id)}
                    onClick=${() => toggleDecision(row.id)}>${openDecisions.has(row.id) ? '결정 닫기' : '결정 보기'}</button>`}
                ${compact && row.flow === 'tool' && !row.summary && html`
                  <button type="button" className="ct-go" aria-expanded=${openTools.has(row.id)}
                    onClick=${() => toggleTool(row.id)}>${openTools.has(row.id) ? '결과 닫기' : '결과 보기'}</button>`}
                ${settings && html`<a className="ct-settings" href=${'#' + settings}
                  aria-label=${label + ' · ' + keeper + (row.flow === 'tool' ? ' 도구 설정' : ' 메신저 설정')}
                  title=${row.flow === 'tool' ? '도구 설정' : '메신저 설정'}>
                  <${Settings2} size=${15} aria-hidden="true" />
                </a>`}
                ${onKeeper && keeper !== null && html`<button type="button" className="ct-go" onClick=${() => onKeeper(keeper)}>대화 열기</button>`}
                ${onService && row.flow === 'tool' && !row.summary && html`<button type="button" className="ct-go" onClick=${() => onService(row)}>서비스별 보기</button>`}
              </div>
              ${row.flow === 'decision' && decisions && (!compact || row.outcome === 'waiting' || openDecisions.has(row.id))
                && html`<${DecisionPanel} row=${row} controls=${decisions} />`}
              ${row.flow === 'patch' && !compact && html`
                <div className="ct-content ct-jacks">
                  <small>현재 배선</small>
                  <code><bdi>${row.from}</bdi></code> → <code><bdi>${row.to}</bdi></code>
                </div>`}
              ${row.flow === 'tool' && !row.summary && (!compact || openTools.has(row.id)) && html`<${TimelineBody} row=${row} renderResult=${renderResult} />`}
              ${receipt?.service === 'webhook' && receipt.receiptId && openReceipts.has(row.id) && html`
                <${WebhookReceiptPanel} key=${receipt.receiptId} receiptId=${receipt.receiptId} />
              `}
            </article>
          </div>`
        })}
      </div>
      ${remaining > 0 && html`<button type="button" className="ct-next" ref=${next} onClick=${() => setLimit(n => n + batch)}>
        더 보기 · ${remaining}건 남음
      </button>`}
    </div>
  `
}
