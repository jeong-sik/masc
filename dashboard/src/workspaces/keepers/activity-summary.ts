import { useEffect, useState, type ChangeEvent } from 'react'
import { RefreshCw } from 'lucide-react'
import { failureLabels } from '../../lib/tool-failure'
import { html } from '../../lib/html'
import { currentSessionEpoch } from '../../core/auth'
import {
  fetchActivitySummaryApi, type ActivitySummary, type Attention,
} from './activity-summary-api'
import { outcomeLabels } from './turn-outcome'
import { TAIL_READ_WIDTH } from './connector-timeline-read'
import './activity-summary.css'

// The 「요약」 of the connector timeline (RFC
// a-window-summary-starts-from-counted-facts §3.4): what each readable Keeper
// did in a window, what a person has to answer, and what to look at. Every
// number is one the server counted; this screen only orders and labels them.

const SECOND_MS = 1000
const HOUR_S = 3600
const TOP_TOOLS = 3

const presets = { '1h': '최근 1시간', '6h': '최근 6시간', '24h': '최근 24시간', custom: '직접 지정' } as const
type Preset = keyof typeof presets
const presetHours: Record<Exclude<Preset, 'custom'>, number> = { '1h': 1, '6h': 6, '24h': 24 }

export interface SummaryRange {
  readonly from: number
  readonly until: number
}

export function presetRange(preset: Exclude<Preset, 'custom'>, nowMs: number): SummaryRange {
  const until = Math.floor(nowMs / SECOND_MS)
  return { from: until - presetHours[preset] * HOUR_S, until }
}

type Read =
  | { readonly state: 'loading' }
  | { readonly state: 'ok'; readonly summary: ActivitySummary }
  | { readonly state: 'failed'; readonly message: string }

type ReadSummary = typeof fetchActivitySummaryApi

