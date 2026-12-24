/**
 * The models a person can check on an account of a service, or why there are
 * none. The row's form and the check after a sign-in both read it here.
 */

import { resolveCopy } from '../../lib/copy'
import { serviceGoneWords } from '../provider-credentials/account-facts'
import type { MultiAccountIntegration, PersonModel } from '../runtime/types'
import type { CheckChoice } from './account-check'

export type OfferedModels = readonly [PersonModel, ...PersonModel[]]

/** `service_gone`: the services were read and this one is not among them, since
    it was taken out of the settings after the account was connected. */
export type NoModels = 'unread' | 'service_gone' | 'no_model'

export type CheckOffer =
  | { readonly kind: 'models'; readonly models: OfferedModels }
  | { readonly kind: 'none'; readonly why: NoModels }

/** `integrations` is `null` while the services are not read. */
export function checkOffer(integrationId: string, integrations: readonly MultiAccountIntegration[] | null): CheckOffer {
  if (integrations === null) return { kind: 'none', why: 'unread' }
  const service = integrations.find((i) => i.integration_id === integrationId)
  if (service === undefined) return { kind: 'none', why: 'service_gone' }
  const [first, ...others] = service.models
  return first === undefined ? { kind: 'none', why: 'no_model' } : { kind: 'models', models: [first, ...others] }
}

export function noModelsWords(why: NoModels): string {
  switch (why) {
    case 'unread':
      return resolveCopy({ ko: '이 서비스의 모델을 아직 읽지 못했습니다.', en: 'The models of this service are not read yet.' })
    case 'service_gone':
      return serviceGoneWords()
    case 'no_model':
      return resolveCopy({ ko: '이 서비스의 모델 가운데 이 계정으로 부를 수 있는 것이 없습니다.', en: 'None of the models of this service can be called with this account.' })
  }
}

/** The check of a new account: the model the server lists first, with the rest left to the service. */
export function firstCheck([first]: OfferedModels): CheckChoice {
  return { model: first.model, effort: null, thinking: null }
}
