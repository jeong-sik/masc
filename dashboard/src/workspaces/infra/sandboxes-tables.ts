/**
 * Infra > Sandboxes: the four tables. A table with no rows is one line, and
 * a column that says the same thing in every row leaves the table and is said
 * once above it (RFC runtime-and-infra-screens D5, rules 3 and 4).
 */

import { html } from '../../lib/html'
import { type ReactNode, type SyntheticEvent, useMemo } from 'react'
import { KEEPER_NETWORK_FIELD } from '../../api/config-schema'
import { configChoiceWord } from '../../lib/config-choice-words'
import { DataTable, type DataTableColumn } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import { findSameValueColumns } from './same-value-columns'
import { poolChannelLabel } from './firecracker-workspaces'
import type { InternetAccess } from './keeper-internet-access'
import { sortByPriority, toneRank } from './sandboxes-keyboard'
import type { DockerKeeper, MicroVmGuest, SshPool, UnboundKeeper } from './sandboxes-model'
import {
  bindingWord,
  formatSshHost,
  guestSpecWord,
  internetChoices,
  networkWord,
  poolShimWord,
  presenceWord,
  reachabilityWord,
  shimWord,
  socketWord,
  microVmSegments,
  wordKey,
  type Word,
} from './sandboxes-words'

const VIRTUALIZE_AFTER_ROWS = 30
/** Past this many Keepers a pool shows the rest as "+n". */
const POOL_KEEPER_CHIPS = 4

/** Words in their tone. The code the server wrote shows on hover. */
export function WordText(props: { readonly word: Word; readonly title?: string }) {
  return html`
    <span className="sbx-word" data-tone=${props.word.tone} title=${props.title ?? props.word.raw ?? undefined}>
      ${props.word.text}
    </span>
  `
}

export function WordPill(props: { readonly word: Word; readonly testId?: string }) {
  return html`
    <span className="sbx-pill" data-tone=${props.word.tone} data-testid=${props.testId} title=${props.word.raw ?? undefined}>
      ${props.word.text}
    </span>
  `
}

/** A column that may say the same thing in every row. Rows compare by
 *  `same.word`; when all agree, the table says `same.label` and the word once
 *  above itself instead of drawing the column. */
interface SandboxColumn<R> extends DataTableColumn<R> {
  readonly same?: { readonly label: string; readonly word: (row: R) => Word }
}

function SandboxTable<R extends object>(props: {
  readonly title: string
  readonly rows: readonly R[]
  readonly columns: readonly SandboxColumn<R>[]
  /** What the single line of an empty table says after the title. */
  readonly emptyText: string
  readonly getRowId: (row: R, index: number) => string
  readonly maxHeight: number
  readonly testId: string
  readonly headExtra?: ReactNode
}) {
  const { rows, columns } = props
  const same = useMemo(
    () => findSameValueColumns(rows, columns.flatMap((column) => {
      const words = column.same?.word
      return words === undefined ? [] : [{ id: column.id, key: (row: R) => wordKey(words(row)) }]
    })),
    [rows, columns],
  )
  const visible = useMemo(() => columns.filter((column) => !same.has(column.id)), [columns, same])

  if (rows.length === 0) {
    return html`
      <p className="sbx-empty-line" data-testid=${props.testId}>
        <strong>${props.title}</strong>
        <span>${props.emptyText}</span>
      </p>
    `
  }

  const [first] = rows
  const shared = first === undefined
    ? []
    : columns.flatMap((column) => (column.same !== undefined && same.has(column.id)
      ? [{ id: column.id, label: column.same.label, word: column.same.word(first) }]
      : []))
  return html`
    <section className="v2-sandbox-section" data-testid=${props.testId}>
      <div className="wka-h">
        <h2>${props.title} (<span className="tnum">${rows.length}</span>)</h2>
        ${props.headExtra}
      </div>
      ${shared.length > 0 && html`
        <p className="sbx-same" data-testid=${`${props.testId}-same`}>
          <span className="sbx-same-k">모두</span>
          ${shared.map(({ id, label, word }) => html`
            <span key=${id} className="sbx-same-item">
              ${label !== '' && html`<span className="sbx-same-k">${label}</span>`}
              <${WordText} word=${word} />
            </span>
          `)}
        </p>
      `}
      <${DataTable}
        data=${rows}
        columns=${visible}
        getRowId=${props.getRowId}
        virtualizeThreshold=${VIRTUALIZE_AFTER_ROWS}
        maxHeight=${props.maxHeight}
      />
    </section>
  `
}

