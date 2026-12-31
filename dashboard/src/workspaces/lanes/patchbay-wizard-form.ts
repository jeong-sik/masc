/** Step 2 of the trigger wizard: where the trigger is kept, whom it reaches and what signs it. */

import { useEffect, useEffectEvent, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { ArrowLeft, ChevronDown, ChevronRight, Eye, EyeOff, KeyRound, RefreshCw, Sparkles } from 'lucide-react'
import { html } from '../../lib/html'
import { isDismissEscape, isImeComposing } from '../../lib/keyboard'
import { useForgetOnPageHide } from '../../lib/page-hide'
import { needsWebhookKey, WEBHOOK_PROTOCOL_INFO, webhookGuide, type WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import type { ConditionDraft } from '../runtime/webhook-condition'
import type { ContextDraft } from '../runtime/webhook-turn-context'
import { WebhookTurnContextEditor } from '../runtime/webhook-turn-context-editor'
import { WebhookConditionEditor } from '../runtime/webhook-condition-editor'
import type { WizardRefusal } from './patchbay-wizard-connect'
import {
  awaitsServiceKey,
  draftInstallation,
  endWait,
  groupLabel,
  inDirection,
  inInstallation,
  isUrlTokenOutbound,
  lockedIdentity,
  newInstallationId,
  newKey,
  NO_SECRETS,
  plannedJacks,
  reconcileDraft,
  type WizardDraft,
  type WizardGroupOption,
  type WizardInventory,
  type WizardTarget,
} from './patchbay-wizard-draft'
import { handleRadioGroupKeyDown, RadioChip, ToggleChip, WizardSteps, WizardWireStage } from './patchbay-wizard-parts'
import { wiringLabel, type WizardPatchTarget } from './patchbay-wizard-wire'

const NEW_INSTALLATION = '__create_new__'
/** More targets than this get a filter box and a scrolling list. */
const TARGETS_WITHOUT_FILTER = 8

const typed = (event: SyntheticEvent<HTMLInputElement>) => event.currentTarget.value

export interface WizardFormProps {
  readonly start: WizardDraft
  /** Why a connection from the catalog came here instead of finishing. */
  readonly startRefusal: WizardRefusal | null
  readonly inventory: WizardInventory
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly target: WizardTarget
  readonly targetListed: boolean
  readonly onTarget: (target: WizardTarget) => void
  readonly patch: WizardPatchTarget | undefined
  /** The patch can take a cable now, or none is asked for. */
  readonly patchReady: boolean
  /** How far the connection is, or `null` when none is being made. */
  readonly stage: string | null
  readonly onConnect: (draft: WizardDraft) => Promise<WizardRefusal | null>
  readonly onBack: () => void
  readonly onStartOver: (notice: string) => void
}

/** What the parts of the form share. */
interface Section {
  readonly draft: WizardDraft
  readonly busy: boolean
  /** Changes what the module holds. */
  readonly edit: (patch: Partial<WizardDraft>) => void
  /** Changes where the signal goes. */
  readonly reroute: (change: (draft: WizardDraft) => WizardDraft) => void
}

export function WizardForm(props: WizardFormProps) {
  const { inventory, target, onStartOver } = props
  const [draft, setDraft] = useState(props.start)
  const [refusal, setRefusal] = useState(props.startRefusal)
  const [showSecret, setShowSecret] = useState(false)
  const [advancedOpen, setAdvancedOpen] = useState(false)
  const busy = props.stage !== null

  useForgetOnPageHide(() => {
    setDraft((held) => ({ ...held, ...NO_SECRETS }))
    setShowSecret(false)
  })

  const settle = useEffectEvent(() => {
    const settled = reconcileDraft(draft, inventory)
    if (settled.kind === 'start_over') onStartOver(settled.notice)
    else if (settled.draft !== draft) setDraft(settled.draft)
  })
  useEffect(() => {
    if (!busy) settle()
  }, [busy, draft, inventory])

  const { choice, direction, protocol, waiting } = draft
  const installation = draftInstallation(draft, inventory)
  const locked = lockedIdentity(installation)
  const isWebhook = choice.source === 'webhook'
  const guide = webhookGuide(protocol, direction, draft.customSender)
  // A recipe such as Apps Script keeps its own words. A plain protocol follows its direction.
  const words = isWebhook && !choice.example ? guide : choice
  const loadingModule = waiting !== null || (inventory.loading && (inventory.declarations.length === 0
    || (draft.installation !== null && installation === null)))
  const canSubmit = props.patchReady && props.targetListed && !busy && !loadingModule
  const jacks = plannedJacks(draft, target, {
    runId: installation?.runId ?? 'default',
    installationId: installation?.installationId ?? draft.retry?.id ?? newInstallationId(choice, inventory),
    port: draft.port.trim() || choice.defaultPort,
  })

  const section: Section = {
    draft,
    busy,
    edit: (patch) => setDraft((held) => ({ ...endWait(held, 'module'), ...patch })),
    reroute: (change) => setDraft((held) => change(endWait(held, 'route'))),
  }
  const moveTo = (next: WebhookDeclarationInventory | null) => {
    setShowSecret(false)
    setDraft((held) => inInstallation(held, next))
  }
  const turnTo = (next: WizardDraft['direction']) => {
    setShowSecret(false)
    section.reroute((held) => inDirection(held, next, installation))
  }

  const submit = async (event: SyntheticEvent) => {
    event.preventDefault()
    const settled = reconcileDraft(draft, inventory)
    if (!canSubmit || settled.kind !== 'stands' || settled.draft !== draft) return
    setRefusal(null)
    const refused = await props.onConnect(draft)
    setRefusal(refused)
    if (refused?.advanced) setAdvancedOpen(true)
  }

  return html`
    <form className="pb-wiz" data-testid="pb-trigger-wizard-step2" onSubmit=${(e: SyntheticEvent) => void submit(e)}>
      <${WizardSteps} current=${2} />

      <div className="pb-wiz-picked-bar">
        <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy} onClick=${props.onBack}>
          <${ArrowLeft} size=${14} aria-hidden="true" /> 다른 트리거 고르기
        </button>
        <div className="pb-wiz-picked-meta">
          <strong>${words.label}</strong>
          <span>${words.summary}</span>
        </div>
      </div>

      <${ModuleSection} ...${section} inventory=${inventory} installation=${installation} onMove=${moveTo} />

      ${choice.bidirectional && html`
        <div className="pb-wiz-section">
          <span className="pb-wiz-label">방향 선택</span>
          <div className="pb-wiz-chips" role="radiogroup" aria-label="웹훅 방향" onKeyDown=${handleRadioGroupKeyDown}>
            <${RadioChip} active=${direction === 'inbound'} testId="pb-wiz-dir-inbound" disabled=${busy} onPick=${() => turnTo('inbound')}>
              수신 · 외부 → MASC
            <//>
            <${RadioChip} active=${direction === 'outbound'} testId="pb-wiz-dir-outbound" disabled=${busy} onPick=${() => turnTo('outbound')}>
              발신 · MASC → 외부
            <//>
          </div>
        </div>
      `}

      <div className="pb-wiz-section">
        <${TargetSection} ...${section} keepers=${props.keepers} groups=${props.groups} target=${target} onTarget=${props.onTarget} />
        ${!props.targetListed && html`<span role="alert" className="pb-wiz-status-banner" data-testid="pb-wiz-target-unavailable" data-tone="warn">
          목록에서 사라진 대상입니다. 다른 대상을 고르거나 나중에 직접 연결하세요.
        </span>`}
        ${direction === 'inbound' && installation?.bindings.some((b) => b.direction === 'inbound' && b.port === draft.port.trim())
          && html`<span role="status" className="pb-wiz-status-banner" data-tone="warn">
            같은 포트의 연결은 배선을 공유합니다.
            ${isWebhook
              ? '분리하려면 고급 설정에서 포트 이름을 바꾸세요.'
              : '별도 경로가 필요하면 저장할 모듈에서 새 모듈 만들기를 선택하세요.'}
          </span>`}
        ${jacks !== null && props.targetListed && !waiting?.requestedId && html`
          <${RoutePreview} draft=${draft} target=${target} groups=${props.groups} jacks=${jacks} patch=${props.patch} />
        `}
      </div>

      ${!isWebhook && choice.argLabel && html`
        <label className="pb-wiz-field">
          <span className="pb-wiz-label">${choice.argLabel}</span>
          <input
            type="text"
            className="mono"
            data-testid="pb-wiz-signal-arg"
            value=${draft.signalArg}
            placeholder=${choice.argDefault || '비워 두면 전체 감지'}
            disabled=${busy}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => section.edit({ signalArg: typed(e) })}
          />
        </label>
      `}

      ${direction === 'outbound' && html`
        <label className="pb-wiz-field">
          <span className="pb-wiz-label">발신 대상 HTTPS URL (필수)</span>
          <input
            type="url"
            className="mono"
            data-testid="pb-wiz-destination"
            value=${draft.destination}
            placeholder=${guide.destinationPlaceholder}
            spellCheck=${false}
            autoCapitalize="off"
            required
            disabled=${busy}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => section.edit({ destination: typed(e) })}
          />
          ${isUrlTokenOutbound(direction, protocol) && html`
            <span className="pb-wiz-hint" data-testid="pb-wiz-url-token-note">
              Webhook URL 자체에 인증 토큰이 포함되어 있어 별도 서명 키 입력 없이 바로 연결됩니다.
            </span>
          `}
        </label>
      `}

      ${!isUrlTokenOutbound(direction, protocol) && html`
        <${KeySection} ...${section} show=${showSecret} onShow=${setShowSecret} setupSteps=${words.setupSteps} />
      `}

      <div className="pb-wiz-adv">
        <button
          type="button"
          className="pb-wiz-adv-toggle"
          data-testid="pb-wiz-advanced-toggle"
          aria-expanded=${advancedOpen}
          onClick=${() => setAdvancedOpen((open) => !open)}
        >
          <${advancedOpen ? ChevronDown : ChevronRight} size=${14} aria-hidden="true" />
          <span>고급 설정 · <code className="mono">${draft.bindingId}</code> / <code className="mono">${draft.port}</code></span>
          ${isWebhook && direction === 'inbound' && draft.conditions.length > 0 && html`
            <span>전달 조건 ${draft.conditions.length}개</span>
          `}
        </button>
        ${advancedOpen && html`
          <${AdvancedSection} ...${section} locked=${locked} defaultKeeper=${props.keepers[0] ?? ''} showSecret=${showSecret} />
          ${isWebhook && direction === 'inbound' && html`
            <${WebhookConditionEditor} rows=${draft.conditions} disabled=${busy}
              onChange=${(conditions: readonly ConditionDraft[]) => section.edit({ conditions })} />
            <${WebhookTurnContextEditor} value=${draft.turnContext} protocol=${protocol}
              identity=${(locked ?? draft.identity).kind} disabled=${busy}
              onChange=${(turnContext: ContextDraft) => section.edit({ turnContext })} />
          `}
        `}
      </div>

      ${refusal !== null && html`<div className="ap-error" role="alert" data-testid="pb-wiz-error">${refusal.message}</div>`}

      <div className="pb-wiz-foot">
        <span className="pb-wiz-hint">
          ${jacks === null ? '아직 패치에 연결하지 않습니다. 대상은 나중에 고를 수 있습니다.' : '모듈과 서명 키를 저장하고 선택한 대상에 연결합니다.'}
        </span>
        <button type="submit" className="pb-btn pb-btn--sm pb-btn--primary" data-testid="pb-wiz-submit" disabled=${!canSubmit}>
          <${Sparkles} size=${14} aria-hidden="true" />
          ${props.stage ?? (loadingModule ? '모듈 불러오는 중…' : jacks === null ? '모듈만 저장' : '연결 저장')}
        </button>
      </div>
    </form>
  `
}

