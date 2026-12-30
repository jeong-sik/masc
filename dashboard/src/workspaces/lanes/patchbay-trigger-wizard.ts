/**
 * Guided Patchbay connections. Selecting a catalog entry only prepares a local
 * form. Saving the declaration, provisioning a key and wiring a patch have
 * independent outcomes. A test signal is a separate, explicit operation.
 *
 * Signing keys and local bridge tokens stay in component memory. Each step is
 * a component that holds its own, so leaving a step drops them. Displayed
 * commands use placeholders until the operator opts in.
 */

import { useEffect, useEffectEvent, useMemo, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { useOneWrite } from '../../lib/use-request'
import { pushShellToast } from '../../shell/shell-state'
import type { WebhookDeclarationInventory, WebhookInventoryRead, WebhookSource } from '../runtime/addon-webhooks'
import { WIZARD_TRIGGER_CHOICES, type WizardCategory, type WizardTriggerChoice } from '../runtime/addon-trigger-choices'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import {
  checkDraft,
  connectTrigger,
  observePendingTrigger,
  retryPendingTrigger,
  type CheckedDraft,
  type HeldKeys,
  type PendingTrigger,
  type WizardCompletion,
  type WizardRefusal,
  type WizardSurroundings,
} from './patchbay-wizard-connect'
import { draftForTicket, keepTriggerTicket, makeTriggerTicket, observeTriggerTicket, readTriggerTicket, triggerTicketKey, type WriteTicket } from './patchbay-wizard-write-ticket'
import { WizardDone } from './patchbay-wizard-done'
import {
  defaultTarget,
  newDraft,
  openDraft,
  suggestedInstallation,
  targetIsListed,
  wizardInventory,
  type WizardDraft,
  type WizardGroupOption,
  type WizardTarget,
} from './patchbay-wizard-draft'
import { WizardForm } from './patchbay-wizard-form'
import { WizardPick } from './patchbay-wizard-pick'
import type {
  WizardPatchActionOutcome,
  WizardPatchActionTarget,
  WizardPatchTarget,
  WizardWireOutcome,
} from './patchbay-wizard-wire'

export interface PatchbayTriggerWizardProps {
  readonly recoveryRef?: { current: WizardRecovery | null }
  readonly declarations: readonly WebhookDeclarationInventory[]
  readonly loading?: boolean
  readonly preferredInstallationId?: string | null
  readonly initialChoiceId?: string
  readonly preferredKeeper?: string | null
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly wirePatch?: WizardPatchTarget
  readonly onSelectInstallation: (installationId: string) => void
  readonly inventoryRead?: WebhookInventoryRead
  readonly onRefreshAll: () => number | void
  readonly onWireCable?: (fromJack: string, toJack: string) => Promise<WizardWireOutcome>
  readonly onSaveDraftPatch?: (target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
  readonly onActivatePatch?: (target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
  readonly onSignalConfigured?: (installation: WebhookSource, binding: string, port: string, value: string) => void
  readonly onOpenAdvancedTab?: (tab: 'webhooks' | 'signals' | 'logs') => void
}

export interface WizardRecovery {
  readonly at: 'pending'
  readonly pending: PendingTrigger
  readonly checked: Pick<CheckedDraft, 'spec' | 'webhookId'> & {
    readonly choice: WizardTriggerChoice
    readonly port: string
  }
  readonly target: WizardTarget
  readonly epoch: number
  readonly refreshId: number | undefined
  readonly notice: string
  readonly canRetry: boolean
}

type Step =
  | { readonly at: 'pick'; readonly notice: string | null }
  | { readonly at: 'form'; readonly start: WizardDraft; readonly refusal: WizardRefusal | null; readonly resume?: WriteTicket }
  | WizardRecovery
  | { readonly at: 'restored'; readonly ticket: WriteTicket; readonly notice: string; readonly canRestart?: boolean }
  | { readonly at: 'observed'; readonly installationId: string; readonly bindingId: string; readonly tab: 'webhooks' | 'signals' }
  | { readonly at: 'done'; readonly completion: WizardCompletion; readonly held: HeldKeys }

export function PatchbayTriggerWizard(props: PatchbayTriggerWizardProps) {
  const { declarations, loading = false, inventoryRead, keepers, groups, wirePatch } = props
  const preferredKeeper = props.preferredKeeper ?? null
  const requestedId = props.preferredInstallationId || null
  const inventory = useMemo(
    () => wizardInventory(declarations, loading, inventoryRead),
    [declarations, loading, inventoryRead],
  )
  // A connection takes several awaits. Each one calls and reads what the rack passes then.
  const latest = useRef({ props, inventory })
  latest.current = { props, inventory }
  const refresh = () => latest.current.props.onRefreshAll()

  const [step, setStep] = useState<Step>(() => {
    const recovery = props.recoveryRef?.current
    if (recovery && isEpochCurrent(recovery.epoch)) return recovery
    const ticket = readTriggerTicket(triggerTicketKey())
    return ticket ? { at: 'restored', ticket, notice: '이전 저장 요청의 결과를 확인해 주세요.' } : { at: 'pick', notice: null }
  })
  const setRecovery = (recovery: WizardRecovery | null) => {
    if (props.recoveryRef) props.recoveryRef.current = recovery
    if (recovery) setStep(recovery)
  }
  const clearRecovery = (key: string | null) => {
    setRecovery(null)
    keepTriggerTicket(key, null)
  }
  const [search, setSearch] = useState('')
  const [category, setCategory] = useState<WizardCategory>('popular')

  const [target, setTarget] = useState<WizardTarget>(() => defaultTarget(keepers, groups, preferredKeeper))
  const [targetPicked, setTargetPicked] = useState(false)
  const followedKeeper = useRef(preferredKeeper)
  const pickTarget = (next: WizardTarget) => {
    setTargetPicked(true)
    setTarget(next)
  }
  useEffect(() => {
    if (preferredKeeper !== followedKeeper.current) {
      followedKeeper.current = preferredKeeper
      if (preferredKeeper) {
        setTarget({ kind: 'keeper', name: preferredKeeper })
        setTargetPicked(false)
        return
      }
    }
    // A roster refresh can fill an empty default. Keep explicit selections,
    // including "connect later", until the operator picks another target.
    if (!targetPicked && target.kind === 'none' && keepers.length + groups.length === 1) {
      setTarget(defaultTarget(keepers, groups, preferredKeeper))
    }
  }, [preferredKeeper, keepers, groups, targetPicked, target.kind])

  /** Named after the trigger that is being connected. */
  const connection = useOneWrite<string>()
  const [stage, setStage] = useState('')
  const busy = connection.running !== null

  const backToCatalog = (notice: string | null = null) => {
    connection.drop()
    setStep({ at: 'pick', notice })
  }
  /** Back to the catalog with nothing left of what was chosen before. */
  const startOver = (notice: string | null) => {
    setRecovery(null)
    backToCatalog(notice)
    setSearch('')
    followedKeeper.current = preferredKeeper
    setTarget(defaultTarget(keepers, groups, preferredKeeper))
    setTargetPicked(false)
  }
  useEpochAdvance(sessionEpoch.value, () => startOver(null))

  const targetListed = targetIsListed(target, keepers, groups)
  const patchReady = target.kind === 'none' || (wirePatch?.kind !== 'loading' && wirePatch?.kind !== 'unavailable')

  /** Answers why the draft was not saved, or `null`. */
  const connect = async (draft: WizardDraft): Promise<WizardRefusal | null> => {
    if (!patchReady || !targetListed || connection.inFlight()) return null
    const checked = checkDraft(draft, inventory)
    if (!checked.ok) return checked.refusal
    const resume = step.at === 'form' ? step.resume : undefined
    if (resume && (checked.value.webhookId !== resume.bindingId
      || (checked.value.installation?.sourcePath ?? null) !== resume.sourcePath)) {
      return { message: '이전 요청과 같은 파일과 트리거 ID를 선택하세요.', advanced: true }
    }
    let refusal: WizardRefusal | null = null
    await connection.run(draft.choice.id, async (wanted) => {
      const epoch = currentSessionEpoch()
      const ticketKey = triggerTicketKey()
      const recovery = (pending: PendingTrigger, refreshId?: number): WizardRecovery => ({
        at: 'pending', pending, target, epoch,
        checked: { spec: checked.value.spec, webhookId: checked.value.webhookId, choice: draft.choice, port: draft.port },
        notice: pending.notice, canRetry: false, refreshId,
      })
      const result = await connectTrigger(checked.value, target, {
        epoch,
        wanted,
        say: setStage,
        beforeWrite: async (pending) => {
          const change = pending.change
          if (resume && (pending.installationId !== resume.installationId || pending.runId !== resume.runId
            || (change.mode === 'create' ? change.fileName !== resume.fileName
              : change.from.fileName !== resume.fileName || change.from.sourceRevision !== resume.baseRevision))) {
            refusal = { message: '파일이 바뀌었습니다. 원래 요청의 저장 결과를 다시 확인하세요.', advanced: false }
            return false
          }
          const ticket = ticketKey === null ? null : await makeTriggerTicket(pending, checked.value)
          if (!wanted() || ticketKey !== triggerTicketKey()) return false
          if (props.recoveryRef) props.recoveryRef.current = recovery(pending)
          keepTriggerTicket(ticketKey, ticket)
          return true
        },
        around: (): WizardSurroundings => ({
          inventory: latest.current.inventory,
          keepers: latest.current.props.keepers,
          groups: latest.current.props.groups,
          patch: latest.current.props.wirePatch,
          wireCable: latest.current.props.onWireCable,
        }),
      })
      switch (result.kind) {
        case 'dropped':
          // The module is saved, even if the wizard is gone. The rack around it has to show it.
          if (result.saved && isEpochCurrent(epoch)) refresh()
          return
        case 'refused':
          if (!resume) clearRecovery(ticketKey)
          refusal = result.refusal
          if (result.reread) refresh()
          return
        case 'start_over':
          clearRecovery(ticketKey)
          startOver(result.notice)
          refresh()
          return
        case 'pending': {
          const readId = refresh()
          setRecovery(recovery(result, typeof readId === 'number' ? readId : undefined))
          return
        }
        case 'connected':
          clearRecovery(ticketKey)
          finish(result.completion, result.held)
      }
    })
    return refusal
  }

  const finish = (completion: WizardCompletion, held: HeldKeys) => {
    const { choice, installationId, keyProvisioned, providerKeyPending } = completion
    const now = latest.current.props
    if (choice.signalKind !== undefined) {
      now.onSignalConfigured?.(completion, completion.bindingId, completion.port, completion.signalArg)
    }
    now.onSelectInstallation(installationId)
    const refreshId = refresh()
    setStep({ at: 'done', held, completion: { ...completion, refreshId: typeof refreshId === 'number' ? refreshId : undefined } })
    if (!keyProvisioned) pushShellToast('선언은 저장됐지만 서명 키 등록이 필요합니다. 아래 안내를 확인해 주세요.', 'info')
    else if (providerKeyPending) pushShellToast('수신 주소를 만들었습니다. 서비스에서 발급한 키를 저장하세요.', 'info')
    else pushShellToast(`${choice.shortLabel} 설정과 서명 키를 저장했습니다.`, 'success')
  }

  const choose = (choice: WizardTriggerChoice) => {
    if (connection.inFlight()) return
    setStep({ at: 'form', start: openDraft(choice, inventory, requestedId), refusal: null })
  }

  const connectAtOnce = async (choice: WizardTriggerChoice) => {
    const suggested = suggestedInstallation(inventory.open, choice, requestedId)
    // An unresolved preference or a choice between modules requires the setup form.
    const settled = suggested === undefined
      ? requestedId === null && inventory.open.length === 0
      : suggested.enabled && suggested.operatorAuthority
    if (loading || !settled) return choose(choice)
    const start = newDraft(choice, suggested ?? null)
    const refusal = await connect(start)
    if (refusal !== null) setStep({ at: 'form', start, refusal })
  }

  // Resolve only catalog identifiers. Going back to the picker or updating the
  // inventory must not re-select the trigger or replace edits in an open form.
  const openInitialChoice = useEffectEvent((id: string) => {
    const choice = WIZARD_TRIGGER_CHOICES.find((c) => c.id === id)
    if (step.at === 'pick' && choice) choose(choice)
  })
  useEffect(() => {
    if (props.initialChoiceId) openInitialChoice(props.initialChoiceId)
  }, [props.initialChoiceId])

  switch (step.at) {
    case 'pick':
      return html`
        <${WizardPick}
          notice=${step.notice}
          search=${search}
          onSearch=${setSearch}
          category=${category}
          onCategory=${setCategory}
          keepers=${keepers}
          groups=${groups}
          target=${target}
          targetListed=${targetListed}
          onTarget=${pickTarget}
          connecting=${connection.running === null ? null : { choiceId: connection.running, stage }}
          canConnect=${patchReady && targetListed && !(loading && declarations.length === 0)}
          onChoose=${choose}
          onConnect=${(choice: WizardTriggerChoice) => void connectAtOnce(choice)}
        />
      `
    case 'form':
      return html`
        <${WizardForm}
          start=${step.start}
          startRefusal=${step.refusal}
          inventory=${inventory}
          keepers=${keepers}
          groups=${groups}
          target=${target}
          targetListed=${targetListed}
          onTarget=${pickTarget}
          patch=${wirePatch}
          patchReady=${patchReady}
          stage=${busy ? stage : null}
          onConnect=${connect}
          onBack=${() => step.resume
            ? setStep({ at: 'restored', ticket: step.resume, notice: '이전 저장 요청의 결과를 확인해 주세요.' })
            : backToCatalog()}
          onStartOver=${(notice: string) => step.resume
            ? setStep({ at: 'restored', ticket: step.resume, notice })
            : backToCatalog(notice)}
        />
      `
    case 'restored': {
      const { ticket } = step
      const check = () => connection.run(ticket.bindingId, async (wanted) => {
        const key = triggerTicketKey()
        const result = await observeTriggerTicket(ticket, latest.current.inventory)
        if (!wanted() || key !== triggerTicketKey()) return
        if (result !== 'observed') {
          refresh()
          const notice = result === 'not_applied'
            ? '이전 설정이 저장되지 않았습니다. 원래 파일에 다시 설정할 수 있습니다.'
            : result === 'changed' ? '현재 파일이 이전 요청과 다릅니다. 기존 모듈의 설정을 확인하세요.'
              : '이전 저장 결과를 확인할 수 없습니다. 잠시 후 같은 파일을 다시 확인하세요.'
          setStep({ ...step, notice, canRestart: result === 'not_applied' })
          return
        }
        clearRecovery(key)
        latest.current.props.onSelectInstallation(ticket.installationId)
        const choice = WIZARD_TRIGGER_CHOICES.find(item => item.id === ticket.choiceId)
        setStep({ at: 'observed', installationId: ticket.installationId, bindingId: ticket.bindingId,
          tab: choice?.signalKind === undefined ? 'webhooks' : 'signals' })
      })
      const restart = () => {
        if (!step.canRestart || connection.inFlight()) return
        const start = draftForTicket(ticket, latest.current.inventory)
        if (!start) {
          refresh()
          setStep({ ...step, canRestart: false, notice: '이전 설정 대상을 확인할 수 없습니다. 모듈 목록을 확인해 주세요.' })
          return
        }
        pickTarget({ kind: 'none' })
        setStep({ at: 'form', start, refusal: null, resume: ticket })
      }
      return html`
        <section className="pb-wiz" data-testid="pb-wiz-restored">
          <strong>${ticket.fileName} / ${ticket.bindingId}</strong>
          <p className="pb-wiz-status-banner" data-tone="warn" role="status">${step.notice}</p>
          <p className="pb-wiz-hint">확인 기록을 닫아도 저장된 트리거는 남습니다. 다시 만들기 전에 기존 모듈을 확인하세요.</p>
          <div className="pb-wiz-foot">
            <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy}
              onClick=${() => {
                clearRecovery(triggerTicketKey())
                startOver('확인 기록을 닫았습니다. 새 트리거를 만들기 전에 기존 모듈을 확인하세요.')
              }}>확인 기록 닫기</button>
            ${step.canRestart && ticket.choiceId && html`
              <button type="button" className="pb-btn pb-btn--sm" disabled=${busy}
                onClick=${restart}>같은 파일에 설정 다시 입력</button>
            `}
            <button type="button" className="pb-btn pb-btn--sm pb-btn--primary" disabled=${busy}
              onClick=${() => void check()}>저장한 선언 확인</button>
          </div>
        </section>
      `
    }

    case 'pending': {
      const { pending, checked } = step
      const check = () => connection.run(checked.choice.id, async (wanted) => {
        const epoch = currentSessionEpoch()
        const observed = await observePendingTrigger(pending, checked, latest.current.inventory, step.refreshId)
        if (!wanted() || !isEpochCurrent(epoch)) return
        if (observed !== 'observed') {
          if (observed === 'unknown') {
            const readId = refresh()
            setRecovery({
              ...step, canRetry: false,
              refreshId: typeof readId === 'number' ? readId : step.refreshId,
              notice: '현재 선언을 읽지 못했습니다. 목록을 다시 불러온 뒤 확인하세요.',
            })
          } else {
            setRecovery({
              ...step, canRetry: observed === 'not_applied',
              notice: observed === 'not_applied'
                ? '최초 요청이 반영된 선언을 찾지 못했습니다. 같은 파일에 원래 설정을 다시 저장할 수 있습니다.'
                : '현재 선언이 요청한 내용과 다릅니다. 기존 모듈 설정에서 내용을 확인하세요.',
            })
          }
          return
        }
        clearRecovery(triggerTicketKey())
        latest.current.props.onSelectInstallation(pending.installationId)
        setStep({
          at: 'observed', installationId: pending.installationId, bindingId: checked.webhookId,
          tab: checked.choice.signalKind === undefined ? 'webhooks' : 'signals',
        })
      })
      const retry = () => connection.run(checked.choice.id, async (wanted) => {
        setRecovery({ ...step, canRetry: false })
        const notice = await retryPendingTrigger(pending)
        if (!wanted()) return
        const readId = refresh()
        setRecovery({
          ...step, notice, canRetry: false,
          refreshId: typeof readId === 'number' ? readId : step.refreshId,
        })
      })
      return html`
        <section data-testid="pb-wiz-pending">
          <p role="status">${step.notice}</p>
          <p>${pending.installationId} / ${checked.webhookId}</p>
          ${step.canRetry && html`
            <p>${checked.choice.shortLabel} · ${checked.port}
              ${step.target.kind === 'keeper' ? step.target.name
                : step.target.kind === 'group' ? step.target.id : '나중에 연결'}
            </p>
            <button type="button" disabled=${busy} onClick=${() => void retry()}>같은 파일에 다시 저장</button>
          `}
          <button type="button" disabled=${busy} onClick=${() => void check()}>저장한 선언 확인</button>
        </section>
      `
    }
    case 'observed':
      return html`
        <section data-testid="pb-wiz-observed">
          <p role="status">${step.installationId} / ${step.bindingId} 선언을 확인했습니다.</p>
          <p>이 모듈에서 서명 키와 Patchbay 연결을 확인하세요.</p>
          ${props.onOpenAdvancedTab && html`
            <button type="button" onClick=${() => props.onOpenAdvancedTab?.(step.tab)}>기존 트리거 설정 열기</button>
          `}
          <button type="button" onClick=${() => backToCatalog()}>트리거 목록</button>
        </section>
      `
    case 'done':
      return html`
        <${WizardDone}
          completion=${step.completion}
          held=${step.held}
          inventory=${inventory}
          onSaveDraftPatch=${props.onSaveDraftPatch}
          onActivatePatch=${props.onActivatePatch}
          onOpenAdvancedTab=${props.onOpenAdvancedTab}
          onRefresh=${refresh}
          onAgain=${() => backToCatalog()}
          onStartOver=${startOver}
        />
      `
  }
}