function KeeperCell(props: { readonly keeper: string | null; readonly title?: string | null }) {
  if (props.keeper === null) return html`<span className="mono">${props.title ?? '없음'}</span>`
  return html`<span title=${props.title ?? props.keeper}><${KeeperBadge} id=${props.keeper} /></span>`
}

function ConfigButton(props: { readonly keeper: string | null; readonly label: string; readonly onOpen: (keeper: string) => void }) {
  const { keeper } = props
  if (keeper === null) return html`<span className="dtable-absent">—</span>`
  return html`
    <button type="button" className="btn-ghost v2-sandbox-row-btn" onClick=${() => props.onOpen(keeper)}>
      ${props.label}
    </button>
  `
}

/** Changes a Keeper's internet access where it is read. Without a choice to make, it is only told. */
function InternetCell(props: {
  readonly keeper: string | null
  readonly network: DockerKeeper['network']
  /** Null for Docker. */
  readonly backend: MicroVmGuest['backend'] | null
  readonly access: InternetAccess
}) {
  const { keeper, network, access } = props
  if (keeper === null || network.kind !== 'known') return html`<${WordText} word=${networkWord(network)} />`
  const chosen = access.choices.get(keeper)
  const now = chosen?.to ?? network.code
  const choices = internetChoices(now, props.backend)
  if (choices.length < 2) return html`<${WordText} word=${networkWord({ kind: 'known', code: now })} />`
  return html`
    <select
      className="ap-select"
      aria-label=${`${keeper} 인터넷 접근`}
      aria-busy=${chosen?.stage === 'saving'}
      value=${now}
      onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
        const to = choices.find((mode) => mode === event.currentTarget.value)
        if (to !== undefined) access.choose(keeper, to)
      }}
    >
      ${choices.map((mode) => html`<option key=${mode} value=${mode}>${configChoiceWord(KEEPER_NETWORK_FIELD, mode)}</option>`)}
    </select>
  `
}

// ── MicroVM guests ──────────────────────────────────────────────────────

/** The socket code, the socket file's name, and the kind of file found in
 *  its place. */
/** The socket word with its code, file name and kind behind it, so a folded
 *  column keeps what each row's cell says on hover. */
export function socketCellWord(guest: MicroVmGuest): Word {
  const word = socketWord(guest)
  const parts = [word.raw, guest.socket?.pathBasename ?? null, guest.socket?.fileKind ?? null]
    .filter((part): part is string => part !== null)
  return { ...word, raw: parts.length > 0 ? parts.join(' · ') : null }
}

export function microVmRowToneRank(guest: MicroVmGuest): number {
  return Math.min(
    toneRank(presenceWord(guest).tone),
    toneRank(socketWord(guest).tone),
    toneRank(shimWord(guest.shim).tone),
    toneRank(guestSpecWord(guest).tone),
    toneRank(networkWord(guest.network).tone),
  )
}

export function dockerRowToneRank(row: DockerKeeper): number {
  return toneRank(networkWord(row.network).tone)
}