function ModuleSection(props: Section & {
  readonly inventory: WizardInventory
  readonly installation: WebhookDeclarationInventory | null
  readonly onMove: (installation: WebhookDeclarationInventory | null) => void
}) {
  const { draft, busy, inventory, installation, onMove } = props
  const awaited = draft.waiting?.requestedId ?? null
  const locked = lockedIdentity(installation)
  const turnedOff = [
    ...(installation?.enabled === false ? ['비활성(enabled = false)'] : []),
    ...(installation?.operatorAuthority === false ? ['operator_authority = false'] : []),
  ]
  return html`
    <label className="pb-wiz-field">
      <span>저장할 모듈</span>
      <select
        aria-label="저장할 모듈"
        value=${awaited ?? installation?.installationId ?? NEW_INSTALLATION}
        disabled=${busy}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
          const { value } = e.currentTarget
          onMove(inventory.open.find((d) => d.installationId === value) ?? null)
        }}
      >
        ${awaited !== null && !inventory.open.some((d) => d.installationId === awaited) && html`
          <option value=${awaited} disabled>${awaited} 확인 중…</option>
        `}
        ${inventory.open.map((d) => html`
          <option key=${d.installationId} value=${d.installationId}>
            ${d.installationId} (${d.runId} · ${d.bindings.length}개 연결)
          </option>
        `)}
        <option value=${NEW_INSTALLATION}>
          + 새 모듈 만들기 (${draft.retry?.mode === 'create' ? draft.retry.id : newInstallationId(draft.choice, inventory)})
        </option>
      </select>
    </label>

    ${draft.choice.source === 'signal' && html`
      <span className="pb-wiz-hint">기기 신호를 받으려면 저장한 뒤 해당 컴퓨터에서 브리지를 실행하세요.</span>
    `}
    ${draft.notice !== null && html`
      <div className="pb-wiz-status-banner" data-tone="info" role="status">${draft.notice}</div>
    `}
    ${installation !== null && turnedOff.length > 0 && html`
      <div className="pb-wiz-status-banner" data-tone="warn" role="status">
        <span>
          선택된 모듈 <code className="mono">${installation.installationId}</code> 는 현재 ${turnedOff.join(' · ')} 상태입니다.
          저장 시 모듈 전체에 활성화 및 운영자 권한이 함께 켜집니다.
        </span>
      </div>
    `}
    ${locked?.kind === 'keeper' && installation?.bindings.some((b) => !b.canProvision) && html`
      <div className="pb-wiz-status-banner" data-tone="warn" role="status">
        <span>
          선택된 모듈은 Keeper <code className="mono">@${locked.keeper}</code> 전용이며 현재 세션에서 키를 바로 등록할 수 없습니다. 새 설치 모듈로 분리하는 것을 권장합니다.
        </span>
        <button type="button" className="pb-btn pb-btn--sm pb-btn--primary" disabled=${busy} onClick=${() => onMove(null)}>
          새 설치 모듈로 분리
        </button>
      </div>
    `}
  `
}

