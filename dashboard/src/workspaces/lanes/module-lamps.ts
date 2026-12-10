import { html } from '../../lib/html'
import type { RackLamp, RackModule } from '../runtime/addon-rack'
import { formatRelativeUntilSec } from '../../lib/format-time'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import type { SubscriptionState } from '../runtime/addon-subscriptions'
import type { LaneActivity, LaneKeeperFaultState, ScheduleDrive } from './lanes-model'

/**
 * How an ACT lamp is lit, as on a synth module's gate LED:
 *   pulse  — work moves now (a Keeper's turn runs).
 *   lit    — switched on (an Add-on that is on).
 *   dim    — up, nothing moves.
 *   amber  — waiting on something outside it (a Keeper's runtime path at rest).
 *   changing — being started, cleaned or detached (amber, blinks like `pulse`).
 *   off    — stopped.
 *   unseen — its state is not observed here.
 */
export type ActLight = 'pulse' | 'lit' | 'dim' | 'amber' | 'changing' | 'off' | 'unseen'

/**
 * How a fault reads:
 *   none  — no fault.
 *   err   — the module is blocked by a fault now (red).
 *   retry — it runs while an earlier attempt failed and the turn is recovering (amber).
 * A lamp lights only `none` and `err` (`LampFault`). `retry` colors a Keeper's folded failure line.
 */
export type FaultLight = 'none' | 'err' | 'retry'

/** The ERR lamp has two states. A recovering turn is not a fault, so no lamp lights for it. */
export type LampFault = Exclude<FaultLight, 'retry'>

/** How a Keeper's folded failure reads, one-to-one with the roster's fault state. */
export function keeperFaultLight(state: LaneKeeperFaultState): FaultLight {
  switch (state) {
    case 'none':
      return 'none'
    case 'active_fault':
      return 'err'
    case 'recovering_turn':
      return 'retry'
  }
}

/** A module's two front-panel lamps. ACT and ERR light apart, so running with a fault never reads as one red tag. */
export function LampFace(props: {
  readonly light: ActLight
  readonly label: string
  readonly fault: LampFault
  /** The ERR lamp's word while `fault` is `err`; a flow is `막힘`, an Add-on is `문제`. */
  readonly faultLabel: string
}) {
  return html`
    <span className="ln-lamps" data-act=${props.light} data-fault=${props.fault}>
      <span className="ln-lamp" data-lamp="act" aria-hidden="true"></span>
      <span className="ln-lamp-label tnum">${props.label}</span>
      ${props.fault !== 'none' && html`
        <span className="ln-lamp" data-lamp="err" aria-hidden="true"></span>
        <span className="ln-lamp-label" data-lamp="err">${props.faultLabel}</span>
      `}
    </span>
  `
}

const KEEPER_ACT: Readonly<Record<LaneActivity, { readonly light: ActLight; readonly label: string }>> = {
  turning: { light: 'pulse', label: '턴 도는 중' },
  idle: { light: 'dim', label: '턴 없음' },
  resting: { light: 'amber', label: '경로 휴식' },
  down: { light: 'off', label: '멈춤' },
  unobserved: { light: 'unseen', label: '턴 안 보임' },
}

export interface ModuleLampsProps {
  readonly activity: LaneActivity
  readonly fault: LampFault
  /** For a flow: how many of its Keepers turn now, written after the ACT label while any does. */
  readonly turning?: { readonly count: number; readonly of: number }
  /** The ERR lamp's word while it is `err`; a flow is `막힘`. */
  readonly faultLabel?: string
}

/** A Keeper's or a flow's lamps: ACT from `LaneActivity`, ERR from the flow's blocker. A Keeper card keeps its failure behind a detail button, so it passes `none`. */
export function ModuleLamps(props: ModuleLampsProps) {
  const act = KEEPER_ACT[props.activity]
  const count = props.activity === 'turning' && props.turning !== undefined ? ` ${props.turning.count}/${props.turning.of}` : ''
  return html`<${LampFace} light=${act.light} label=${`${act.label}${count}`} fault=${props.fault} faultLabel=${props.faultLabel ?? '오류'} />`
}

export interface AddonAct {
  readonly light: ActLight
  readonly label: string
  readonly fault: LampFault
}

