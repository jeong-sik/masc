/**
 * Infra > Sandboxes: MicroVM guests, SSH pools, Docker Keepers, host storage
 * and volume GC, from GET /api/v1/infra/sandboxes. The probe button posts to
 * /api/v1/infra/sandboxes/probe.
 *
 * What needs a hand comes first: a disk warning, a failed probe, a shim that
 * differs from the server, and SSH Keepers with no endpoint. The counts, the
 * tables and the reports follow (RFC runtime-and-infra-screens D5).
 */

import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState } from 'react'
import {
  apiGetV2,
  apiMutate,
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  formatObserved,
  isEpochCurrent,
  resourceCache,
  sessionEpoch,
} from '../../core'
import { RefreshButton, StructuredPayloadView } from '../../components/primitives'
import { pushShellToast } from '../../shell/shell-state'
import { DiskWarningLine } from './disk-warning'
import { HostStorageCard } from './host-storage-card'
import { Ago } from './repos-sections'
import {
  decodeSandboxFleet,
  type SandboxFleet,
  type SandboxFleetRead,
  type ShimParity,
  type Unobserved,
} from './sandboxes-model'
import {
  microVmSegments,
  probeWord,
  reasonWord,
  runningCountKnown,
  runningGuests,
  scopeWord,
  shimNeedsAction,
  shimWord,
  sshEndpointsUnread,
  volumeGcWord,
  wordKey,
} from './sandboxes-words'
import { DockerTable, MicroVmTable, SshPoolTable, UnboundTable, WordPill, WordText } from './sandboxes-tables'
import { formatUnixTs, type WorkspaceInspectPayload, type WorkspaceViewProps } from './types'
import './sandboxes.css'
import { ROUTE, keeperPath } from '../../routes/paths'

const SANDBOXES_KEY = 'infra:sandboxes'
const SANDBOXES_TTL_MS = 15_000
const PERCENT = 100

/** A mismatch without a server mark says so: that is why the two differ. */
function serverMark(shim: ShimParity): readonly string[] {
  if (shim.serverIdentity !== null) return [`서버 빌드 ${shim.serverIdentity}`]
  const mismatch = shim.status.kind === 'known' && shim.status.code === 'mismatch'
  return mismatch ? ['서버 빌드 표시 없음'] : []
}

/** The build marks the shim and the server declared, and why the check
 *  failed. Open by default while the shim needs a hand. */
function ShimDisclosure(props: { readonly shim: ShimParity; readonly open: boolean; readonly onToggle: () => void }) {
  const { shim } = props
  const marks = [
    ...(shim.buildIdentity !== null ? [`빌드 ${shim.buildIdentity}`] : []),
    ...(shim.shimIdentity !== null ? [`Shim 빌드 ${shim.shimIdentity}`] : []),
    ...serverMark(shim),
  ]
  return html`
    <section className="ap-disclosure" data-testid="sandbox-shim-parity" aria-label="Shim 빌드 확인">
      <button
        type="button"
        className="ap-disclosure-trigger"
        data-testid="sandbox-shim-parity-toggle"
        aria-expanded=${props.open}
        onClick=${props.onToggle}
      >
        <span className="sbx-inline">
          <span>Shim 빌드</span>
          <${WordPill} word=${shimWord(shim)} />
        </span>
        <span aria-hidden="true">${props.open ? '▾' : '▸'}</span>
      </button>
      ${props.open && html`
        <div className="ap-disclosure-body" data-testid="sandbox-shim-parity-body">
          ${marks.length > 0
            ? html`<div className="mono sbx-shim-ids">${marks.map((mark) => html`<span key=${mark}>${mark}</span>`)}</div>`
            : html`<div className="sbx-shim-detail">빌드 표시 없음</div>`}
          ${shim.detail !== null && html`<div className="sbx-shim-detail">${shim.detail}</div>`}
        </div>
      `}
    </section>
  `
}

/** One unit per tile. MicroVM reads "running / declared" over a bar split
 *  by state. The SSH pools and the Keepers bound to them are counted apart,
 *  and read as unknown while the endpoint settings are unread. */