function TargetSection(props: Section & {
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly target: WizardTarget
  readonly onTarget: (target: WizardTarget) => void
}) {
  const { draft, busy, reroute, keepers, groups, target } = props
  const [search, setSearch] = useState('')
  const targetSearchRef = useRef<HTMLInputElement>(null)
  const wanted = search.trim().toLowerCase()
  const shownKeepers = keepers.filter((k) => k.toLowerCase().includes(wanted))
  const shownGroups = groups.filter((g) => g.id.toLowerCase().includes(wanted) || g.name.toLowerCase().includes(wanted))
  const selectedVisible =
    target.kind === 'none'
    || (target.kind === 'keeper' && shownKeepers.includes(target.name))
    || (target.kind === 'group' && shownGroups.some((group) => group.id === target.id))
  const many = keepers.length + groups.length > TARGETS_WITHOUT_FILTER
  const pick = (next: WizardTarget) => {
    reroute((held) => held)
    props.onTarget(next)
  }
  const groupPort = (port: WizardDraft['groupInPort'], label: string) => html`
    <${ToggleChip} className="pb-wh-tab" active=${draft.groupInPort === port} disabled=${busy}
      onPick=${() => reroute((held) => ({ ...held, groupInPort: port }))}
    >${label}<//>
  `
  const sourceEvent = (event: WizardDraft['outboundEvent'], label: string) => html`
    <${ToggleChip} className="pb-wh-tab" active=${draft.outboundEvent === event} disabled=${busy}
      onPick=${() => reroute((held) => ({ ...held, outboundEvent: event }))}
    >${label}<//>
  `
  return html`
    <div className="pb-wiz-key-head">
      <span className="pb-wiz-label">${draft.direction === 'inbound' ? '신호를 받을 대상' : '완료 신호를 보낼 대상'}</span>
      ${many && html`
        <input
          ref=${targetSearchRef}
          type="search"
          enterKeyHint="search"
          className="pb-wiz-target-filter"
          data-testid="pb-wiz-target-search"
          aria-label="Keeper 또는 그룹 검색"
          value=${search}
          placeholder=${`Keeper ${keepers.length} · 그룹 ${groups.length} 검색...`}
          disabled=${busy}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => setSearch(typed(e))}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
            // Enter in this box would submit the form around it; keep IME commit untouched.
            if (e.key === 'Enter' && !isImeComposing(e)) e.preventDefault()
            else if (isDismissEscape(e) && search !== '') {
              e.preventDefault()
              e.stopPropagation()
              e.nativeEvent.stopPropagation()
              setSearch('')
            }
          }}
        />
      `}
    </div>
    <div
      className=${many ? 'pb-wiz-chips pb-wiz-chips--scroll' : 'pb-wiz-chips'}
      role="radiogroup"
      aria-label="연결 대상 선택"
      onKeyDown=${handleRadioGroupKeyDown}
    >
      <${RadioChip}
        active=${target.kind === 'none'}
        tabbable=${target.kind === 'none' || !selectedVisible}
        testId="pb-wiz-target-none"
        disabled=${busy}
        onPick=${() => pick({ kind: 'none' })}
      >
        나중에 직접 연결
      <//>
      ${shownKeepers.map((name) => html`
        <${RadioChip}
          key=${`keeper:${name}`}
          active=${target.kind === 'keeper' && target.name === name}
          testId=${`pb-wiz-target-keeper-${name}`}
          disabled=${busy}
          onPick=${() => pick({ kind: 'keeper', name })}
        >Keeper @${name}<//>
      `)}
      ${shownGroups.map((group) => html`
        <${RadioChip}
          key=${`group:${group.id}`}
          active=${target.kind === 'group' && target.id === group.id}
          testId=${`pb-wiz-target-group-${group.id}`}
          disabled=${busy}
          onPick=${() => pick({ kind: 'group', id: group.id })}
        >그룹 · ${groupLabel(group)}<//>
      `)}
      ${wanted !== '' && shownKeepers.length + shownGroups.length === 0 && html`
        <span className="pb-wiz-hint">"${search}"에 맞는 Keeper나 그룹이 없습니다.</span>
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--quiet"
          data-testid="pb-wiz-target-reset-search"
          onClick=${() => {
            setSearch('')
            targetSearchRef.current?.focus()
          }}
        >검색어 지우기</button>
      `}
    </div>

    ${draft.direction === 'inbound' && target.kind === 'group' && html`
      <div className="pb-wiz-subrow">
        <span className="pb-wiz-hint">그룹 전달 방식:</span>
        ${groupPort('dispatch_one', '1명 배정 (dispatch_one)')}
        ${groupPort('broadcast', '전원 깨우기 (broadcast)')}
      </div>
    `}
    ${draft.direction === 'outbound' && target.kind !== 'none' && html`
      <div className="pb-wiz-subrow">
        <span className="pb-wiz-hint">발신 시점:</span>
        ${sourceEvent('turn_closed', '턴 완료 시')}
        ${sourceEvent('task_submitted', '작업 제출 시')}
        ${sourceEvent('all', '모든 이벤트')}
      </div>
    `}
  `
}