/**
 * An Add-on module's lamps. The rack's one `lamp` value mixes two facts, so ACT and ERR are read apart.
 * ACT uses the rack's own words (`켜짐`, `바뀌는 중`, `꺼짐`). `trouble` says nothing about whether a worker
 * runs: a failed record does not say its loop stopped, and a declaration with a refused revision can still
 * have its worker running. So ACT is unseen there and ERR carries the fault.
 */
export function addonAct(lamp: RackLamp): AddonAct {
  switch (lamp) {
    case 'on':
      return { light: 'lit', label: '켜짐', fault: 'none' }
    case 'busy':
      return { light: 'changing', label: '바뀌는 중', fault: 'none' }
    case 'off':
      return { light: 'off', label: '꺼짐', fault: 'none' }
    case 'trouble':
      return { light: 'unseen', label: '가동 미확인', fault: 'err' }
  }
}

export function AddonLamps(props: { readonly module: Pick<RackModule, 'lamp'> }) {
  const act = addonAct(props.module.lamp)
  return html`<${LampFace} light=${act.light} label=${act.label} fault=${act.fault} faultLabel="문제" />`
}

/** The lights an LED can draw. `unseen` is the plain unlit dot; `amber` and `changing` belong to module lamps. */
export type LedLight = Extract<ActLight, 'pulse' | 'lit' | 'dim' | 'off' | 'unseen'> | 'err'

const SCHEDULE_LED: Readonly<Record<ScheduleDrive, { readonly light: LedLight; readonly label: string }>> = {
  live: { light: 'pulse', label: '전달 중이거나 전달 대기 중' },
  waiting: { light: 'dim', label: '예정 시각 전' },
  ended: { light: 'off', label: '끝남' },
  unknown: { light: 'unseen', label: '상태 모름' },
}

/**
 * A gate LED. With a `label` it is an image that says its state to assistive technology and on hover; without one
 * the text beside it says the state and the LED is decoration. `err` is the red ERR light.
 */
export function GateLed(props: { readonly light: LedLight; readonly label?: string }) {
  return props.label === undefined
    ? html`<span className="ln-led" data-act=${props.light} aria-hidden="true"></span>`
    : html`<span className="ln-led" data-act=${props.light} role="img" aria-label=${props.label} title=${props.label}></span>`
}

/** A schedule row's gate LED. The row's written status stays beside it; the LED only says if the time is now. */
export function ScheduleLed(props: { readonly drive: ScheduleDrive }) {
  const led = SCHEDULE_LED[props.drive]
  return html`<${GateLed} light=${led.light} label=${led.label} />`
}

export interface ScheduleUntilText {
  readonly text: string
  /** The time has passed while the row is still waiting. */
  readonly overdue: boolean
}

/** Whole seconds, rounded up, so the last minute never prints a fraction. */
export function scheduleUntilText(untilSec: number): ScheduleUntilText {
  if (!(untilSec > 0)) return { text: '시각 지남', overdue: true }
  return { text: formatRelativeUntilSec(Math.ceil(untilSec)), overdue: false }
}

/**
 * How long until a waiting schedule is due, on the shared 5 s clock (text changes at most each minute beyond the last
 * one, so a 1 s clock per row would only re-render). Once the time has passed and the row still waits, it says so.
 */
export function ScheduleUntil(props: { readonly dueUnix: number }) {
  useNowSecondsTicker()
  const nowSec = Math.max(nowSecondsSignal.value, Date.now() / 1000)
  const until = scheduleUntilText(props.dueUnix - nowSec)
  return html`<span className="ln-sched-until tnum" data-overdue=${until.overdue ? 'true' : 'false'}>${until.text}</span>`
}

/**
 * A subscription is a patch cable from an Add-on output to a Keeper. Its LED reads the cable:
 * `lit` — new observations wait at the jack; `dim` — connected, nothing new; `err` — cut or refused;
 * `unseen` — the server sent no reader state.
 */
export function subscriptionLamp(state: SubscriptionState): { readonly light: LedLight; readonly label: string } {
  switch (state) {
    case 'unread':
      return { light: 'lit', label: '새 관측이 기다림' }
    case 'read':
      return { light: 'dim', label: '연결됨' }
    case 'unavailable':
      return { light: 'err', label: '끊김' }
    case 'keeper_cannot_read':
      return { light: 'err', label: '권한 없음' }
    case 'unknown':
      return { light: 'unseen', label: '읽기 상태 모름' }
  }
}
