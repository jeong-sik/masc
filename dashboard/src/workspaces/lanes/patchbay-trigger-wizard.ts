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
  type CheckedDraft,
  type HeldKeys,
  type PendingTrigger,
  type WizardCompletion,
  type WizardRefusal,
  type WizardSurroundings,
} from './patchbay-wizard-connect'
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

type Step =
  | { readonly at: 'pick'; readonly notice: string | null }
  | { readonly at: 'form'; readonly start: WizardDraft; readonly refusal: WizardRefusal | null }
  | { readonly at: 'pending'; readonly pending: PendingTrigger; readonly checked: CheckedDraft; readonly notice: string }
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

  const [step, setStep] = useState<Step>({ at: 'pick', notice: null })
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
    let refusal: WizardRefusal | null = null
    await connection.run(draft.choice.id, async (wanted) => {
      const epoch = currentSessionEpoch()
      const result = await connectTrigger(checked.value, target, {
        epoch,
        wanted,
        say: setStage,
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
          refusal = result.refusal
          if (result.reread) refresh()
          return
        case 'start_over':
          startOver(result.notice)
          refresh()
          return
        case 'pending':
          setStep({ at: 'pending', pending: result, checked: checked.value, notice: result.notice })
          refresh()
          return
        case 'connected':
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
          onBack=${() => backToCatalog()}
          onStartOver=${backToCatalog}
        />
      `
    case 'pending': {
      const { pending, checked } = step
      const check = () => connection.run(checked.draft.choice.id, async (wanted) => {
        const epoch = currentSessionEpoch()
        const observed = await observePendingTrigger(pending, checked, latest.current.inventory)
        if (!wanted() || !isEpochCurrent(epoch)) return
        if (!observed) {
          refresh()
          setStep({ ...step, notice: '요청한 선언을 아직 확인하지 못했습니다. 모듈 목록을 새로 읽는 중입니다.' })
          return
        }
        latest.current.props.onSelectInstallation(pending.installationId)
        setStep({
          at: 'observed', installationId: pending.installationId, bindingId: checked.webhookId,
          tab: checked.draft.choice.signalKind === undefined ? 'webhooks' : 'signals',
        })
      })
      return html`
        <section data-testid="pb-wiz-pending">
          <p role="status">${step.notice}</p>
          <p>${pending.installationId} / ${checked.webhookId}</p>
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