function SandboxTiles(props: { readonly fleet: SandboxFleet }) {
  const { fleet } = props
  const declared = fleet.guests.length
  const segments = microVmSegments(fleet.guests)
  const endpointsUnread = sshEndpointsUnread(fleet)
  return html`
    <section className="ov-kpis" aria-label="샌드박스 요약">
      <div className="ov-kpi" data-testid="sandbox-kpi-microvm">
        <div className="ov-kpi-k">MicroVM 실행</div>
        <div className="ov-kpi-v tnum">${declared === 0
          ? '없음'
          : `${runningCountKnown(fleet.guests) ? runningGuests(fleet.guests) : '미관측'} / ${declared}`}</div>
        ${declared > 0 && html`
          <div
            className="sbx-kpi-bar"
            role="img"
            aria-label=${segments.map((segment) => `${segment.word.text} ${segment.count}`).join(', ')}
          >
            ${segments.map((segment) => html`
              <span
                key=${wordKey(segment.word)}
                className="sbx-seg"
                data-tone=${segment.word.tone}
                style=${{ width: `${(segment.count / declared) * PERCENT}%` }}
              />
            `)}
          </div>
          <div className="sbx-kpi-legend">
            ${segments.map((segment) => html`
              <span key=${wordKey(segment.word)}>
                <${WordText} word=${segment.word} /> <span className="tnum">${segment.count}</span>
              </span>
            `)}
          </div>
        `}
      </div>
      <div className="ov-kpi" data-testid="sandbox-kpi-ssh-pools">
        <div className="ov-kpi-k">SSH 풀</div>
        <div className="ov-kpi-v tnum">${endpointsUnread ? '미관측' : fleet.pools.length}</div>
      </div>
      <div className="ov-kpi" data-testid="sandbox-kpi-ssh-keepers">
        <div className="ov-kpi-k">SSH 풀에 연결된 Keeper</div>
        <div className="ov-kpi-v tnum">${endpointsUnread ? '미관측' : fleet.sshKeepers ?? '미보고'}</div>
      </div>
      <div className="ov-kpi" data-testid="sandbox-kpi-docker">
        <div className="ov-kpi-k">Docker Keeper</div>
        <div className="ov-kpi-v tnum">${fleet.docker.length}</div>
      </div>
    </section>
  `
}

/** What the server could not observe. A reason this build knows names a value
 *  the server does not count yet: the server sends it on every read while SSH
 *  is in use, and the value's own cell reads 미보고, so it is a quiet line.
 *  Any other reason is the server's error text for a read that failed, and
 *  only those warn. */
function UnobservedList(props: { readonly items: readonly Unobserved[] }) {
  const failed = props.items.filter((item) => item.reason.kind !== 'known')
  const uncounted = props.items.filter((item) => item.reason.kind === 'known')
  return html`
    ${failed.length > 0 && html`
      <section className="ap-error sev-warn" data-testid="sandbox-unobserved-reasons">
        <strong>미관측 사유 (<span className="tnum">${failed.length}</span>건):</strong>
        <ul className="sbx-unobserved-list">
          ${failed.map((item, index) => {
            const scope = scopeWord(item)
            return html`
              <li key=${`${scope.text}-${index}`}>
                <${WordText} word=${scope} />: <${WordText} word=${reasonWord(item)} />
              </li>
            `
          })}
        </ul>
      </section>
    `}
    ${uncounted.map((item, index) => {
      const scope = scopeWord(item)
      return html`
        <p className="sbx-empty-line" key=${`${scope.text}-${index}`} data-testid="sandbox-unobserved-uncounted">
          <strong title=${scope.raw ?? undefined}>${scope.text}</strong>
          <${WordText} word=${reasonWord(item)} />
        </p>
      `
    })}
  `
}

/** The last pass in a line with how long ago it ran; the report as the
 *  server wrote it sits behind the toggle and the raw view. */