function RoutePreview(props: {
  readonly draft: WizardDraft
  readonly target: WizardTarget
  readonly groups: readonly WizardGroupOption[]
  readonly jacks: { readonly fromJack: string; readonly toJack: string }
  readonly patch: WizardPatchTarget | undefined
}) {
  const { draft, target } = props
  const port = draft.port.trim() || draft.choice.defaultPort
  const group = target.kind === 'group' ? props.groups.find((g) => g.id === target.id) : undefined
  const targetTitle = target.kind === 'keeper' ? `@${target.name}` : group === undefined ? '' : groupLabel(group)
  const trigger = draft.choice.shortLabel
  const ends = draft.direction === 'inbound'
    ? {
        from: { title: trigger, port: `out.${port}` },
        to: { title: targetTitle, port: target.kind === 'keeper' ? 'in.inbox' : `in.${draft.groupInPort}` },
      }
    : {
        from: { title: targetTitle, port: `out.${draft.outboundEvent}` },
        to: { title: trigger, port: `in.act:${port}` },
      }
  return html`
    <${WizardWireStage}
      direction=${draft.direction}
      from=${ends.from}
      to=${ends.to}
      jacks=${props.jacks}
      patchLabel=${props.patch ? wiringLabel(props.patch) : null}
      testId="pb-wiz-route-preview"
    />
  `
}

