import { html } from '../../lib/html'
import type { RackLamp } from '../runtime/addon-rack'
import type { LaneActivity } from './lanes-model'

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

/** The ERR lamp has two states. A recovering turn is not a fault, so no lamp lights for it. */
export type LampFault = 'none' | 'err'

/** A module's two front-panel lamps. ACT and ERR light apart, so running with a fault never reads as one red tag. */
export function LampFace(props: {
  readonly light: ActLight
  readonly label: string
  /** The ERR lamp's word while it is lit, or null while it is dark; an Add-on has a `문제`. */
  readonly err: string | null
}) {
  return html`
    <span className="ln-lamps" data-act=${props.light} data-fault=${props.err === null ? 'none' : 'err'}>
      <span className="ln-lamp" data-lamp="act" aria-hidden="true"></span>
      <span className="ln-lamp-label tnum">${props.label}</span>
      ${props.err !== null && html`
        <span className="ln-lamp" data-lamp="err" aria-hidden="true"></span>
        <span className="ln-lamp-label" data-lamp="err">${props.err}</span>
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

/**
 * A Keeper's ACT lamp, from `LaneActivity`. It lights no ERR lamp: a Keeper card marks a current blocker with
 * its own `!`.
 */
export function ModuleLamps(props: { readonly activity: LaneActivity }) {
  const act = KEEPER_ACT[props.activity]
  return html`<${LampFace} light=${act.light} label=${act.label} err=${null} />`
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