function VolumeGcSection(props: {
  readonly fleet: SandboxFleet
  readonly open: boolean
  readonly onToggle: () => void
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
}) {
  const { volumeGc: report, volumeGcRaw: raw } = props.fleet
  return html`
    <div className="ap-disclosure" data-testid="sandbox-volume-gc">
      <div className="sbx-gc-row">
        <button
          type="button"
          className="ap-disclosure-trigger sbx-gc-trigger"
          data-testid="sandbox-volume-gc-toggle"
          aria-expanded=${props.open}
          onClick=${props.onToggle}
        >
          <span className="sbx-inline">
            <span>Volume GC 리포트</span>
            <span className="sbx-gc-summary">
              <${WordText} word=${volumeGcWord(report)} />
              ${report !== null && report.observedAt !== null && html`<${Ago} atSec=${report.observedAt} />`}
            </span>
          </span>
          <span aria-hidden="true">${props.open ? '▾' : '▸'}</span>
        </button>
        <button
          type="button"
          className="btn-ghost sbx-gc-raw-btn"
          onClick=${() => props.onInspect({
            title: 'Volume GC Report',
            kind: 'volume_gc',
            data: raw,
            render: () => html`
              <${StructuredPayloadView}
                value=${raw}
                defaultCollapsed=${false}
                emptyText="없음"
                testId="sandbox-volume-gc-inspect"
              />
            `,
          })}
        >
          [⤢] 원본
        </button>
      </div>
      ${props.open && html`
        <div className="ap-disclosure-body" data-testid="sandbox-volume-gc-body">
          <${StructuredPayloadView}
            value=${raw}
            defaultCollapsed=${false}
            defaultMode="raw"
            emptyText="없음"
            testId="sandbox-volume-gc-payload"
          />
        </div>
      `}
    </div>
  `
}