function microVmColumns(onOpen: (keeper: string) => void, access: InternetAccess): readonly SandboxColumn<MicroVmGuest>[] {
  return [
    {
      id: 'name',
      header: 'Keeper',
      sortable: true,
      sortValue: (guest) => guest.keeper ?? guest.guestName ?? '',
      cell: (guest) => html`<${KeeperCell} keeper=${guest.keeper} title=${guest.guestName} />`,
    },
    {
      id: 'presence',
      header: '상태',
      sortable: true,
      sortValue: (guest) => presenceWord(guest).text,
      cell: (guest) => html`<${WordPill} word=${presenceWord(guest)} />`,
      same: { label: '상태', word: presenceWord },
    },
    {
      id: 'socket',
      header: '소켓',
      sortable: true,
      sortValue: (guest) => socketWord(guest).text,
      cell: (guest) => html`<${WordText} word=${socketCellWord(guest)} />`,
      same: { label: '', word: socketCellWord },
    },
    {
      id: 'shim',
      header: 'Shim',
      sortable: true,
      sortValue: (guest) => shimWord(guest.shim).text,
      cell: (guest) => html`<${WordPill} word=${shimWord(guest.shim)} />`,
      same: { label: 'Shim', word: (guest) => shimWord(guest.shim) },
    },
    {
      id: 'spec',
      header: '백엔드 / 사양',
      sortable: true,
      sortValue: (guest) => guestSpecWord(guest).text,
      cell: (guest) => html`<${WordText} word=${guestSpecWord(guest)} />`,
      same: { label: '', word: guestSpecWord },
    },
    {
      id: 'internet',
      header: '인터넷 접근',
      sortable: true,
      sortValue: (guest) => networkWord(guest.network).text,
      cell: (guest) => html`<${InternetCell} keeper=${guest.keeper} network=${guest.network} backend=${guest.backend} access=${access} />`,
    },
    {
      id: 'actions',
      header: '설정',
      cell: (guest) => html`<${ConfigButton} keeper=${guest.keeper} label="설정 →" onOpen=${onOpen} />`,
    },
  ]
}

export function MicroVmTable(props: {
  readonly guests: readonly MicroVmGuest[]
  readonly access: InternetAccess
  readonly onOpen: (keeper: string) => void
  readonly emptyText?: string
}) {
  const columns = useMemo(() => microVmColumns(props.onOpen, props.access), [props.onOpen, props.access])
  const sortedGuests = useMemo(() => sortByPriority(props.guests, microVmRowToneRank), [props.guests])
  const states = microVmSegments(props.guests)
  return html`
    <${SandboxTable}
      title="MicroVM"
      rows=${sortedGuests}
      columns=${columns}
      emptyText=${props.emptyText ?? '없음'}
      headExtra=${states.length > 1 && html`
        <p className="sbx-states" data-testid="sandbox-microvm-states">
          ${states.map(({ word, count }) => html`<span key=${wordKey(word)}><${WordText} word=${word} /> <span className="tnum">${count}</span></span>`)}
        </p>
      `}
      getRowId=${(guest: MicroVmGuest, index: number) => guest.guestName ?? guest.keeper ?? `vm-${index}`}
      maxHeight=${320}
      testId="sandbox-microvm"
    />
  `
}

// ── SSH pools ───────────────────────────────────────────────────────────

function poolKeepersWord(pool: SshPool): Word {
  if (pool.keepers === null) return { text: '미보고', tone: 'muted', raw: null }
  if (pool.keepers.length === 0) return { text: '없음', tone: 'muted', raw: null }
  return { text: pool.keepers.join(', '), tone: 'muted', raw: null }
}

function sessionLimitWord(pool: SshPool): Word {
  return { text: pool.maxSessions === null ? '없음' : `${pool.maxSessions}`, tone: 'muted', raw: null }
}

