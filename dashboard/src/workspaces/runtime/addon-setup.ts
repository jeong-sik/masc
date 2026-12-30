/** Translate a particular installation's saved Patchbay connections.
 * A saved path, staff availability and actual delivery are distinct. */
import { useEffect, useRef, useState } from 'react'
import { authSession, canAccessAdmin, canWriteWorkspaceContent, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { formatTimestampKo } from '../../lib/format-time'
import { addonSettingsPath, entityPath, keeperPath, patchbayPath, ROUTE } from '../../routes/paths'
import { moduleAddrKey, parseModuleAddr, splitInJack, splitOutJack } from '../../lib/patchbay-address'
import { patchRequiresOperatorAuthority, reachedMembers, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { Outlet } from './addon-workshop-contract'
import type { RackModule } from './addon-rack'
import { isServingWorker } from './types'
import './addon-setup.css'

type Wiring = Pick<PatchbaySnapshot, 'groups' | 'patches' | 'refusedPatches' | 'refusedGroups'>
export interface ConnectionTarget {
  readonly installationId: string
  readonly runId: string
}
export function connectionSummary({ installationId, runId }: ConnectionTarget, rack: Wiring) {
  const address = moduleAddrKey({ kind: 'addon', installationId, runId })
  const matches = rack.patches.flatMap(patch => {
    const outgoing = patch.cables.filter(cable => splitOutJack(cable.fromJack)?.module === address)
    const incoming = patch.cables.filter(cable => splitInJack(cable.toJack)?.module === address)
    if (!outgoing.length && !incoming.length) return []
    const receivers = new Map<string, { name: string; working: Set<string> | null }>()
    for (const cable of outgoing) {
      const target = splitInJack(cable.toJack)
      const owner = target && parseModuleAddr(target.module)
      if (owner?.kind !== 'group') continue
      const group = rack.groups.find(item => item.id === owner.id)
      // Two cables into one group can name different members of it.
      const working = group ? receivers.get(owner.id)?.working ?? new Set<string>() : null
      if (group) for (const { name, status } of reachedMembers(cable, group.members)) {
        if (status === 'IDLE' || status === 'BUSY') working?.add(name)
      }
      receivers.set(owner.id, { name: group?.name || owner.id, working })
    }
    return [{
      id: patch.id, name: patch.name || patch.id, enabled: patch.enabled,
      operatorOnly: patchRequiresOperatorAuthority(patch),
      incoming: incoming.length, outgoing: outgoing.length,
      receivers: [...receivers.values()].map(({ name, working }) => ({ name, workers: working?.size ?? null })),
      silent: outgoing.filter(cable => cable.fromJackProduced === false).length,
    }]
  })
  return { matches, incomplete: rack.refusedPatches.length > 0 || rack.refusedGroups.length > 0 }
}

/** Trace the exact output of this installation. A saved route and the last signal on it
 * do not establish that a particular order was received or finished. */
export function workshopRoutes(target: ConnectionTarget, outlets: readonly Outlet[], rack: Wiring) {
  const address = moduleAddrKey({ kind: 'addon', ...target })
  const incomplete = rack.refusedPatches.length > 0 || rack.refusedGroups.length > 0
  return outlets.map(({ port, label }) => {
    const paths = rack.patches.flatMap(patch => patch.cables.flatMap(cable => {
      const from = splitOutJack(cable.fromJack)
      if (from?.module !== address || from.port !== port) return []
      const to = splitInJack(cable.toJack)
      const owner = to && parseModuleAddr(to.module)
      const group = owner?.kind === 'group' ? rack.groups.find(g => g.id === owner.id) : undefined
      const keeper = owner?.kind === 'keeper' ? owner.name : undefined
      const members = group ? reachedMembers(cable, group.members) : []
      const dispatch = group && to?.port === 'dispatch_one'
      const issue = !patch.enabled ? '패치 꺼짐' : cable.fromJackProduced === false ? '보낼 신호 없음'
        : keeper && to?.port === 'inbox' ? null
        : owner?.kind !== 'group' ? '중간 연결 확인 필요'
        : !group ? '그룹 정보 없음' : !members.length ? '담당자 없음'
        : !dispatch ? '전달 방식 확인 필요' : null
      return [{ id: cable.id, patchId: patch.id, patch: patch.name || patch.id, issue,
        destination: group?.name || (owner?.kind === 'group' ? owner.id : keeper || to?.module),
        keeper, members, last: cable.lastFiredAt,
        conditional: Boolean(cable.gate || (cable.whenFilter && cable.whenFilter !== 'any') || cable.excludeActor),
        wake: cable.wake, produced: cable.fromJackProduced }]
    }))
    return { port, label, paths, incomplete }
  })
}
type Routes = ReturnType<typeof workshopRoutes>
const mode = { NOW: '즉시 호출', AT_TICK: '다음 주기에 호출', CARRY: '다음 작업에 포함', STEER: '진행 중인 작업에 전달' }
const presence = { IDLE: '대기', BUSY: '작업 중', STOPPED: '현재 멈춤' }
function RouteList({ routes }: { routes: Routes }) {
  if (!routes.length) return null
  return html`<div className="lw-wiring">
    <p>작업별 자동 전달 경로입니다. 필요할 때만 실행하는 Keeper는 지금 멈춰 있을 수 있습니다.</p>
    <ol>${routes.map(row => html`<li key=${row.port}>
      <strong>${row.label}</strong>
      ${!row.paths.length && html`<span className="lane-setup-warn">${row.incomplete ? '경로 확인 불가' : '직접 연결 없음'} · ${row.port}</span>`}
      ${row.paths.map(path => html`<div key=${JSON.stringify([path.patchId, path.id])}>
        <div className="lw-row">
          <b>${path.destination}</b>
          <span className=${path.issue ? 'lane-setup-warn' : ''}>${path.issue ??
            [mode[path.wake], path.conditional && '조건부', path.produced === undefined && '신호 확인 전'].filter(Boolean).join(' · ')}</span>
        </div>
        ${path.members.map(member => html`<a key=${member.name} href=${'#' + keeperPath(member.name, 'config')}>
          ${member.name} · ${presence[member.status]} · 모델과 설정 →</a>`)}
        ${path.keeper && html`<a href=${'#' + keeperPath(path.keeper, 'config')}>모델과 설정 →</a>`}
        <div className="lw-row">
          <small>${path.last ? '마지막 신호 ' + formatTimestampKo(path.last) : '기록된 신호 없음'}</small>
          <a href=${'#' + patchbayPath(path.patchId)}>${path.patch} 열기 →</a>
        </div>
      </div>`)}
    </li>`)}</ol>
  </div>`
}

type Lookup = { kind: 'idle' | 'loading' | 'failed' } |
  { kind: 'read'; readAt: number; data: ReturnType<typeof connectionSummary>; routes: Routes }

export function Connections({ target, epoch, outlets, since }: {
  readonly target: ConnectionTarget; readonly epoch: number; outlets?: readonly Outlet[]; since?: number
}) {
  const single = since !== undefined ? outlets?.[0] : undefined
  const [state, setState] = useState<Lookup>({ kind: 'idle' })
  const session = authSession.value
  const writable = canWriteWorkspaceContent(session)
  const reading = useRef<AbortController | null>(null)
  useEffect(() => () => { reading.current?.abort() }, [])

  async function inspect() {
    if (!isEpochCurrent(epoch) || reading.current) return
    const task = new AbortController()
    reading.current = task
    setState({ kind: 'loading' })
    try {
      const { defaultPatchbayTransport } = await import('../../patchbay/patchbay-relay')
      if (task.signal.aborted || !isEpochCurrent(epoch)) return
      const result = await defaultPatchbayTransport.loadSnapshot(task.signal)
      if (task.signal.aborted || !isEpochCurrent(epoch)) return
      setState(result.ok ? { kind: 'read', readAt: Date.now() / 1000, data: connectionSummary(target, result.value),
        routes: workshopRoutes(target, outlets ?? [], result.value) } : { kind: 'failed' })
    } catch {
      if (!task.signal.aborted && isEpochCurrent(epoch)) setState({ kind: 'failed' })
    } finally {
      if (reading.current === task) reading.current = null
    }
  }

  return html`
    <div className=${single ? 'lane-setup lane-setup-links' : 'lane-setup-links'}>
      <div className="lw-row">
        ${single && since !== undefined
          ? html`<small>${single.label} · ${formatTimestampKo(since)}부터 배정 대기</small>`
          : html`<b>누가 다음 작업을 받습니까?</b>`}
        <button className="btn-ghost" type="button" onClick=${() => void inspect()} disabled=${state.kind === 'loading'}>
          ${state.kind === 'idle' ? single ? '이 단계의 연결 확인' : '연결 확인' : state.kind === 'loading' ? '확인 중…' : '다시 확인'}
        </button>
      </div>
      ${!single && html`<p>Patchbay에서 Add-on이 보내는 신호와 담당자를 연결합니다. 연결을 확인해도 작업이 실행되지는 않습니다.</p>`}
      <div role="status">
        ${state.kind === 'failed' && html`<p className="lane-setup-warn">연결 정보를 읽지 못했습니다. 권한과 접속 상태를 확인하세요.</p>`}
        ${state.kind === 'read' && html`
          ${state.data.incomplete && html`<p className="lane-setup-warn">일부 설정을 읽을 수 없어 확인된 연결만 표시합니다.</p>`}
          <small>${formatTimestampKo(state.readAt)} 조회 · 직접 연결된 그룹의 상태입니다. 실제 전달 여부는 작업 기록에서 확인하세요.</small>
          ${!state.routes.length && !state.data.matches.length && !state.data.incomplete && html`<p>이 설치에 연결된 패치를 찾지 못했습니다.
            ${writable ? '작업을 자동으로 넘기려면 Patchbay를 열어 연결하세요.' : '관리자에게 연결을 요청하세요.'}</p>`}
          <${RouteList} routes=${state.routes} />
          ${!single && state.data.matches.length > 0 && html`<details open=${!state.routes.length}>
            <summary>패치별 전체 연결</summary>
            <ul>${state.data.matches.map(patch => html`
              <li key=${patch.id}>
                <div className="lw-row">
                  <a href=${`#${patchbayPath(patch.id)}`}>${patch.name} 열기 →</a>
                  <b>${patch.enabled ? '켜짐' : '꺼짐'}</b>
                </div>
                <p>${patch.enabled ? `받는 연결 ${patch.incoming}개 · 보내는 연결 ${patch.outgoing}개`
                  : !writable || (patch.operatorOnly && !canAccessAdmin(session))
                    ? '이 패치가 꺼져 있습니다. 관리자에게 활성화를 요청하세요.'
                    : '지금은 이 패치로 전달되지 않습니다. 패치 활성화 스위치를 켜고 저장하세요.'}</p>
                ${patch.silent > 0 && html`<p className="lane-setup-warn">신호를 만들 수 없는 연결이 ${patch.silent}개 있습니다.</p>`}
                ${patch.receivers.map((receiver, i) => html`
                  <div key=${i} className="lw-row">
                    <span>${receiver.name}</span>
                    <span className=${receiver.workers ? '' : 'lane-setup-warn'}>
                      ${receiver.workers === null ? '담당자 정보 없음' : receiver.workers === 0 ? '실행 중인 담당자 없음' : `실행 중 ${receiver.workers}명`}
                    </span>
                  </div>
                `)}
              </li>
            `)}
          </ul></details>`}
        `}
      </div>
      ${(!single || state.kind === 'read' || state.kind === 'failed') && html`<a href=${`#${patchbayPath()}`}>Patchbay 열기 →</a>`}
    </div>
  `
}

interface Props {
  readonly module: RackModule
  readonly epoch: number
  readonly admin: boolean
  readonly settings: boolean
  readonly workshop: boolean
  readonly outlets?: readonly Outlet[]
}
function statusOf(module: RackModule) {
  if (module.enabled === false) return '사용 설정이 꺼져 있습니다.'
  if (module.workerHidden) return '실행 정보에 접근할 권한이 없습니다.'
  if (module.application === 'starting') return 'Add-on이 시작되는 중입니다.'
  if (module.application === 'cleaning') return '이전 실행을 정리하는 중입니다.'
  if (module.lamp === 'trouble' || module.application === 'failed') return 'Add-on 실행에 문제가 있습니다. 상세 정보에서 원인을 확인하세요.'
  if (module.instance && isServingWorker(module.instance)) return 'Add-on이 실행 중입니다.'
  return '실행 중인 Add-on을 확인할 수 없습니다.'
}

export function AddonSetup({ module, epoch, admin, settings, workshop, outlets }: Props) {
  const { installationId, runId } = module
  return html`
    <section className="lane-setup" aria-label="Add-on 연결 안내">
      <div>
        <div className="lw-row">
          <h3>${module.title}</h3>
          ${installationId && (settings
            ? html`<a href=${`#${entityPath(ROUTE.lanesAddons, installationId)}`}>${workshop ? '질문 작업실 열기' : '작업 화면 열기'} →</a>`
            : admin && module.declared && html`<a href=${`#${addonSettingsPath(installationId)}`}>사용 설정 열기 →</a>`)}
        </div>
        <p>${statusOf(module)}</p>
        ${module.declared && html`<small>${admin ? '켜기와 끄기는 서버가 저장된 설정을 다시 읽은 뒤 반영됩니다.' : '사용 설정은 관리자가 변경할 수 있습니다.'}</small>`}
      </div>
      ${installationId && runId
        ? html`<${Connections} key=${JSON.stringify([epoch, runId, installationId, module.instance?.incarnation,
            module.sourceRevision, module.enabled, module.application, outlets])} outlets=${outlets}
            target=${{ installationId, runId }} epoch=${epoch} />`
        : html`<p>자동 연결을 확인하려면 Add-on의 설치와 실행 묶음을 먼저 확인하세요.</p>`}
      <details>
        <summary>Lane, Add-on, Patchbay란 무엇입니까?</summary>
        <dl>
          <dt>Lane</dt><dd>함께 일할 도구와 담당자를 모은 작업 공간입니다.</dd>
          <dt>Add-on</dt><dd>질문을 받거나 결과를 만드는 확장 기능입니다.</dd>
          <dt>Patchbay</dt><dd>어떤 일이 생겼을 때 다음 작업을 누구에게 넘길지 정하는 곳입니다.</dd>
          <dt>Keeper</dt><dd>넘겨받은 작업을 수행하는 담당자입니다. 실행 중이어도 아직 내 요청을 받지 않았을 수 있습니다.</dd>
        </dl>
      </details>
    </section>
  `
}