export function SandboxesTab(props: WorkspaceViewProps) {
  const epoch = sessionEpoch.value
  const session = authSession.value
  const canReadSandboxes = canAccessAdmin(session)
  const canTriggerProbe = canAccessAdmin(session)
  const obs = resourceCache.observe<SandboxFleetRead>(SANDBOXES_KEY).value
  const [probing, setProbing] = useState(false)
  const [errorBanner, setErrorBanner] = useState<string | null>(null)
  const [shimOpenPref, setShimOpenPref] = useState<boolean | null>(null)
  const [volumeGcOpen, setVolumeGcOpen] = useState(false)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])
  const { onNavigate } = props
  const openKeeperSandboxConfig = useCallback((keeper: string) => {
    onNavigate(`${keeperPath(keeper, 'config')}?section=sandbox`)
  }, [onNavigate])

  const loadSandboxes = (reason: 'mount' | 'manual' = 'mount') => {
    if (!canAccessAdmin(authSession.peek())) return Promise.resolve()
    return resourceCache.fetch<SandboxFleetRead>(
      SANDBOXES_KEY,
      (signal) => apiGetV2<SandboxFleetRead>('/api/v1/infra/sandboxes', {
        signal,
        decode: decodeSandboxFleet,
      }),
      { ttlMs: SANDBOXES_TTL_MS, topics: ['infra_sandboxes', 'sandboxes', 'host_disk'], reason },
    )
  }

  useEffect(() => {
    if (canReadSandboxes) void loadSandboxes('mount')
  }, [epoch, canReadSandboxes])

  useEffect(() => {
    if (!canReadSandboxes) return
    // `host_disk` says the disk changed between sandbox probes. The sandbox
    // read adds the disk from the cache that announcement came from, not the
    // disk at the last probe.
    const frames = subscribeObserverFrames(frame => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('infra_sandboxes') || topics.includes('host_disk')) void loadSandboxes()
    })
    const refresh = () => { void loadSandboxes('manual') }
    const reconnect = subscribeObserverReconnect(refresh)
    const resync = subscribeObserverResync(refresh)
    return () => { frames(); reconnect(); resync() }
  }, [epoch, canReadSandboxes])

  const handleTriggerProbe = async () => {
    if (!canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    setProbing(true)
    setErrorBanner(null)
    const res = await apiMutate<unknown>('POST', '/api/v1/infra/sandboxes/probe', {})
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setProbing(false)
    if (!res.ok) {
      setErrorBanner(`샌드박스 프로브 실행 실패: ${res.error.message}`)
      return
    }
    pushShellToast('샌드박스 프로브 요청이 접수되었습니다.', 'success')
    void loadSandboxes('manual')
  }

  const read = obs.kind === 'value' ? obs.data : null
  const fleet = read !== null && !('observation' in read) ? read : null
  const shimFirst = fleet !== null && shimNeedsAction(fleet.shim)
  const shimOpen = shimOpenPref ?? shimFirst
  const shim = fleet !== null && html`
    <${ShimDisclosure} shim=${fleet.shim} open=${shimOpen} onToggle=${() => setShimOpenPref(!shimOpen)} />
  `
  const probeFailed = fleet !== null && fleet.probe.kind.kind === 'known' && fleet.probe.kind.code === 'error'

  return html`
    <div className="ov" data-testid="infra-sandboxes-tab">
      <header className="ov-head">
        <div>
          <span className="ov-eyebrow">6 INFRA · SANDBOXES</span>
          <h1>MicroVM · SSH 풀 · Docker · 볼륨 스토리지</h1>
          <p className="ov-sub">
            ${fleet ? `마지막 측정: ${formatUnixTs(fleet.probe.measuredAt)}` : '샌드박스 관측 대기 중'}
          </p>
        </div>
        <div className="sbx-head-actions">
          ${fleet && html`<${WordPill} word=${probeWord(fleet.probe)} testId="sandbox-probe-state" />`}
          ${canTriggerProbe && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="sandbox-settings-btn"
              onClick=${() => props.onNavigate(`${ROUTE.settings}?section=sandbox`)}
            >
              Sandbox & SSH 설정 →
            </button>
            <button type="button" className="btn-primary v2-probe-btn" disabled=${probing} onClick=${handleTriggerProbe}>
              ${probing ? '프로브 실행 중…' : '지금 프로브 실행'}
            </button>
          `}
          <${RefreshButton} onRefresh=${() => loadSandboxes('manual')} />
        </div>
      </header>

      ${errorBanner && html`
        <div role="alert" className="ap-error">
          ${errorBanner}
        </div>
      `}

      ${!canReadSandboxes
        ? html`<div className="wka-card dtable-absent" data-testid="sandboxes-admin-locked" role="status">관리자(Admin) 권한이 필요한 플리트 샌드박스 뷰입니다.</div>`
        : obs.kind === 'loading'
          ? html`<div className="wka-card dtable-absent">샌드박스 인벤토리 불러오는 중…</div>`
          : obs.kind === 'failed'
            ? html`
                <div className="ap-error" role="alert">
                  ${obs.error.kind === 'forbidden'
                    ? '관리자(Admin) 권한이 필요한 플리트 샌드박스 뷰입니다 (HTTP 403).'
                    : `샌드박스 조회 실패: ${obs.error.message}`}
                </div>
              `
            : (obs.kind === 'absent' || obs.kind === 'unreported')
              ? html`<div className="wka-card dtable-absent" data-testid="sandboxes-empty-status" role="status">${formatObserved(obs)}</div>`
              : null}

      ${fleet && html`
        <div className="sbx-body">
          <${DiskWarningLine} hostStorage=${fleet.hostStorage} />
          ${probeFailed && fleet.probe.error !== null && html`
            <div className="ap-error" role="alert">프로브 오류: ${fleet.probe.error}</div>
          `}
          ${shimFirst && shim}
          <${UnboundTable} keepers=${fleet.unbound} onOpen=${openKeeperSandboxConfig} />

          <${SandboxTiles} fleet=${fleet} />
          ${!shimFirst && shim}
          <${UnobservedList} items=${fleet.unobserved} />

          <${MicroVmTable} guests=${fleet.guests} onOpen=${openKeeperSandboxConfig} />
          <${SshPoolTable} pools=${fleet.pools} endpointsUnread=${sshEndpointsUnread(fleet)} onOpen=${openKeeperSandboxConfig} />
          <${DockerTable} keepers=${fleet.docker} onOpen=${openKeeperSandboxConfig} />

          <${HostStorageCard} hostStorage=${fleet.hostStorage} onInspect=${props.onInspect} />
          <${VolumeGcSection}
            fleet=${fleet}
            open=${volumeGcOpen}
            onToggle=${() => setVolumeGcOpen((open) => !open)}
            onInspect=${props.onInspect}
          />
        </div>
      `}
    </div>
  `
}