function PoolKeepers(props: { readonly pool: SshPool; readonly onOpen: (keeper: string) => void }) {
  const { keepers } = props.pool
  if (keepers === null) return html`<span className="dtable-absent">미보고</span>`
  if (keepers.length === 0) return html`<span className="mono tnum">0</span>`
  return html`
    <div className="v2-sandbox-keeper-links" title=${keepers.join(', ')}>
      <span className="mono tnum">${keepers.length}</span>
      ${keepers.slice(0, POOL_KEEPER_CHIPS).map((keeper) => html`
        <button
          key=${keeper}
          type="button"
          className="btn-ghost v2-sandbox-keeper-btn"
          title=${`${keeper} 샌드박스 설정 열기`}
          onClick=${() => props.onOpen(keeper)}
        >
          ${keeper}
        </button>
      `)}
      ${keepers.length > POOL_KEEPER_CHIPS && html`<span className="mono tnum">+${keepers.length - POOL_KEEPER_CHIPS}</span>`}
    </div>
  `
}

/** Reachable pools sort by their round trip, ahead of those that are not. */
function rttSortValue(pool: SshPool): number {
  const reach = pool.reachability
  return reach !== null && reach.status.kind === 'known' && reach.status.code === 'reachable' && reach.rttMs !== null
    ? reach.rttMs
    : Number.POSITIVE_INFINITY
}

function sshPoolColumns(onOpen: (keeper: string) => void): readonly SandboxColumn<SshPool>[] {
  return [
    {
      id: 'name',
      header: '이름',
      sortable: true,
      sortValue: (pool) => pool.name ?? pool.host ?? '',
      cell: (pool) => html`
        <span className="sbx-pool-name">
          <span>${pool.name ?? pool.host ?? '—'}</span>
          ${poolChannelLabel(pool) && html`<span className="sbx-sub">${poolChannelLabel(pool)}</span>`}
          ${pool.note !== null && html`
            <span className="sbx-sub" data-testid="ssh-pool-note">${pool.note}</span>
          `}
        </span>
      `,
    },
    {
      id: 'host',
      header: '주소',
      sortable: true,
      sortValue: formatSshHost,
      cell: (pool) => html`
        <span className="mono sbx-host" title=${pool.remoteRoot ?? undefined}>${formatSshHost(pool)}</span>
      `,
      same: { label: '주소', word: (pool) => ({ text: formatSshHost(pool), tone: 'muted', raw: pool.remoteRoot }) },
    },
    {
      id: 'rtt',
      header: '응답',
      numeric: true,
      sortable: true,
      sortValue: rttSortValue,
      cell: (pool) => html`<span className="mono tnum sbx-rtt"><${WordText} word=${reachabilityWord(pool)} /></span>`,
      same: { label: '응답', word: reachabilityWord },
    },
    {
      id: 'shim',
      header: 'Shim',
      sortable: true,
      sortValue: (pool) => poolShimWord(pool).text,
      cell: (pool) => html`<${WordPill} word=${poolShimWord(pool)} />`,
      same: { label: 'Shim', word: poolShimWord },
    },
    {
      id: 'sessions',
      header: '동시에 여는 세션 한도',
      numeric: true,
      cell: (pool) => html`<span className="mono tnum">${sessionLimitWord(pool).text}</span>`,
      same: { label: '동시에 여는 세션 한도', word: sessionLimitWord },
    },
    {
      id: 'keepers',
      header: '쓰는 Keeper',
      sortable: true,
      sortValue: (pool) => pool.keepers?.length ?? -1,
      cell: (pool) => html`<${PoolKeepers} pool=${pool} onOpen=${onOpen} />`,
      same: { label: '쓰는 Keeper', word: poolKeepersWord },
    },
  ]
}

export function SshPoolTable(props: {
  readonly pools: readonly SshPool[]
  readonly onOpen: (keeper: string) => void
  readonly emptyText?: string
}) {
  const columns = useMemo(() => sshPoolColumns(props.onOpen), [props.onOpen])
  return html`
    <${SandboxTable}
      title="SSH 서버"
      rows=${props.pools}
      columns=${columns}
      emptyText=${props.emptyText ?? '없음'}
      getRowId=${(pool: SshPool, index: number) => pool.name ?? `ssh-${index}`}
      maxHeight=${300}
      testId="sandbox-ssh-pools"
    />
  `
}