function SecretInput(props: Section & { readonly show: boolean; readonly className: string; readonly placeholder?: string }) {
  return html`
    <input
      type=${props.show ? 'text' : 'password'}
      className=${props.className}
      data-testid="pb-wiz-secret"
      aria-label="서명 키"
      value=${props.draft.secret}
      placeholder=${props.placeholder}
      spellCheck=${false}
      autoCapitalize="off"
      autoComplete="new-password"
      disabled=${props.busy}
      onInput=${(e: SyntheticEvent<HTMLInputElement>) => props.edit({ secret: typed(e), secretTyped: true })}
    />
  `
}

function KeySection(props: Section & {
  readonly show: boolean
  readonly onShow: (show: boolean) => void
  readonly setupSteps: readonly string[]
}) {
  const { draft, busy, edit, show, onShow } = props
  const { protocol, direction, customSender } = draft
  const guide = webhookGuide(protocol, direction, customSender)
  const receivesWebhook = direction === 'inbound' && draft.choice.source === 'webhook'
  const { keyMode } = WEBHOOK_PROTOCOL_INFO[protocol]
  const placeholderKey = awaitsServiceKey(draft)
  return html`
    <div className="pb-wiz-section">
      ${receivesWebhook && keyMode === 'mixed' && html`
        <label className="pb-wiz-hint">
          <input
            type="checkbox"
            checked=${customSender}
            data-testid="pb-wiz-custom-sender"
            disabled=${busy}
            onChange=${(e: SyntheticEvent<HTMLInputElement>) => {
              onShow(false)
              edit({ customSender: e.currentTarget.checked, ...newKey(protocol) })
            }}
          />
          직접 만든 발신기에 MASC에서 생성한 공유 키 사용
        </label>
      `}
      <div className="pb-wiz-key-head">
        <span className="pb-wiz-label">
          <${KeyRound} size=${13} aria-hidden="true" />
          ${placeholderKey ? '임시 서명 키 · 서비스에서 받은 키로 교체하세요' : '서명 키'}
        </span>
        <div className="pb-wiz-key-btns">
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy} onClick=${() => onShow(!show)}>
            <${show ? EyeOff : Eye} size=${13} aria-hidden="true" />
            ${show ? '숨기기' : '보기'}
          </button>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy} onClick=${() => edit(newKey(protocol))}>
            <${RefreshCw} size=${13} aria-hidden="true" />
            ${receivesWebhook && needsWebhookKey(keyMode, customSender) ? '새 임시 키' : '새 랜덤 키'}
          </button>
        </div>
      </div>
      <${SecretInput} ...${props} className="pb-wiz-input mono" placeholder=${guide.keyPlaceholder} />
      <span className="pb-wiz-hint">${guide.keyHint}</span>
      ${placeholderKey && html`<p className="pb-wiz-hint">
        수신 주소가 먼저 필요하면 임시 키로 저장한 뒤 다음 화면에서 발급된 키를 등록하세요.
      </p>`}
      ${receivesWebhook && html`<details className="pb-wiz-guide">
        <summary>서비스 설정과 요청 형식</summary>
        <code>${guide.headerSpec}</code>
        <ol>${props.setupSteps.map((step, i) => html`<li key=${i}>${step}</li>`)}</ol>
      </details>`}
    </div>
  `
}

