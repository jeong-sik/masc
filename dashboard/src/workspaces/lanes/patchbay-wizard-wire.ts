/** The patch the trigger wizard wires into, and what became of the cable. */

import type { WizardTarget } from './patchbay-wizard-draft'

export type WizardWireOutcome =
  | { readonly state: 'saved'; readonly patchId?: string; readonly patchName: string; readonly patchEnabled: boolean; readonly fromJack: string; readonly toJack: string }
  | { readonly state: 'draft_added'; readonly patchId?: string; readonly patchName: string; readonly fromJack: string; readonly toJack: string }
  | {
      readonly state: 'already_wired'
      readonly patchId?: string
      readonly patchName: string
      readonly patchEnabled: boolean
      readonly unsavedDraft?: boolean
      readonly fromJack: string
      readonly toJack: string
    }
  | { readonly state: 'skipped'; readonly reason: string }
  | { readonly state: 'failed'; readonly message: string }

/** Only the open wizard can finish this cable. The rack has not received a write. */
export interface CableAwaitingKey {
  readonly state: 'awaiting_key'
  readonly target: WizardTarget
  readonly patch: WizardPatchTarget | undefined
  readonly jacks: { readonly fromJack: string; readonly toJack: string }
}

export type WizardCable = CableAwaitingKey | WizardWireOutcome

export interface WizardPatchActionTarget {
  readonly patchId?: string
  readonly fromJack: string
  readonly toJack: string
}

export type WizardPatchActionOutcome =
  | { readonly ok: true; readonly patchId?: string; readonly patchName: string; readonly patchEnabled: boolean }
  | { readonly ok: false; readonly message: string }

export type WizardPatchTarget =
  | { readonly kind: 'loading' | 'unavailable' }
  | { readonly kind: 'create'; readonly id: string }
  | { readonly kind: 'saved' | 'draft'; readonly id: string; readonly name: string; readonly enabled: boolean }

export function wiringLabel(patch: WizardPatchTarget): string {
  switch (patch.kind) {
    case 'loading': return '패치 목록 확인 중…'
    case 'unavailable': return '패치 확인 불가 · 나중에 직접 연결할 수 있습니다'
    case 'create': return `새 패치 ${patch.id} 생성 및 활성화`
    case 'saved':
    case 'draft': {
      const title = patch.name && patch.name !== patch.id ? `${patch.name} (${patch.id})` : patch.id
      return `${patch.kind === 'draft' ? '초안' : '패치'} ${title}${patch.enabled ? '' : ' · 꺼짐'}`
    }
  }
}

export function sameWiringTarget(a?: WizardPatchTarget, b?: WizardPatchTarget): boolean {
  if (a === undefined || b === undefined) return a === b
  return a.kind === b.kind && 'id' in a && 'id' in b && a.id === b.id
    && (!('enabled' in a) || ('enabled' in b && a.enabled === b.enabled))
}

/** What the last step says about the cable, and what is left for the operator to do. */
export function wireSummary(wire: WizardCable, patchbayJack: string): { readonly tone: 'ok' | 'warn' | 'info'; readonly text: string } {
  switch (wire.state) {
    case 'awaiting_key': {
      const patch = wire.patch ? wiringLabel(wire.patch) : '선택한 패치'
      return {
        tone: 'warn',
        text: `케이블을 아직 연결하지 않았습니다. 서명 키를 다시 저장하면 대상이 그대로일 때만 연결합니다. ${patch} · ${wire.jacks.fromJack} → ${wire.jacks.toJack}`,
      }
    }
    case 'saved':
      return wire.patchEnabled
        ? { tone: 'ok', text: `패치 "${wire.patchName}"에 케이블 자동 연결 및 저장 완료: ${wire.fromJack} → ${wire.toJack}` }
        : { tone: 'warn', text: `패치 "${wire.patchName}"에 케이블을 저장했지만 현재 패치가 꺼져(enabled = false) 있습니다. 상단 패치 활성화 스위치를 켜야 신호가 전달됩니다 (${wire.fromJack} → ${wire.toJack}).` }
    case 'already_wired':
      if (wire.unsavedDraft) {
        return {
          tone: 'warn',
          text: `초안 "${wire.patchName}"에 케이블이 있지만 아직 저장되지 않았습니다 (${wire.fromJack} → ${wire.toJack}). 상단 저장 버튼을 눌러야 신호가 전달됩니다.`,
        }
      }
      return wire.patchEnabled
        ? { tone: 'ok', text: `패치 "${wire.patchName}"에 이미 연결되어 있습니다: ${wire.fromJack} → ${wire.toJack}` }
        : { tone: 'warn', text: `패치 "${wire.patchName}"에 케이블은 이미 있지만 패치가 꺼져 있습니다. 활성화 스위치를 켜 주세요 (${wire.fromJack} → ${wire.toJack}).` }
    case 'draft_added':
      return {
        tone: 'warn',
        text: `편집 중이던 "${wire.patchName}" 초안에 케이블을 추가했습니다 (${wire.fromJack} → ${wire.toJack}). 상단 저장 버튼을 눌러 반영하세요.`,
      }
    case 'skipped':
      return { tone: 'info', text: `Patchbay 잭(${patchbayJack})이 준비됐습니다 (${wire.reason}). Patchbay 캔버스에서 원하는 Keeper와 직접 이을 수 있습니다.` }
    case 'failed':
      return { tone: 'warn', text: `트리거 잭은 준비됐지만 자동 케이블 연결은 건너뛰었습니다: ${wire.message}` }
  }
}
