/**
 * Infra > Sandboxes: the MicroVM guests, the SSH pools and the Docker Keepers, each kind only while something uses it.
 *
 * What needs a hand comes first: a failed probe, SSH Keepers with unresolved assignments, and a shim that differs from
 * the server or that the server could not replace. What the server could not read follows the tables it is missing from
 * (RFC runtime-and-infra-screens D5).
 */

import { html } from '../../lib/html'
import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { isImeComposing } from '../../lib/keyboard'
import { matchesEveryWord } from '../../lib/match-words'
import { useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { apiMutate, authSession, canAccessAdmin, sessionEpoch } from '../../core'
import { useOneWrite } from '../../lib/use-request'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { fetchDashboardShellPaths } from '../../api/dashboard-shell-paths'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { pushShellToast } from '../../shell/shell-state'
import { RefreshButton } from '../../components/primitives'
import { FleetReadState, MEASURE_AGAIN, useSandboxFleet } from './sandbox-fleet-read'
import type { ShimNotPlaced, ShimParity, Unobserved } from './sandboxes-model'
import {
  bindingWord,
  formatSshHost,
  guestSpecWord,
  missingHere,
  networkWord,
  poolShimWord,
  presenceWord,
  probeWord,
  reachabilityWord,
  scopeWord,
  shimMarks,
  shimNeedsAction,
  shimWord,
} from './sandboxes-words'
import { DockerTable, MicroVmTable, SshPoolTable, UnboundTable, WordPill, WordText, socketCellWord } from './sandboxes-tables'
import { normalizeFilterQuery, useSlashSearchFocus } from './sandboxes-keyboard'
import { Ago } from './repos-sections'
import { FirecrackerWorkspaces, poolChannelLabel } from './firecracker-workspaces'
import { useInternetAccess } from './keeper-internet-access'
import type { WorkspaceViewProps } from './types'
import './sandboxes.css'
import { RUNTIME_TOML_PATH, keeperPath } from '../../routes/paths'
import { SettingsLink } from '../settings/settings-link'

function probeAdmission(raw: unknown, status: number): 'started' | 'running' | null {
  if (status !== 202 || !isRecord(raw) || raw.schema_version !== 1 || !isNonBlank(raw.instance_id)
    || !Number.isFinite(raw.generated_at_unix) || 'error' in raw || 'ok' in raw || !isRecord(raw.data)
    || raw.data.scope !== 'all' || raw.data.accepted !== true || typeof raw.data.refresh_started !== 'boolean') return null
  return raw.data.refresh_started ? 'started' : 'running'
}

/** A shim that differs from the server or could not be checked, with the build
 *  marks both declared and why the check failed. One that matches has nothing
 *  to say here: the table's own column says it matches. */
function ShimNotice({ shim }: { readonly shim: ShimParity }) {
  const marks = shimMarks(shim)
  return html`
    <section className="ap-error sev-warn" data-testid="sandbox-shim-parity">
      <span className="sbx-inline">
        <strong>MicroVM 안에서 명령을 실행하는 프로그램(Shim)</strong>
        <${WordPill} word=${shimWord(shim)} />
      </span>
      ${marks.length > 0 && html`<div className="mono sbx-shim-ids">${marks.map((mark) => html`<span key=${mark}>${mark}</span>`)}</div>`}
      ${shim.detail !== null && html`<div className="sbx-shim-detail">${shim.detail}</div>`}
    </section>
  `
}

/** The SSH machines on this host whose folder kept its old shim when the
 *  server started, and why. What each server runs now is the table's column. */
function ShimsNotPlaced({ items }: { readonly items: readonly ShimNotPlaced[] }) {
  if (items.length === 0) return null
  return html`
    <section className="ap-error sev-warn" data-testid="sandbox-ssh-shims-not-placed">
      <strong>서버가 켜질 때 Shim을 바꾸지 못한 SSH 기기</strong>
      <ul className="sbx-unobserved-list">
        ${items.map((item, index) => html`
          <li key=${`${item.folder ?? ''}-${index}`}>
            <span className="mono">${item.folder ?? '이름 없음'}</span>${item.reason !== null && `: ${item.reason}`}
          </li>
        `)}
      </ul>
    </section>
  `
}

function MissingList({ items }: { readonly items: readonly Unobserved[] }) {
  if (items.length === 0) return null
  return html`
    <section className="ap-error sev-warn" data-testid="sandbox-unobserved-reasons">
      <strong>읽지 못한 것</strong>
      <ul className="sbx-unobserved-list">
        ${items.map((item, index) => {
          const scope = scopeWord(item)
          return html`<li key=${`${scope.text}-${index}`}><${WordText} word=${scope} />${item.reason !== null && `: ${item.reason}`}</li>`
        })}
      </ul>
    </section>
  `
}

export function SandboxesTab({ route, onNavigate }: WorkspaceViewProps) {
  const reading = useSandboxFleet()
  const { fleet, mayRead } = reading
  const [problem, setProblem] = useState<string | null>(null)
  const [poolRefresh, setPoolRefresh] = useState(0)
  const [filterQuery, setFilterQuery] = useState('')
  const filterInputRef = useRef<HTMLInputElement>(null)
  const openKeeperSandboxConfig = useCallback((keeper: string) => {
    onNavigate(`${keeperPath(keeper, 'config')}?section=sandbox`)
  }, [onNavigate])

  const openRuntime = useCallback(() => onNavigate(RUNTIME_TOML_PATH), [onNavigate])

  /** Has the server measure now. What it finds is announced, and read then. */
  const { run, drop } = useOneWrite<'fleet'>()
  const epoch = sessionEpoch.value
  useEffect(() => {
    drop()
    setProblem(null)
  }, [epoch, drop])
  const measureAgain = () => run('fleet', async wanted => {
    const active = () => wanted() && canAccessAdmin(authSession.peek())
    if (!active()) return
    const paths = await fetchDashboardShellPaths()
    if (!active()) return
    if (!paths.ok) {
      setProblem('작업 공간을 확인하지 못해 측정을 요청하지 않았습니다.')
      await reading.afterChange()
      return
    }
    const { effective_base_path: base_path, effective_masc_root: masc_root } = paths.value
    const asked = await apiMutate('POST', '/api/v1/infra/sandboxes/probe', {
      scope: 'all', expected_workspace: { base_path, masc_root },
    }, { decode: probeAdmission, timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    if (!active()) return
    if (asked.ok && asked.value !== null) {
      setProblem(null)
      pushShellToast(asked.value === 'started'
        ? '전체 샌드박스 측정을 시작했습니다.' : '전체 샌드박스 측정이 이미 진행 중입니다.', 'info')
      setPoolRefresh(value => value + 1)
    } else {
      setProblem(asked.ok ? '전체 측정의 접수 여부를 확인하지 못했습니다.'
        : '전체 측정 요청을 확인하지 못했습니다. ' + asked.error.message)
    }
    await reading.afterChange()
  })

  const filterActive = normalizeFilterQuery(filterQuery) !== ''
  const filteredGuests = useMemo(() => {
    if (!fleet) return []
    return fleet.guests.filter((guest) => {
      const presence = presenceWord(guest)
      const socket = socketCellWord(guest)
      const shim = shimWord(guest.shim)
      const spec = guestSpecWord(guest)
      const network = networkWord(guest.network)
      return matchesEveryWord(filterQuery, [
        guest.keeper,
        guest.guestName,
        presence.text,
        presence.raw,
        socket.text,
        socket.raw,
        shim.text,
        shim.raw,
        spec.text,
        spec.raw,
        network.text,
        network.raw,
      ])
    })
  }, [fleet, filterQuery])
  const filteredPools = useMemo(() => {
    if (!fleet) return []
    return fleet.pools.filter((pool) => {
      const reach = reachabilityWord(pool)
      const shim = poolShimWord(pool)
      return matchesEveryWord(filterQuery, [
        pool.name,
        poolChannelLabel(pool),
        formatSshHost(pool),
        pool.host,
        pool.user,
        pool.remoteRoot,
        pool.note,
        reach.text,
        reach.raw,
        shim.text,
        shim.raw,
        ...(pool.keepers ?? []),
      ])
    })
  }, [fleet, filterQuery])
  const filteredDocker = useMemo(() => {
    if (!fleet) return []
    return fleet.docker.filter((row) => {
      const network = networkWord(row.network)
      return matchesEveryWord(filterQuery, [
        row.keeper,
        network.text,
        network.raw,
      ])
    })
  }, [fleet, filterQuery])
  const filteredUnbound = useMemo(() => {
    if (!fleet) return []
    return fleet.unbound.filter((row) => {
      const binding = bindingWord(row)
      return matchesEveryWord(filterQuery, [
        row.keeper,
        binding.text,
        binding.raw,
        row.endpoint,
      ])
    })
  }, [fleet, filterQuery])
  const totalCount = fleet
    ? fleet.guests.length + fleet.pools.length + fleet.docker.length + fleet.unbound.length
    : 0
  // SSH servers or a Keeper that could not be read are not known: that is not zero.
  const missing = fleet ? fleet.unobserved.filter((item) => missingHere(item, fleet)) : []
  useSlashSearchFocus(filterInputRef, totalCount > 0)
  const matchedCount = filteredGuests.length + filteredPools.length + filteredDocker.length + filteredUnbound.length
  const handleFilterKeyDown = (event: ReactKeyboardEvent<HTMLInputElement>) => {
    if (event.key !== 'Escape' || isImeComposing(event)) return
    event.preventDefault()
    event.stopPropagation()
    if (filterQuery !== '') {
      setFilterQuery('')
    } else {
      event.currentTarget.blur()
    }
  }
  const usesMicroVm = fleet !== null && fleet.guests.length > 0
  const measuredAt = fleet?.probe.measuredAt ?? null
  const internet = useInternetAccess(reading.afterChange)
  const probeFailed = fleet !== null && fleet.probe.kind.kind === 'known' && fleet.probe.kind.code === 'error'

  const noneFound = filterActive ? '검색 결과 없음' : undefined

  return html`
    <div className="ov" data-testid="infra-sandboxes-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_L2_SEGMENT_COPY.sandboxes)}</h1>
          ${measuredAt !== null && html`<p className="ov-sub" data-testid="sandbox-measured"><${Ago} atSec=${measuredAt} what="측정" /></p>`}
        </div>
        <div className="sbx-head-actions">
          ${fleet && !(fleet.probe.kind.kind === 'known' && fleet.probe.kind.code === 'fresh') && html`
            <${WordPill} word=${probeWord(fleet.probe)} testId="sandbox-probe-state" />
          `}
          ${mayRead && html`
            <${SettingsLink} page="sandbox" className="btn-ghost" />
            <${RefreshButton} label=${MEASURE_AGAIN} onRefresh=${measureAgain} />
          `}
        </div>
      </header>

      ${problem !== null && html`<div role="alert" className="ap-error">${problem}</div>`}
      ${mayRead && html`<${FirecrackerWorkspaces} route=${route} pools=${fleet?.pools ?? []}
        visiblePools=${filteredPools} filtering=${filterActive}
        guests=${filteredGuests} measuredAt=${measuredAt} onOpen=${openKeeperSandboxConfig}
        refreshKey=${poolRefresh} onSettled=${reading.again}
        complete=${fleet !== null && !probeFailed && missing.length === 0} />`}
      <${FleetReadState} reading=${reading} measureLabel=${MEASURE_AGAIN} />
      ${fleet && html`
        <div className="sbx-body">
          ${probeFailed && fleet.probe.error !== null && html`
            <div className="ap-error" role="alert">재지 못했습니다: ${fleet.probe.error}</div>
          `}
          ${totalCount > 0 && html`
            <div className="sbx-filter-bar" role="search" aria-label="샌드박스 필터" data-testid="sandbox-filter-bar">
              <div className="sbx-filter-query-wrap">
                <input
                  ref=${filterInputRef}
                  type="search"
                  enterKeyHint="search"
                  className="ap-input sbx-filter-query"
                  data-testid="sandbox-filter-input"
                  data-shortcut-search="true"
                  aria-label="샌드박스 필터"
                  placeholder="Keeper, SSH 서버, 상태로 찾기"
                  value=${filterQuery}
                  onInput=${(e: SyntheticEvent<HTMLInputElement>) => setFilterQuery(e.currentTarget.value)}
                  onKeyDown=${handleFilterKeyDown}
                />
                <kbd className="ap-kbd sbx-filter-kbd" aria-hidden="true">/</kbd>
              </div>
              ${filterActive
                ? html`
                    <span className="sbx-filter-count mono tnum" role="status" data-testid="sandbox-filter-count">
                      ${matchedCount} / ${totalCount}
                    </span>
                    <button
                      type="button"
                      className="btn-ghost sbx-filter-clear"
                      data-testid="sandbox-filter-clear"
                      onClick=${() => {
                        setFilterQuery('')
                        filterInputRef.current?.focus()
                      }}
                    >
                      지우기
                    </button>
                  `
                : html`
                    <span className="sbx-filter-count mono tnum" data-testid="sandbox-filter-count">
                      전체 ${totalCount}
                    </span>
                  `}
            </div>
          `}
          <${UnboundTable} keepers=${filteredUnbound} onOpen=${openKeeperSandboxConfig} onOpenRuntime=${openRuntime} />
          ${totalCount === 0 && missing.length === 0 && html`
            <p className="wka-card dtable-absent" data-testid="sandboxes-none">샌드박스를 쓰는 Keeper가 없습니다.</p>
          `}
          ${usesMicroVm && shimNeedsAction(fleet.shim) && html`<${ShimNotice} shim=${fleet.shim} />`}
          ${usesMicroVm && html`
            <${MicroVmTable} guests=${filteredGuests} access=${internet} onOpen=${openKeeperSandboxConfig} emptyText=${noneFound} />
          `}
          <${ShimsNotPlaced} items=${fleet.shimsNotPlaced} />
          ${fleet.pools.length > 0 && html`
            <${SshPoolTable} pools=${filteredPools} onOpen=${openKeeperSandboxConfig} emptyText=${noneFound} />
          `}
          ${fleet.docker.length > 0 && html`
            <${DockerTable} keepers=${filteredDocker} access=${internet} onOpen=${openKeeperSandboxConfig} emptyText=${noneFound} />
          `}
          <${MissingList} items=${missing} />
        </div>
      `}
    </div>
  `
}