function AdvancedSection(props: Section & {
  readonly locked: ReturnType<typeof lockedIdentity>
  readonly defaultKeeper: string
  readonly showSecret: boolean
}) {
  const { draft, busy, edit, locked } = props
  const identity = locked ?? draft.identity
  const text = (label: string, value: string, onValue: (value: string) => void, disabled = busy) => html`
    <label className="pb-wiz-field">
      <span>${label}</span>
      <input
        type="text"
        className="mono"
        value=${value}
        disabled=${disabled}
        onInput=${(e: SyntheticEvent<HTMLInputElement>) => onValue(typed(e))}
      />
    </label>
  `
  return html`
    <div className="pb-wiz-adv-grid">
      ${text('연결 ID (binding id)', draft.bindingId, (bindingId) => edit({ bindingId }))}
      ${text('Patchbay 포트 이름', draft.port, (port) => edit({ port }))}
      ${draft.direction === 'inbound' && webhookGuide(draft.protocol, draft.direction, draft.customSender).toleranceMode !== 'forbidden'
        && text('타임스탬프 허용 오차(초)', draft.tolerance, (tolerance) => edit({ tolerance }))}
      <label className="pb-wiz-field">
        <span>키 소유 주체</span>
        <select
          value=${identity.kind}
          disabled=${busy || locked !== null}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) => edit({
            identity: e.currentTarget.value === 'keeper'
              ? { kind: 'keeper', keeper: props.defaultKeeper }
              : { kind: 'installation' },
          })}
        >
          <option value="installation">설치 공용 (운영자 즉시 키 등록)</option>
          <option value="keeper">특정 Keeper 전용</option>
        </select>
      </label>
      ${identity.kind === 'keeper'
        && text('소유 Keeper', identity.keeper, (keeper) => edit({ identity: { kind: 'keeper', keeper } }), busy || locked !== null)}
      ${isUrlTokenOutbound(draft.direction, draft.protocol) && html`
        <label className="pb-wiz-field">
          <span>호스트 승인 키 (자동 생성됨)</span>
          <${SecretInput} ...${props} show=${props.showSecret} className="mono" />
        </label>
      `}
    </div>
  `
}
