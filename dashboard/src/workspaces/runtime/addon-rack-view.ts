/**
 * Lanes → Add-ons: the rack and the facts of one module, drawn from the
 * model in `addon-rack.ts`. A lamp is always written out next to its colour.
 */

import { html } from '../../lib/html'
import { shortIdentifier } from '../../lib/short-id'
import { patchbayPath } from '../../routes/paths'
import { LaneAddonCategoryTitled } from '../../shell/lane-addon-category-glyph'
import { readLaneAddonCategory } from '../../shell/lane-addon-menu'
import { useId, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import { formatTimeHms } from '../../lib/format-time'
import { DECLARATION_STATE_LABEL } from './addon-configuration'
import { AddonDeclarationRemoval } from './addon-declaration-removal'
import { effectsOf, modulesOf, type Rack, type RackCable, type RackContribution, type RackEffect, type RackModule, type RackRecordKind, type RackSourceKind, type RackTrigger, type RackVisibility, type RackWiring } from './addon-rack'
import {
  reachesKeeper, subscribedKeepers, subscriptionAtDestination, subscriptionState, type LaneSubscription, type SubscriptionLink, type SubscriptionState,
} from './addon-subscriptions'
import { isServingWorker, type LaneAddonConfiguration } from './types'
import { workshopOffer } from './addon-workshop-model'
import { actionSchemaOf } from './addon-instance-detail'
import { restartRequestOf } from './addon-restart'
import { lampOf, purposeOf, roleOf, servingIds, status } from './addon-overview'

type OutputCable = Extract<RackCable, { kind: 'lane_output' }>
type JoinState = OutputCable['state']
type DisplayCable = Omit<OutputCable, 'state'> & { readonly state: JoinState | 'inactive' }

interface DrawnCable {
  readonly key: string
  /** A lane output joins two modules; a subscription joins a module to a Keeper. */
  readonly kind: 'lane_output' | 'subscription'
  readonly state: DisplayCable['state'] | SubscriptionState
  readonly lit: boolean
  readonly from: readonly [number, number]
  readonly to: readonly [number, number]
  readonly path: string
}

/** Keep cross-row cables in the gaps between panels. Long runs use the outside gutter. */
const JACK_INSET = 14
function routeCable(origin: DOMRect, source: DOMRect, target: DOMRect, keeper = false) {
  const x1 = source.right - JACK_INSET - origin.left
  const x2 = target.left + (keeper ? target.width / 2 : JACK_INSET) - origin.left
  const down = target.top >= source.bottom
  const up = target.bottom <= source.top
  const y1 = (down ? source.bottom : source.top) - origin.top
  const y2 = (up ? target.bottom : target.top) - origin.top
  const start = y1 + (down ? 11 : -11)
  const end = y2 + (up ? 11 : -11)
  const bend = !down && !up
    ? `C ${x1} ${y1 - 19}, ${x2} ${y2 - 19},${x2} ${y2}`
    : Math.abs(y1 - y2) < 38
      ? `C ${x1} ${start}, ${x2} ${end},${x2} ${y2}`
      : `V ${start} H ${origin.width - 4} V ${end} H ${x2} V ${y2}`
  return { from: [x1, y1], to: [x2, y2], path: `M ${x1} ${y1} ${bend}` } as const
}

/**
 * Where each cable starts and ends, measured from the drawn panels and Keeper jacks. They are laid out by CSS, so
 * their places are read from the DOM after layout and again whenever the rack changes size or what it draws
 * changes: a panel added to a row moves its neighbours without changing the size of the rack.
 */
function useDrawnCables(cables: readonly DisplayCable[], links: readonly SubscriptionLink[], selectedModuleId: string | null, drawnThings: string) {
  const rackRef = useRef<HTMLDivElement>(null)
  const [drawn, setDrawn] = useState<readonly DrawnCable[]>([])
  const wanted = cables.flatMap((cable) => cable.fromModuleId === null ? [] : [{ ...cable, fromModuleId: cable.fromModuleId }])
  const subscribed = links.flatMap((link) => link.moduleId === null ? [] : [{ link, moduleId: link.moduleId }])
  const signature = [
    ...wanted.map((cable) => `${cable.fromModuleId}>${cable.toModuleId}:${cable.sourceId}:${cable.state}`),
    ...subscribed.map(({ link, moduleId }) => `${moduleId}>keeper ${link.subscription.keeperName}:${link.subscription.outputId}:${subscriptionState(link)}`),
  ].join('|')
  useLayoutEffect(() => {
    const rack = rackRef.current
    if (rack === null || !signature) {
      setDrawn(old => old.length ? [] : old)
      return undefined
    }
    const measure = () => {
      const origin = rack.getBoundingClientRect()
      const placed = (selector: string, nameOf: (element: HTMLElement) => string | undefined) => {
        const places = new Map<string, DOMRect>()
        for (const element of rack.querySelectorAll<HTMLElement>(selector)) places.set(nameOf(element) ?? '', element.getBoundingClientRect())
        return places
      }
      const panels = placed('[data-module-id]', (element) => element.dataset.moduleId)
      const jacks = placed('[data-keeper-jack]', (element) => element.dataset.keeperJack)
      setDrawn([
        ...wanted.flatMap((cable): DrawnCable[] => {
          const from = panels.get(cable.fromModuleId)
          const to = panels.get(cable.toModuleId)
          if (from === undefined || to === undefined) return []
          return [{
            key: `${cable.fromModuleId}>${cable.toModuleId}:${cable.sourceId}`,
            kind: 'lane_output',
            state: cable.state,
            lit: selectedModuleId === cable.fromModuleId || selectedModuleId === cable.toModuleId,
            ...routeCable(origin, from, to),
          }]
        }),
        ...subscribed.flatMap(({ link, moduleId }): DrawnCable[] => {
          const from = panels.get(moduleId)
          const to = jacks.get(link.subscription.keeperName)
          if (from === undefined || to === undefined) return []
          return [{
            key: `${moduleId}>keeper ${link.subscription.keeperName}:${link.subscription.outputId}`,
            kind: 'subscription',
            state: subscriptionState(link),
            lit: selectedModuleId === moduleId,
            ...routeCable(origin, from, to, true),
          }]
        }),
      ])
    }
    measure()
    if (typeof ResizeObserver === 'undefined') return undefined
    const observer = new ResizeObserver(measure)
    observer.observe(rack)
    return () => observer.disconnect()
  }, [signature, selectedModuleId, drawnThings])
  return { rackRef, drawn }
}

const CONTRIBUTION_LABEL: Readonly<Record<RackContribution, string>> = { observe: '관측', derive: '가공', act: '조작' }
const SOURCE_LABEL: Readonly<Record<Exclude<RackSourceKind, 'lane_output'>, string>> = {
  snapshot_file: '파일', msx_capture: 'MSX 화면', dos_capture: 'DOS 화면', browser_document: '브라우저 문서',
}
const RECORD_LABEL: Readonly<Record<RackRecordKind, string>> = { board: 'Board', repository: '저장소', wiki: 'Wiki', github_pulls: 'GitHub PR', artifacts: '게시된 Artifact', tasks: 'Task', goals: 'Goal', world_memory: 'World Memory' }
const JOIN_LABEL: Readonly<Record<JoinState, string>> = {
  connected: '이어짐',
  visibility_refused: '보내는 모듈의 읽기 범위가 더 좁아 받지 못함',
  other_run: '다른 묶음이라 받지 못함',
  producer_stopped: '보내는 모듈이 꺼져 있음',
  producer_missing: '보내는 모듈이 없음',
  producer_ambiguous: '같은 이름으로 도는 worker가 여럿이라 받지 못함',
}
const REFRESH_LABEL: Readonly<Record<RackWiring['refreshPolicy'], string>> = { every_hint: '신호가 올 때마다', source_changes: '소스가 바뀐 때만' }
const VISIBILITY_LABEL: Readonly<Record<RackVisibility['kind'], string>> = { shared: '모두', operator: '운영자만', keeper: 'Keeper 하나만' }

const TRIGGER_LABEL: Readonly<Record<RackTrigger, string>> = {
  keeper_tool: 'Keeper 도구가 끝나거나 Machine·Browser가 바뀔 때마다',
  msx_change: 'MSX 조작이 끝날 때마다',
  dos_change: 'DOS 조작이 끝날 때마다',
  browser_change: 'Browser 조작이 끝날 때마다',
}

/** What a lane-output input does, in the words of the server's join. Each follows the name of the producer. */
const FOLLOW_LABEL: Readonly<Record<JoinState, string>> = {
  connected: '가 새 관측을 남기면 깨어나 다시 읽음',
  visibility_refused: '의 읽기 범위가 이 모듈보다 좁아, 깨어나도 받지 못함',
  producer_stopped: '가 꺼져 있음 · 다시 켜져 새 관측을 남기면 깨어나 다시 읽음',
  other_run: '는 다른 묶음이라 새 관측을 남겨도 이 모듈을 깨우지 않음',
  producer_missing: '라는 설치가 없어 깨어날 일이 없음',
  producer_ambiguous: '로 붙은 worker가 여럿이라 깨어나도 읽지 못함',
}

function toolsLine(effect: Extract<RackEffect, { kind: 'tools_offered' }>): string {
  switch (effect.readers) {
    case 'every_keeper': {
      const clash = effect.clashing.length === 0 ? '' : ` · 그중 ${effect.clashing.join(' ')}은(는) 다른 모듈과 겹쳐 양쪽 다 빠짐`
      return `Keeper의 도구 찾기에 이름 ${effect.count}개를 내놓음${clash}`
    }
    case 'one_keeper': {
      const clash = effect.clashing.length === 0 ? '' : ` · 그중 ${effect.clashing.join(' ')}은(는) 그 Keeper가 읽는 다른 모듈과 겹쳐 빠짐`
      return `읽을 수 있는 Keeper의 도구 찾기에만 이름 ${effect.count}개를 내놓음${clash}`
    }
    case 'operator_only':
      return `도구 이름 ${effect.count}개 · 운영자만 읽는 설치라 Keeper의 도구 찾기에는 나오지 않음`
    case 'browser_host':
      return `도구 이름 ${effect.count}개 · Browser host만 부르고 Keeper의 도구 찾기에는 나오지 않음`
    case 'unknown':
      return `도구 이름 ${effect.count}개 · 읽기 범위가 아직 정해지지 않았음`
  }
}

function effectLine(effect: RackEffect) {
  switch (effect.kind) {
    case 'runs_on':
      return html`${TRIGGER_LABEL[effect.trigger]} <span className="mono">${effect.sourceId}</span> 를 다시 읽음`
    case 'follows':
      return html`<span className="mono">${effect.installationId}</span> ${FOLLOW_LABEL[effect.join]}`
    case 'equal_input':
      return effect.runs
        ? '다시 읽은 내용이 지난번과 같아도 worker가 돎'
        : '다시 읽으라는 신호에는, 읽은 내용이 지난번과 같으면 worker를 돌리지 않음'
    case 'records_read':
      return `운영자 권한으로 기록을 읽음${effect.mayReachModel ? ' · 읽은 글이 모델로 갈 수 있음' : ''}${effect.mayReachSearch ? ' · 웹 검색 질의로 나갈 수 있음' : ''}`
    case 'model_asked':
      return html`모델에 답을 청함 <span className="mono">${effect.outputs.join(' ')}</span>`
    case 'host_sampling':
      return 'worker가 host의 모델에 직접 물을 수 있음'
    case 'web_search':
      return 'worker가 host에 웹 검색을 청할 수 있음'
    case 'tools_offered':
      return toolsLine(effect)
    case 'wakes': {
      const woken = effect.moduleIds.length === 0 ? null
        : html`새 관측을 남길 때마다 <span className="mono">${effect.moduleIds.join(' ')}</span> 를 깨움`
      const failed = effect.failedModuleIds.length === 0 ? null
        : html`실패한 채 붙어 있는 <span className="mono">${effect.failedModuleIds.join(' ')}</span>은(는) worker가 아직 돌고 있을 때만 깨움`
      return html`${woken}${woken !== null && failed !== null ? ' · ' : ''}${failed}`
    }
  }
}

function moveNote(links: readonly SubscriptionLink[], subscription: LaneSubscription, runId: string): string {
  const target = subscriptionAtDestination(links, subscription, runId)
  return target
    ? ` · 이 묶음의 기존 구독을 유지함 (읽은 위치와 ${target.wake ? '깨우기 켜짐' : '참조만'} 설정 유지)`
    : ' · 옮긴 구독은 이 묶음의 관측을 처음부터 읽음'
}

/** Where a Keeper stands in the observations of an output it subscribes to. */
function readingText(link: SubscriptionLink): string {
  const { reading } = link
  if (reading !== null && reading.kind === 'unavailable') return `읽지 못함 · ${reading.reason}`
  // What the server sent was read with the operator's access, which says nothing of a Keeper that may not read the module.
  if (link.keeperMayRead === false) return '이 Keeper는 이 모듈을 읽을 수 없음 · 모듈의 읽을 수 있는 사람에 들지 않음'
  if (link.workerChanged) return 'worker가 바뀜 · 읽은 위치 미확인'
  if (reading === null) return '읽는 자리 모름'
  return `${reading.newObservations ? '안 읽은 관측 있음' : '다 읽음'} ${reading.afterSequence}/${reading.latestSequence}${reading.replaced ? ' · worker가 바뀜' : ''}`
}

export { shortIdentifier }

function shortDirectoryTail(path: string): string {
  const parts = path.split('/').filter(Boolean)
  return parts.length > 2 ? parts.slice(-2).join('/') : path
}

function fileName(path: string): string {
  const slash = path.lastIndexOf('/')
  return slash < 0 ? path : path.slice(slash + 1)
}

function readableWiring(module: RackModule): RackWiring | null {
  return module.wiring !== null && module.wiring.ok ? module.wiring.value : null
}

function browserSpace(module: RackModule) {
  const connections = module.browser?.connections
  return connections?.length === 1 ? connections[0]?.space ?? null : null
}

/** UUIDv7 prefixes are timestamps. Keep the exact worker id visible when
 * neither a declaration nor a unique Space distinguishes a separate worker. */
function browserCaption(module: RackModule, modules: readonly RackModule[]): string {
  const space = browserSpace(module)
  const connections = module.browser?.connections
  const identity = module.declared ? `선언 ${module.id}`
    : space === null || modules.some((other) => other.id !== module.id && browserSpace(other)?.id === space.id)
      ? `별도 워커 ${module.id}` : '별도 워커'
  const detail = space !== null ? `공간 #${space.id}`
    : !module.live ? '보관됨'
      : connections == null ? '연결 미확인'
        : connections.length === 0 ? '연결 없음' : `연결 ${connections.length}개`
  return `${identity} · ${detail}`
}

function acceptsQuestions(module: RackModule) {
  return module.instance && isServingWorker(module.instance) && !restartRequestOf(module.instance)
    && module.enabled !== false && !module.isWebhookPackage &&
    !module.webhookActions.includes(module.instance.package?.action_tool ?? '') && workshopOffer(actionSchemaOf(module.instance.action_schema))
}

function ModulePanel(props: {
  readonly module: RackModule
  readonly modules: readonly RackModule[]
  readonly selected: boolean
  readonly kbdActive: boolean
  readonly diagram: boolean
  readonly stale: boolean
  readonly role: string
  readonly canAsk: boolean
  readonly onSelect: (id: string) => void
}) {
  const { module } = props
  const wiring = readableWiring(module)
  const browser = module.browser
  const space = browserSpace(module)
  const disambiguate = props.diagram || props.modules.some(other => other !== module && other.title === module.title)
  const purpose = purposeOf(module)
  const purposeTitle = [props.role, props.canAsk ? '질문하기 · 진행 상황 보기 →' : purpose].filter(Boolean).join(' ')
  const state = props.stale ? '갱신 실패' : status(module)
  const lamp = lampOf(module, props.stale)
  return html`
    <button type="button" className="rack-module" data-module-id=${module.id} data-instance-id=${module.instance?.instance_id}
      data-browser=${browser !== null} data-lamp=${lamp} aria-pressed=${props.selected} data-kbd-cursor=${props.kbdActive ? 'true' : undefined} data-opens-detail onClick=${() => props.onSelect(module.id)}>
      <span className="rack-module-top">
        <span className="rack-lamp" aria-hidden="true"></span>
        <span>${state}</span>
        ${module.openAsks > 0 && html`<span className="rack-module-ask">질문 ${module.openAsks}</span>`}
      </span>
      <span className="rack-module-title">
        <${LaneAddonCategoryTitled} category=${readLaneAddonCategory(module.uiCategory)} says=${true}>${space?.name ?? module.title}<//>
      </span>
      ${browser !== null && html`
        <span className="rack-module-id" title=${module.id}>
          ${browserCaption(module, props.modules)}
        </span>
      `}
      ${browser === null && disambiguate && module.title.toLowerCase() !== module.id.toLowerCase() && html`<span className="rack-module-id mono">${module.id}</span>`}
      ${!props.diagram && browser === null && html`<span className="rack-purpose" title=${purposeTitle || undefined}>
        ${props.role && html`<b>${props.role}</b>`}
        ${props.canAsk ? html`<span className="lw-launch">질문하기 · 진행 상황 보기 →</span>` : purpose}
      </span>`}
      ${props.diagram && browser === null && html`<span className="rack-module-jacks">
        ${wiring !== null
          ? `입력 ${wiring.inputs.length + wiring.records.length} · 출력 ${wiring.outputs.length}${wiring.exportedTools.length ? ` · 도구 ${wiring.exportedTools.length}` : ''}`
          : module.wiring === null ? '연결 모름' : '연결 읽기 실패'}
      </span>`}
    </button>
  `
}

export interface AddonRackViewProps {
  readonly allowQuestions?: boolean
  readonly diagram?: boolean
  readonly stale?: boolean
  /** Filtering the list must not alter the connections or hide duplicate names. */
  readonly completeRack?: Rack
  readonly rack: Rack
  readonly configuration: LaneAddonConfiguration | null
  readonly selectedModuleId: string | null
  readonly kbdActiveModuleId?: string | null
  readonly filterActive?: boolean
  readonly onClearFilter?: () => void
  readonly onSelect: (moduleId: string) => void
  /** Keeper subscriptions beside the modules they read; null when they were not read. */
  readonly subscriptions: readonly SubscriptionLink[] | null
  /**
   * When the subscriptions were read, in milliseconds. They are not read again each time the Lanes change, so
   * where a Keeper stands is as of this time.
   */
  readonly subscriptionsReadAt: number | null
  /** null when this session may not change subscriptions, or they were not read. */
  readonly subscriptionEditing: SubscriptionEditing | null
  /** Called when a refused file was removed here; null when this session may not remove one. */
  readonly onDeclarationRemoved: (() => void) | null
}

/** Changing the subscription configuration. Each change saves the whole configuration; `busy` while one is out. */
export interface SubscriptionEditing {
  readonly busy: boolean
  readonly subscribe: (subscription: LaneSubscription) => void
  readonly unsubscribe: (subscription: LaneSubscription) => void
  /** Makes a subscription name another run: the one its module is in now. */
  readonly move: (subscription: LaneSubscription, runId: string) => void
  /** Toggles whether new observations enqueue a one-shot wake schedule for the Keeper. */
  readonly setWake: (subscription: LaneSubscription, wake: boolean) => void
}

function WakeToggleButton(props: { readonly subscription: LaneSubscription; readonly editing: SubscriptionEditing }) {
  const { subscription, editing } = props
  const nextWake = !subscription.wake
  return html`
    <button
      type="button"
      className="btn-ghost rack-unsubscribe"
      disabled=${editing.busy}
      aria-pressed=${subscription.wake}
      data-toggle-wake=${subscription.keeperName}
      aria-label=${`Keeper ${subscription.keeperName}의 ${subscription.outputId} 구독 새 관측 시 깨우기`}
      onClick=${() => editing.setWake(subscription, nextWake)}
    >
      ${subscription.wake ? '깨우기 끄기' : '새 관측 시 깨우기'}
    </button>
  `
}

function UnsubscribeButton(props: { readonly subscription: LaneSubscription; readonly editing: SubscriptionEditing }) {
  const { subscription, editing } = props
  return html`
    <button type="button" className="btn-ghost rack-unsubscribe" disabled=${editing.busy}
      aria-label=${`Keeper ${subscription.keeperName}의 ${subscription.outputId} 구독 삭제`}
      onClick=${() => editing.unsubscribe(subscription)}>삭제</button>
  `
}

/** The Keeper is named by hand: the server does not check the name, and the names already subscribed are offered. */
function SubscribeForm(props: {
  readonly output: string
  readonly knownKeepers: readonly string[]
  readonly busy: boolean
  readonly onSubscribe: (keeperName: string, wake: boolean) => void
}) {
  const [name, setName] = useState('')
  const [wake, setWake] = useState(false)
  const listId = useId()
  const keeperName = name.trim()
  return html`
    <form className="rack-subscribe" data-subscribe-output=${props.output}
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (props.busy || keeperName === '') return
        props.onSubscribe(keeperName, wake)
        setName('')
        setWake(false)
      }}>
      <input type="text" list=${listId} value=${name} placeholder="Keeper 이름" disabled=${props.busy}
        aria-label=${`${props.output} 구독 Keeper`}
        onInput=${(event: SyntheticEvent) => setName((event.currentTarget as HTMLInputElement).value)} />
      <datalist id=${listId}>${props.knownKeepers.map((keeper) => html`<option key=${keeper} value=${keeper}></option>`)}</datalist>
      <label className="rack-subscribe-wake">
        <input type="checkbox" checked=${wake} disabled=${props.busy}
          onChange=${(event: SyntheticEvent) => setWake((event.currentTarget as HTMLInputElement).checked)} />
        <span>깨우기</span>
      </label>
      <button type="submit" className="btn-ghost" disabled=${props.busy || keeperName === ''}>구독 추가</button>
    </form>
  `
}

export function AddonRackView(props: AddonRackViewProps) {
  const { rack, configuration } = props
  const modules = modulesOf(rack)
  const all = props.completeRack ?? rack
  const allModules = modulesOf(all)
  const active = servingIds(all)
  const diagram = props.diagram === true
  const panel = (module: RackModule) => {
    const canAsk = !!(props.allowQuestions && acceptsQuestions(module))
    const button = html`
      <${ModulePanel} key=${module.id} module=${module} modules=${allModules} selected=${module.id === props.selectedModuleId}
        diagram=${diagram} stale=${props.stale === true} role=${props.stale || diagram ? '' : roleOf(module, all, active)}
        kbdActive=${module.id === props.kbdActiveModuleId} canAsk=${canAsk} onSelect=${props.onSelect} />
    `
    return canAsk && !diagram
      ? html`<section key=${module.id} className="rack-workshop" aria-label="질문으로 시작하기">${button}</section>`
      : button
  }
  const section = (label: string, name: string | null, members: readonly RackModule[]) => {
    const browsers = name !== null && members.every((module) => module.browser !== null)
    const heading = browsers ? '브라우저' : label
    return html`
      <section key=${name ?? label} className="rack-group" data-run-id=${name ?? undefined} data-browsers=${browsers} aria-label=${name === null ? heading : `${heading} ${name}`}>
        <header className="rack-group-h">
          <span>${heading}</span>
          ${name !== null && html`<span className="mono">${name}</span>`}
          ${browsers && !props.stale && html`<span>선언 ${members.filter((module) => module.declared).length}개 · 실행 중인 워커 ${members.filter(member => active.has(member.id)).length}개</span>`}
        </header>
        <div className="rack-row">
          ${members.map(panel)}
        </div>
      </section>
    `
  }
  const moduleCount = modules.length
  const links = props.subscriptions ?? []
  const keepers = subscribedKeepers(links)
  // A subscription that names an installation and run no module of the rack has.
  const dangling = links.filter((link) => link.moduleId === null)
  const visibleCables = diagram && !props.stale
  const { rackRef, drawn } = useDrawnCables(
    visibleCables ? rack.cables.flatMap((wire): DisplayCable[] => {
      if (wire.kind !== 'lane_output') return []
      if (wire.state !== 'connected') return [wire]
      return wire.fromModuleId && active.has(wire.fromModuleId) && active.has(wire.toModuleId)
        ? [wire] : [{ ...wire, state: 'inactive' }]
    }) : [],
    visibleCables ? links : [],
    props.selectedModuleId,
    [...modules.map((module) => module.id), ...keepers].join('|'),
  )
  return html`
    <div className="rack" data-view=${diagram ? 'diagram' : 'list'} data-testid="addon-rack" ref=${rackRef}>
      ${visibleCables && html`<svg className="rack-cables" aria-hidden="true">
        ${drawn.map(({ key, kind, state, lit, path, from: [x1, y1], to: [x2, y2] }) => html`
          <g key=${key} className="rack-cable" data-lit=${lit}
            data-join=${kind === 'lane_output' ? state : undefined} data-subscription=${kind === 'subscription' ? state : undefined}>
            <path d=${path} />
            <circle cx=${x1} cy=${y1} r="3" />
            <path d=${`M ${x2 - 4} ${y2 + (y2 < y1 ? 6 : -6)} L ${x2} ${y2} L ${x2 + 4} ${y2 + (y2 < y1 ? 6 : -6)}`} />
          </g>
        `)}
      </svg>`}
      ${configuration !== null && !configuration.complete && html`
        <div className="ap-error" role="status">설정 파일 일부를 읽지 못해 목록에 빠진 Add-on이 있습니다.</div>
      `}
      ${rack.shared.map((group) => section('함께 실행', group.runId, group.modules))}
      ${rack.solo.length > 0 && section('개별 Add-on', null, rack.solo)}
      ${rack.unplaced.length > 0 && section('별도 실행 또는 연결 대기', null, rack.unplaced)}
      ${keepers.length > 0 && html`
        <section className="rack-group rack-keepers" aria-label="Keeper 구독" data-testid="addon-rack-keepers">
          <header className="rack-group-h">
            <span>Keeper</span>
            <span>다음 대화에서 새 결과를 받아 볼 Keeper</span>
            ${props.subscriptionsReadAt !== null && html`
              <span data-testid="addon-subscriptions-read-at">읽는 자리는 ${formatTimeHms(Math.floor(props.subscriptionsReadAt / 1000))}에 읽은 것</span>
            `}
          </header>
          <div className="rack-keeper-row">
            ${keepers.map((keeper) => html`
              <span key=${keeper} className="rack-keeper" data-keeper-jack=${keeper}>
                <span className="mono">${keeper}</span>
                <span>구독 ${links.filter((link) => link.subscription.keeperName === keeper).length}</span>
              </span>
            `)}
          </div>
          ${dangling.map(({ subscription, reading }) => html`
            <div key=${`${subscription.keeperName}:${subscription.runId}:${subscription.installationId}:${subscription.outputId}`}
              className="rack-refused" data-testid="addon-rack-dangling-subscription">
              <span>
                <span className="mono">${subscription.keeperName}</span> 의 구독
                <span className="mono"> ${subscription.installationId}.${subscription.outputId}</span> · 묶음
                <span className="mono"> ${subscription.runId}</span> · 랙에 그런 모듈이 없음
              </span>
              ${reading !== null && reading.kind === 'unavailable' && html`<span className="rack-reason">${reading.reason}</span>`}
              ${props.subscriptionEditing !== null && html`<${UnsubscribeButton} subscription=${subscription} editing=${props.subscriptionEditing} />`}
            </div>
          `)}
        </section>
      `}
      ${rack.refusedFiles.map((line) => html`
        <div key=${line.sourcePath} className="rack-refused" data-testid="addon-rack-refused" title=${line.sourcePath}>
          <span>${fileName(line.sourcePath)} · 읽히지 않음</span>
          ${line.reasons.map((reason) => html`<span key=${reason} className="rack-reason">${reason}</span>`)}
          ${/* A fault that belongs to no file is listed under the folder's path. There is nothing to remove.
               One about a record that a worker left carries its file's path, and the file may be gone: a press says so. */
            props.onDeclarationRemoved !== null && line.sourcePath.endsWith('.toml') && html`
              <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
                <${AddonDeclarationRemoval} sourcePath=${line.sourcePath} installationId=${line.id} disabled=${false}
                  onRemoved=${props.onDeclarationRemoved} />
              </div>
            `}
        </div>
      `)}
      ${moduleCount === 0 && rack.refusedFiles.length === 0 && (props.filterActive === true
        ? html`
            <div className="dtable-absent" data-testid="addon-rack-no-match">조건에 맞는 모듈이 없습니다.</div>
            ${props.onClearFilter && html`
              <button
                type="button"
                className="btn-ghost btn-compact"
                data-testid="addon-rack-clear-filter"
                style=${{ alignSelf: 'flex-start' }}
                onClick=${props.onClearFilter}
              >
                검색어 지우기
              </button>
            `}
          `
        : html`<div className="dtable-absent">선언된 Add-on이 없습니다.</div>`)}
      ${diagram && configuration !== null && html`<div className="rack-directory mono" title=${configuration.directory}>설정 폴더 · ${shortDirectoryTail(configuration.directory)}</div>`}
    </div>
  `
}

function incomingLine(cable: RackCable, active: ReadonlySet<string>) {
  switch (cable.kind) {
    case 'lane_output':
      return html`<span data-from=${cable.installationId} data-join=${cable.state}><span className="mono">${cable.installationId}${cable.outputId === null ? '' : `.${cable.outputId}`}</span> ·
        ${cable.state === 'connected' && (!cable.fromModuleId || !active.has(cable.fromModuleId) || !active.has(cable.toModuleId))
          ? '연결 설정됨 · 실행 상태 확인 필요' : JOIN_LABEL[cable.state]}</span>`
    case 'source':
      return html`${SOURCE_LABEL[cable.source]} <span className="mono">${cable.sourceId}</span>`
    case 'record':
      return html`${RECORD_LABEL[cable.record]} <span className="mono">${cable.sourceId}</span> · 운영자만 읽음`
  }
}

/**
 * What is known while a worker record states another run than the file names, by what the last configuration pass
 * did with the declaration. `failed` has two causes the list does not tell apart: the pass refused the declaration,
 * or the worker that runs failed before the pass read the file. The reasons stand at the top of the card.
 */
const PENDING_RUN_REASON: Readonly<Record<NonNullable<RackModule['application']>, string>> = {
  applied: '서버가 아직 반영하지 않음',
  starting: '서버가 아직 반영하지 않음',
  cleaning: '서버가 아직 반영하지 않음',
  unknown: '서버가 아직 반영하지 않음',
  inactive: '선언이 꺼져 있음',
  failed: '그 묶음에서 돌고 있지 않음 · 선언 상태는 실패',
}

export interface AddonModuleFactsProps {
  readonly module: RackModule
  readonly rack: Rack
  /** Keeper subscriptions beside the modules they read; null when they were not read. */
  readonly subscriptions: readonly SubscriptionLink[] | null
  readonly subscriptionEditing: SubscriptionEditing | null
  /** The run the declaration file names where it is not the run of the worker record; null where they agree or no file was read. */
  readonly pendingRun: string | null
}

export function AddonModuleFacts({ module, rack, subscriptions, subscriptionEditing, pendingRun }: AddonModuleFactsProps) {
  const wiring = readableWiring(module)
  const active = servingIds(rack)
  const peers = rack.shared.find((group) => group.runId === module.runId)?.modules.filter((peer) => peer.id !== module.id) ?? []
  const incoming = rack.cables.filter((cable) => cable.toModuleId === module.id)
  // A reader the server refuses for its run, or cannot tell from another worker, is not listed.
  const readers = (output: string) => rack.cables.flatMap((cable) =>
    cable.kind === 'lane_output' && cable.installationId === module.installationId
      && (cable.state === 'connected' || cable.state === 'producer_stopped')
      && (cable.outputId === output || cable.outputId === null)
      ? [cable.toModuleId]
      : [])
  const worker = module.instance
  const effects = effectsOf(module, rack)
  const subscribers = (subscriptions ?? []).filter((link) => link.moduleId === module.id)
  // A subscription that names this installation in a run it is not in: it reads nothing here.
  const strays = (subscriptions ?? []).filter((link) => link.moduleId === null && link.subscription.installationId === module.installationId)
  // A subscription to an output this module does not have reads nothing; it is listed apart.
  const hasOutput = (link: SubscriptionLink) => wiring !== null && wiring.outputs.includes(link.subscription.outputId)
  // The Keepers that find the references: not one whose subscription the server cannot read, nor one that may not
  // read this module.
  const reachableSubscribers = subscribers.filter((link) => hasOutput(link) && reachesKeeper(link))
  const subscribingKeepers = subscribedKeepers(reachableSubscribers)
  const wakingKeepers = subscribedKeepers(reachableSubscribers.filter((link) => link.subscription.wake))
  // A subscription names an installation and a run; a module that has both can be subscribed to. While the file
  // names a run the server has yet to apply, a subscription made here would name the run the module leaves.
  const subscribable = subscriptionEditing !== null && module.installationId !== null && module.runId !== null && pendingRun === null
    ? { editing: subscriptionEditing, installationId: module.installationId, runId: module.runId }
    : null
  return html`
    <section className="wka-card rack-facts" aria-label=${`${module.title} 모듈`} data-testid="addon-module-facts" data-lamp=${lampOf(module, false)}>
      <div className="wka-h">
        <h2><${LaneAddonCategoryTitled} category=${readLaneAddonCategory(module.uiCategory)} says=${true}>${module.title}<//></h2>
        <span className="rack-module-top"><span className="rack-lamp" aria-hidden="true"></span>${status(module)}</span>
      </div>
      ${module.reasons.map((reason, idx) => html`<div key=${idx} className="rack-reason">${reason}</div>`)}
      <dl className="rack-facts-list">
        <dt>선언</dt>
        <dd title=${module.sourcePath ?? undefined}>
          ${module.sourcePath === null
            ? module.installationId === null
              ? '없음 · 별도 워커'
              : html`목록에 없음 · <span className="mono">${module.installationId}</span> 로 붙은 worker`
            : html`<span className="mono">${fileName(module.sourcePath)}</span>${module.application !== null && ` · ${DECLARATION_STATE_LABEL[module.application]}`}${module.enabled === false && ' · enabled = false'}`}
        </dd>
        <dt>묶음</dt>
        <dd>
          ${module.runId === null
            ? '모름'
            : html`<span className="mono">${module.runId}</span>${peers.length > 0 && html` · 같이 있는 모듈 ${peers.map((peer) => browserSpace(peer)?.name ?? peer.id).join(', ')}`}`}
          ${pendingRun !== null && html`
            <div className="rack-reason" data-testid="addon-module-pending-run">
              선언 파일은 묶음 <span className="mono">${pendingRun}</span> 를 가리킴${module.runId !== null && ` · ${PENDING_RUN_REASON[module.application ?? 'unknown']}`}${module.runId !== null && subscriptionEditing !== null && ' · 그 묶음에서 뜬 뒤에 구독을 더하거나 옮길 수 있음'}
            </div>
          `}
        </dd>
        ${worker !== null && html`
          <dt>worker</dt>
          <dd title=${`${worker.instance_id} · ${worker.phase.kind} · seq ${worker.observation_seq}`}>
            <span className="mono">${module.browser ? worker.instance_id : shortIdentifier(worker.instance_id)}</span>
            ${` · ${!module.live ? '보관됨' : status(module)} · 관측 ${worker.rows_count}건`}
          </dd>
        `}
        ${module.workerHidden && html`<dt>worker</dt><dd>도는 중 · 이 세션은 기록을 읽지 못함</dd>`}
        ${module.wiring !== null && !module.wiring.ok && html`
          <dt>연결</dt><dd className="rack-reason">읽지 못함 · ${module.wiring.error}</dd>
        `}
        ${wiring === null && subscribers.length > 0 && html`
          <dt>구독</dt>
          <dd>${subscribers.map((link) => html`
            <div key=${`${link.subscription.keeperName}:${link.subscription.runId}:${link.subscription.outputId}`}
              data-subscriber=${link.subscription.keeperName} data-subscription="run_unknown">
              Keeper <span className="mono">${link.subscription.keeperName}</span> 가 묶음 <span className="mono">${link.subscription.runId}</span> 의
              <span className="mono"> ${link.subscription.outputId}</span> 를 구독함 ·
              ${module.wiring === null ? ' 이 모듈은 붙은 기록이 없어 묶음과 출력을 확인할 수 없음' : ' 이 모듈의 연결을 읽지 못해 출력을 확인할 수 없음'}
              ${subscriptionEditing !== null && html`<${UnsubscribeButton} subscription=${link.subscription} editing=${subscriptionEditing} />`}
            </div>
          `)}</dd>
        `}
        ${wiring !== null && html`
          <dt>하는 일</dt><dd>${wiring.contributions.map((name) => CONTRIBUTION_LABEL[name]).join(' · ')}</dd>
          <dt>입력</dt>
          <dd>${incoming.length === 0 ? '없음' : incoming.map((cable) => html`<div key=${`${cable.kind}:${cable.sourceId}`}>${incomingLine(cable, active)}</div>`)}</dd>
          <dt>출력</dt>
          <dd>
            ${wiring.outputs.length === 0 ? '없음' : wiring.outputs.map((output) => {
              const isWebhookOutput = module.webhookOutputs.includes(output) || module.isWebhookPackage
              return html`
                <div key=${output}>
                  <span className="mono">${output}</span>${readers(output).length > 0 && ` → ${readers(output).join(', ')}`}
                  ${subscribers.filter((link) => link.subscription.outputId === output).map((link) => html`
                    <div key=${link.subscription.keeperName} className="rack-subscriber"
                      data-subscriber=${link.subscription.keeperName}
                      data-subscription=${subscriptionState(link)}
                      data-subscription-wake=${link.subscription.wake ? 'true' : 'false'}>
                      Keeper <span className="mono">${link.subscription.keeperName}</span> 구독 · ${link.subscription.wake ? '깨우기 켜짐' : '참조만'} · ${readingText(link)}
                      ${isWebhookOutput && html` · <span className="rack-reason">Webhook 출력은 Lane 구독으로 전달되지 않음 (Patchbay 케이블 사용)</span>`}
                      ${subscriptionEditing !== null && !isWebhookOutput && html`<${WakeToggleButton} subscription=${link.subscription} editing=${subscriptionEditing} />`}
                      ${subscriptionEditing !== null && html`<${UnsubscribeButton} subscription=${link.subscription} editing=${subscriptionEditing} />`}
                    </div>
                  `)}
                  ${isWebhookOutput
                    ? html`
                        <div className="rack-webhook-route-hint" data-testid="addon-webhook-output-hint">
                          Webhook 수신 출력은 Lane 구독이 아니라 <strong>Patchbay 케이블</strong>로 Keeper에 전달됩니다.
                          <a href=${'#' + patchbayPath()}>Patchbay에서 연결하기</a>
                        </div>
                      `
                    : subscribable !== null && html`
                        <${SubscribeForm} output=${output} busy=${subscribable.editing.busy}
                          knownKeepers=${subscribedKeepers(subscriptions ?? [])}
                          onSubscribe=${(keeperName: string, wake: boolean) => subscribable.editing.subscribe({
                            keeperName, runId: subscribable.runId, installationId: subscribable.installationId, outputId: output, wake,
                          })} />
                      `}
                </div>
              `
            })}
          </dd>
          ${(strays.length > 0 || subscribers.some((link) => !hasOutput(link))) && wiring !== null && html`
            <dt>끊긴 구독</dt>
            <dd>
              ${subscribers.filter((link) => !hasOutput(link)).map((link) => html`
                <div key=${`${link.subscription.keeperName}:${link.subscription.outputId}`} className="rack-reason"
                  data-subscriber=${link.subscription.keeperName} data-subscription="no_output">
                  Keeper <span className="mono">${link.subscription.keeperName}</span> 가 <span className="mono">${link.subscription.outputId}</span> 를 구독함
                  · 이 모듈에 그런 출력이 없음
                  ${subscriptionEditing !== null && html`<${UnsubscribeButton} subscription=${link.subscription} editing=${subscriptionEditing} />`}
                </div>
              `)}
              ${strays.map(({ subscription }) => html`
                <div key=${`${subscription.keeperName}:${subscription.runId}:${subscription.outputId}`} className="rack-reason">
                  Keeper <span className="mono">${subscription.keeperName}</span> 가 묶음 <span className="mono">${subscription.runId}</span> 의
                  <span className="mono"> ${subscription.outputId}</span>을(를) 구독함 · 이 모듈은 그 묶음에 없음${subscribable !== null && moveNote(subscriptions ?? [], subscription, subscribable.runId)}
                  ${subscribable !== null && html`
                    <button type="button" className="btn-ghost rack-unsubscribe" disabled=${subscribable.editing.busy}
                      data-move-subscription=${subscription.keeperName}
                      aria-label=${`Keeper ${subscription.keeperName}의 ${subscription.outputId} 구독을 이 묶음으로 옮기기`}
                      onClick=${() => subscribable.editing.move(subscription, subscribable.runId)}>이 묶음으로 옮기기</button>
                  `}
                  ${subscriptionEditing !== null && html`<${UnsubscribeButton} subscription=${subscription} editing=${subscriptionEditing} />`}
                </div>
              `)}
            </dd>
          `}
          ${wiring.exportedTools.length > 0 && html`
            <dt>Keeper 도구</dt><dd className="mono">${wiring.exportedTools.join(' ')}</dd>
          `}
          ${wiring.exactOutputs.length > 0 && html`
            <dt>모델에 묻는 것</dt><dd className="mono">${wiring.exactOutputs.join(' ')}</dd>
          `}
          <dt>갱신 시점</dt><dd>${REFRESH_LABEL[wiring.refreshPolicy]}</dd>
          <dt>열람 권한</dt><dd>${wiring.visibility === null ? '아직 정해지지 않음 (상위 모듈 미확인)' : html`${VISIBILITY_LABEL[wiring.visibility.kind]}${wiring.visibility.kind === 'keeper' ? html` <span className="mono">${wiring.visibility.keeper}</span>` : ''}`}</dd>
        `}
        ${module.pastRecords > 0 && html`<dt>지난 기록</dt><dd>${module.pastRecords}건</dd>`}
      </dl>
      ${(effects.length > 0 || subscribingKeepers.length > 0) && html`
        <div className="rack-effects" data-testid="addon-module-effects">
          <h3>연결된 Add-on이 실행 중일 때</h3>
          ${!active.has(module.id) && html`<p className="rack-effects-note">현재 이 Add-on의 실행 상태를 확인하세요.</p>`}
          <ul>
            ${effects.map((effect, idx) => html`<li key=${idx} data-effect=${effect.kind}>${effectLine(effect)}</li>`)}
            ${subscribingKeepers.length > 0 && html`
              <li data-effect="keeper_reads">
                Keeper <span className="mono">${subscribingKeepers.join(' ')}</span> 가 다음에 돌 때 새 관측의 참조를 봄
                ${wakingKeepers.length > 0
                  ? html` · 그중 <span className="mono">${wakingKeepers.join(' ')}</span> 는 새 관측이 나오면 1회 깨우기 예약됨`
                  : ' · Keeper를 깨우지는 않음'}
              </li>
            `}
          </ul>
        </div>
      `}
    </section>
  `
}