const clock = new Intl.DateTimeFormat('ko-KR', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' })
const at = (seconds: number) => clock.format(new Date(seconds * SECOND_MS))

export const periodLabel = (range: SummaryRange) => at(range.from) + ' ~ ' + at(range.until)

// A datetime-local value is the viewer's wall clock.
function localInput(seconds: number) {
  const d = new Date(seconds * SECOND_MS)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}

function inputSeconds(value: string): number | null {
  const ms = new Date(value).getTime()
  return Number.isFinite(ms) ? Math.floor(ms / SECOND_MS) : null
}

function attentionText(item: Attention) {
  switch (item.kind) {
    case 'ended_not_completed':
      return `턴 ${item.turn.turn}의 끝: ${outcomeLabels[item.outcome]} · 호출 ${item.calls}건`
    case 'failed_calls':
      return `실패한 호출 ${item.calls}건 · ${item.failureClass ? failureLabels[item.failureClass] : '분류 없음'}`
    case 'repeated_calls':
      return `앞 턴과 같은 호출 ${item.calls}건 · 턴 ${item.turns}개`
  }
}

function topTools(summary: ActivitySummary) {
  const calls = new Map<string, number>()
  for (const turn of summary.turns) {
    for (const tool of turn.tools) calls.set(tool.tool, (calls.get(tool.tool) ?? 0) + tool.calls)
  }
  return Array.from(calls).sort((a, b) => b[1] - a[1]).slice(0, TOP_TOOLS)
}

// Calls outside turns have no time in the summary, so "마지막" is the last
// call a turn made.
function countsLine(summary: ActivitySummary) {
  const parts = [`호출 ${summary.calls}건`, `턴 ${summary.turns.length}개`]
  if (summary.turns.some(turn => turn.ended.kind === 'open')) parts.push('진행 중')
  const last = summary.turns.reduce<number | null>(
    (latest, turn) => latest === null || turn.lastCallAt > latest ? turn.lastCallAt : latest, null)
  if (last !== null) parts.push(`마지막 ${at(last)}`)
  return parts.join(' · ')
}

interface Props {
  readonly keepers: readonly string[]
  readonly waiting: number
  readonly onWaiting?: () => void
  readonly onKeeper: (name: string, period: SummaryRange) => void
  readonly onFailures?: (name: string, period: SummaryRange) => void
  readonly label?: (name: string) => string
  readonly read?: ReadSummary
  readonly now?: () => number
}

const named = (name: string) => name

export function ActivitySummaryPanel({
  keepers, waiting, onWaiting, onKeeper, onFailures, label = named, read = fetchActivitySummaryApi, now = Date.now,
}: Props) {
  const [preset, setPreset] = useState<Preset>('1h')
  const [range, setRange] = useState<SummaryRange>(() => presetRange('1h', now()))
  const [round, setRound] = useState(0)
  const [draft, setDraft] = useState(() => ({ from: localInput(range.from), until: localInput(range.until) }))
  const keeperKey = keepers.join('\n')
  // Reads belong to one period and one round: an answer for another one is
  // never shown under this period, and a Keeper without an answer is loading.
  const readKey = `${keeperKey}|${range.from}|${range.until}|${round}`
  const [answered, setAnswered] = useState<{ readonly key: string; readonly reads: ReadonlyMap<string, Read> }>(
    { key: '', reads: new Map() })
  const reads = answered.key === readKey ? answered.reads : new Map<string, Read>()

  // Reading the summaries is a fetch: the only external system here.
  useEffect(() => {
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const active = () => !controller.signal.aborted && currentSessionEpoch() === epoch
    const names = keeperKey ? keeperKey.split('\n') : []
    const queue = [...names]
    const publish = (name: string, value: Read) => {
      if (!active()) return
      setAnswered(previous => ({
        key: readKey,
        reads: new Map(previous.key === readKey ? previous.reads : []).set(name, value),
      }))
    }
    async function worker() {
      for (let name = queue.shift(); name !== undefined && active(); name = queue.shift()) {
        try {
          const response = await read(name, range.from, range.until, controller.signal)
          publish(name, response.ok
            ? { state: 'ok', summary: response.value }
            : { state: 'failed', message: response.error.message })
        } catch {
          publish(name, { state: 'failed', message: '요약을 읽지 못했습니다.' })
        }
      }
    }
    void Promise.all(Array.from({ length: Math.min(TAIL_READ_WIDTH, names.length) }, worker))
    return () => controller.abort()
  }, [readKey, read])

  const choose = (next: Preset) => {
    setPreset(next)
    if (next === 'custom') setDraft({ from: localInput(range.from), until: localInput(range.until) })
    else setRange(presetRange(next, now()))
  }
  const recount = () => {
    if (preset !== 'custom') setRange(presetRange(preset, now()))
    setRound(n => n + 1)
  }
  const from = inputSeconds(draft.from)
  const until = inputSeconds(draft.until)
  const draftValid = from !== null && until !== null && from < until

  const summaries: ActivitySummary[] = []
  const failed: [string, string][] = []
  let loading = 0
  for (const name of keepers) {
    const value = reads.get(name)
    if (value?.state === 'ok') summaries.push(value.summary)
    else if (value?.state === 'failed') failed.push([name, value.message])
    else loading++
  }
  // Nothing is said to be absent while a Keeper is unread or failed.
  const settled = loading === 0 && failed.length === 0
  const busy = summaries.filter(s => s.calls > 0).sort((a, b) => b.calls - a.calls)
  const quiet = summaries.length - busy.length
  const most = busy[0]?.calls ?? 0
  // A link narrows the timeline to what the counts are of, not to the asked period.
  const counted = (s: ActivitySummary): SummaryRange => ({ from: s.countedFrom, until: s.until })
  const attention = summaries
    .flatMap(s => s.attention.map(item => ({ keeper: s.keeper, period: counted(s), item })))
    .sort((a, b) => b.item.calls - a.item.calls)
  // The summary counts every tool and can stop short of the requested
  // period. This is one separate connector query per Keeper, across classes.
  const failures = (name: string) => onFailures && html`
    <button type="button" className="as-name as-failures" aria-label=${label(name) + ' 이 기간의 커넥터 실패'}
      onClick=${() => onFailures(name, range)}>이 기간의 커넥터 실패</button>`
  const cut = summaries.filter(s => s.truncated)
    .map(s => `${label(s.keeper)}: ${at(s.countedFrom)} 이후 호출만 셌습니다.`)
  // The ledger is one store for every Keeper: where it starts is said once.
  const ledgerStarts = Array.from(new Set(summaries.flatMap(s =>
    s.ledgerFrom !== null && s.ledgerFrom > s.from ? [s.ledgerFrom] : [])))
  const coverage = [...ledgerStarts.map(start => `기록은 ${at(start)}부터 있습니다.`), ...cut]

  return html`
    <section className="as-panel" aria-label="기간 요약">
      <div className="as-head">
        <label className="as-period">
          <span>기간</span>
          <select value=${preset} onChange=${(e: ChangeEvent<HTMLSelectElement>) => choose(e.target.value as Preset)}>
            ${(Object.keys(presets) as Preset[]).map(id => html`<option key=${id} value=${id}>${presets[id]}</option>`)}
          </select>
        </label>
        ${preset === 'custom' && html`
          <form className="as-range" onSubmit=${(e: Event) => {
            e.preventDefault()
            if (from !== null && until !== null && from < until) setRange({ from, until })
          }}>
            <input type="datetime-local" aria-label="시작" value=${draft.from}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => setDraft({ ...draft, from: e.target.value })} />
            <input type="datetime-local" aria-label="끝" value=${draft.until}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => setDraft({ ...draft, until: e.target.value })} />
            <button type="submit" className="btn-ghost" disabled=${!draftValid}>적용</button>
          </form>`}
        <span className="as-window">${periodLabel(range)}</span>
        <button type="button" className="btn-subtle as-recount" onClick=${recount} aria-label="다시 세기" title="다시 세기">
          <${RefreshCw} size=${15} aria-hidden="true" />
        </button>
        ${loading > 0 && html`<span className="as-loading" aria-live="polite">${loading}명 읽는 중</span>`}
      </div>
      ${(coverage.length > 0 || failed.length > 0) && html`
        <ul className="as-coverage">
          ${coverage.map(line => html`<li key=${line}>${line}</li>`)}
          ${failed.map(([name, message]) => html`<li key=${name} data-failed="true">${label(name)}: 읽지 못했습니다. ${message}</li>`)}
        </ul>`}
      <div className="as-columns">
        <div className="as-column">
          <h3>지금 하는 일</h3>
          ${busy.length === 0 && settled && html`<p className="as-empty">이 기간에 호출한 Keeper가 없습니다.</p>`}
          <ul>
            ${busy.map(s => html`
              <li key=${s.keeper} className="as-keeper">
                <button type="button" className="as-name" onClick=${() => onKeeper(s.keeper, counted(s))}>${label(s.keeper)}</button>
                <span className="as-bar" aria-hidden="true"><span style=${{ width: `${(s.calls / most) * 100}%` }} /></span>
                <span className="as-counts">${countsLine(s)}</span>
                <small>${topTools(s).map(([tool, calls]) => `${tool} ${calls}`).join(' · ')}</small>
                ${s.truncated && !s.attention.some(item => item.kind === 'failed_calls') && failures(s.keeper)}
              </li>`)}
          </ul>
          ${quiet > 0 && html`<p className="as-empty">호출 없는 Keeper ${quiet}명</p>`}
        </div>
        <div className="as-column">
          <h3>사람이 할 일</h3>
          ${waiting > 0 && onWaiting
            ? html`<button type="button" className="btn-warn as-waiting" onClick=${onWaiting}>응답을 기다리는 결정 ${waiting}건 보기</button>`
            : html`<p className="as-empty">기다리는 응답이 없습니다.</p>`}
        </div>
        <div className="as-column">
          <h3>봐야 할 것</h3>
          ${attention.length === 0 && settled && html`<p className="as-empty">눈여겨볼 것이 없습니다.</p>`}
          <ul>
            ${attention.map(({ keeper, period, item }, i) => html`
              <li key=${`${keeper}-${i}`} className="as-attention" data-kind=${item.kind}>
                <button type="button" className="as-name" onClick=${() => onKeeper(keeper, period)}>${label(keeper)}</button>
                <span>${attentionText(item)}</span>
                ${item.kind === 'failed_calls' && attention.findIndex(a => a.keeper === keeper && a.item.kind === 'failed_calls') === i
                  && failures(keeper)}
              </li>`)}
          </ul>
        </div>
      </div>
    </section>
  `
}