// ── SSH Keepers with unresolved assignments ────────────────────────────────────────

function endpointWord(keeper: UnboundKeeper): Word {
  return { text: keeper.endpoint ?? '없음', tone: 'muted', raw: null }
}

function unboundColumns(onOpen: (keeper: string) => void, onOpenRuntime: () => void): readonly SandboxColumn<UnboundKeeper>[] {
  return [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (row) => row.keeper ?? '',
      cell: (row) => html`<${KeeperCell} keeper=${row.keeper} />`,
    },
    {
      id: 'binding',
      header: '이유',
      cell: (row) => html`<${WordText} word=${bindingWord(row)} />`,
      same: { label: '', word: bindingWord },
    },
    {
      id: 'endpoint',
      header: '고른 SSH 서버',
      cell: (row) => html`<${WordText} word=${endpointWord(row)} />`,
      same: { label: '고른 SSH 서버', word: endpointWord },
    },
    {
      id: 'actions',
      header: '설정',
      cell: (row) => row.binding.kind === 'known' && row.binding.code === 'catalog_unavailable'
        ? html`<button type="button" className="btn-ghost v2-sandbox-row-btn" onClick=${onOpenRuntime}>runtime.toml →</button>`
        : html`<${ConfigButton} keeper=${row.keeper} label="Keeper 설정 →" onOpen=${onOpen} />`,
    },
  ]
}

export function UnboundTable(props: {
  readonly keepers: readonly UnboundKeeper[]
  readonly onOpen: (keeper: string) => void
  readonly onOpenRuntime: () => void
}) {
  const columns = useMemo(() => unboundColumns(props.onOpen, props.onOpenRuntime), [props.onOpen, props.onOpenRuntime])
  if (props.keepers.length === 0) return null
  return html`
    <${SandboxTable}
      title="SSH 서버를 정하지 못한 Keeper"
      rows=${props.keepers}
      columns=${columns}
      emptyText="없음"
      getRowId=${(row: UnboundKeeper, index: number) => row.keeper ?? `unbound-${index}`}
      maxHeight=${240}
      testId="sandbox-ssh-unbound"
    />
  `
}

// ── Docker Keepers ──────────────────────────────────────────────────────

function dockerColumns(onOpen: (keeper: string) => void, access: InternetAccess): readonly SandboxColumn<DockerKeeper>[] {
  return [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (row) => row.keeper ?? '',
      cell: (row) => html`<${KeeperCell} keeper=${row.keeper} />`,
    },
    {
      id: 'network',
      header: '인터넷 접근',
      sortable: true,
      sortValue: (row) => networkWord(row.network).text,
      cell: (row) => html`<${InternetCell} keeper=${row.keeper} network=${row.network} backend=${null} access=${access} />`,
    },
    {
      id: 'actions',
      header: '설정',
      cell: (row) => html`<${ConfigButton} keeper=${row.keeper} label="설정 →" onOpen=${onOpen} />`,
    },
  ]
}

export function DockerTable(props: {
  readonly keepers: readonly DockerKeeper[]
  readonly access: InternetAccess
  readonly onOpen: (keeper: string) => void
  readonly emptyText?: string
}) {
  const columns = useMemo(() => dockerColumns(props.onOpen, props.access), [props.onOpen, props.access])
  const sortedKeepers = useMemo(() => sortByPriority(props.keepers, dockerRowToneRank), [props.keepers])
  return html`
    <${SandboxTable}
      title="Docker Keeper"
      rows=${sortedKeepers}
      columns=${columns}
      emptyText=${props.emptyText ?? 'Docker 샌드박스를 쓰는 Keeper 없음'}
      getRowId=${(row: DockerKeeper, index: number) => row.keeper ?? `docker-${index}`}
      maxHeight=${280}
      testId="sandbox-docker"
    />
  `
}
