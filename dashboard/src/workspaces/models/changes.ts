/**
 * The changes `POST /api/v1/runtime/models` takes, and how the parts of the
 * document are written in one. The server saves every change of a request or
 * none of them.
 */

import { accountsInOrder, type ModelOrder, type ModelService, type ModelStep, type SeatName } from './model-types'
import type { PlaceIn } from './parts'

/** A key that is left out is not set. */
export interface StepBody {
  readonly service: string
  readonly model: string
  readonly effort?: string
  readonly thinking?: boolean
  readonly accounts?: readonly string[]
  readonly request?: Readonly<Record<string, unknown>>
}

/** What a model is replaced with. A key that is left out keeps what the step has; `null` clears it. */
export interface ReplacementBody {
  readonly service: string
  readonly model: string
  readonly effort?: string | null
  readonly thinking?: boolean | null
  readonly request?: null
}

/** A step by where it stands, the way a refusal names it. */
export type PlaceBody =
  | { readonly order: string; readonly step: number }
  | { readonly job: string; readonly step: number }
  | { readonly seat: SeatName }

export type ServiceStartName = 'first' | 'by_keeper'

export type Change =
  | { readonly change: 'set_order'; readonly order: string; readonly steps: readonly StepBody[]; readonly max_context: number | null }
  | { readonly change: 'rename_order'; readonly order: string; readonly to: string }
  | { readonly change: 'remove_order'; readonly order: string }
  | { readonly change: 'set_default'; readonly order: string }
  | { readonly change: 'set_spare'; readonly order: string | null }
  | { readonly change: 'set_takes_spare'; readonly order: string; readonly takes_spare: boolean }
  | { readonly change: 'assign'; readonly keepers: readonly string[]; readonly order: string | null }
  | { readonly change: 'replace_model'; readonly service: string; readonly model: string; readonly with: ReplacementBody }
  | { readonly change: 'set_service'; readonly service: string; readonly accounts: readonly string[]; readonly start: ServiceStartName }
  /** `max_context: null` leaves it to the catalog. */
  | {
      readonly change: 'describe_model'
      readonly service: string
      readonly model: string
      readonly max_context: number | null
      readonly tools_support?: boolean
      readonly efforts?: readonly string[]
      readonly images_support?: boolean
    }
  | { readonly change: 'set_account'; readonly account: string; readonly enabled?: boolean; readonly label?: string; readonly max_concurrent?: number }
  | { readonly change: 'set_context_cap'; readonly tokens: number | null }
  /** `steps: null` lets the job go by the default order, and `max_output_tokens: null` takes its limit away. */
  | { readonly change: 'set_job'; readonly job: string; readonly steps?: readonly StepBody[] | null; readonly enabled?: boolean; readonly max_output_tokens?: number | null }
  | { readonly change: 'set_media'; readonly seat: SeatName; readonly step: StepBody | null }
  /** `with_steps` are the steps somebody agreed to lose with it. Unless just those would go, nothing does, and the refusal names them all. */
  | { readonly change: 'disconnect_account'; readonly account: string; readonly with_steps: readonly PlaceBody[] }

/** A step as a write sends it and a preset keeps it. The request values go back as they came, whether or not a person can edit them here. */
export function stepBody(step: Pick<ModelStep, 'service' | 'model' | 'effort' | 'thinking' | 'ownAccounts' | 'request'>): StepBody {
  return {
    service: step.service,
    model: step.model,
    ...(typeof step.effort === 'string' && { effort: step.effort }),
    ...(typeof step.thinking === 'boolean' && { thinking: step.thinking }),
    ...(step.ownAccounts && { accounts: step.ownAccounts }),
    ...(step.request.length > 0 && {
      request: Object.fromEntries(step.request.map((value): [string, unknown] => [value.key, JSON.parse(value.valueJson)])),
    }),
  }
}

function placeBody(at: PlaceIn): PlaceBody {
  switch (at.kind) {
    case 'order':
      return { order: at.name, step: at.step }
    case 'job':
      return { job: at.name, step: at.step }
    case 'seat':
      return { seat: at.seat }
  }
}

export const disconnect = (account: string, places: readonly { readonly in: PlaceIn }[]): Change =>
  ({ change: 'disconnect_account', account, with_steps: places.map((place) => placeBody(place.in)) })

export function setOrder(order: ModelOrder): Change {
  return { change: 'set_order', order: order.name, steps: order.steps.map(stepBody), max_context: order.contextLimit ?? null }
}

/** `null` for a start this build does not know: writing the accounts would also write a start, and it cannot be named. */
export function setService(service: ModelService): Change | null {
  const accounts = accountsInOrder(service).map((account) => account.name)
  switch (service.start) {
    case 'FIRST':
      return { change: 'set_service', service: service.name, accounts, start: 'first' }
    case 'BY_KEEPER':
      return { change: 'set_service', service: service.name, accounts, start: 'by_keeper' }
    default: {
      const unnamed: '%future added value' = service.start
      void unnamed
      return null
    }
  }
}
