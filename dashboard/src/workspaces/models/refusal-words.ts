/** A refusal said in a sentence. */

import type { BilingualCopy } from '../../lib/copy'
import { serviceNamed, type ModelSettings } from './model-types'
import type { Refusal } from './refusals'
import { accountName, CANNOT_JUDGE, counted, fusionWords, jobWords, seatWords, tokenWords } from './words'

const list = (names: readonly string[]): string => names.join(', ')

function caseWords({ what, name, known }: Extract<Refusal, { readonly code: 'differs_only_in_case' }>): BilingualCopy {
  switch (what) {
    case 'order':
      return {
        ko: `「${name}」 이름은 이미 있는 「${known}」 순서와 대소문자만 다릅니다. 다른 이름을 적어 주세요.`,
        en: `“${name}” differs from the order “${known}” only in upper and lower case. Choose another name.`,
      }
    case 'model':
      return {
        ko: `「${name}」 모델은 이미 쓰는 「${known}」 모델과 대소문자만 다릅니다. 한 가지로 적어 주세요.`,
        en: `“${name}” differs from “${known}” only in upper and lower case. Write the model one way.`,
      }
    case 'account':
      return {
        ko: `「${name}」 이름은 이미 있는 「${known}」 계정과 대소문자만 다릅니다. 다른 이름을 적어 주세요.`,
        en: `“${name}” differs from the account “${known}” only in upper and lower case. Choose another name.`,
      }
  }
}

export function refusalWords(refusal: Refusal, settings: ModelSettings): BilingualCopy {
  switch (refusal.code) {
    case 'unknown_service':
      return { ko: `${refusal.service} 제공자에 연결한 계정이 없습니다.`, en: `No account is connected to ${refusal.service}.` }
    case 'unknown_window':
      return { ko: `${refusal.model} 모델의 컨텍스트 크기를 적어 주세요.`, en: `Say how large the context of ${refusal.model} is.` }
    case 'effort_not_taken':
      return refusal.takes.length > 0
        ? { ko: `이 모델이 지원하는 추론 강도는 ${list(refusal.takes)}입니다.`, en: `This model supports ${list(refusal.takes)}.` }
        : { ko: '이 모델은 추론 강도 설정을 지원하지 않습니다.', en: 'This model does not support reasoning effort.' }
    case 'window_too_small':
      return {
        ko: `컨텍스트가 ${tokenWords(refusal.window)} 토큰뿐입니다. ${tokenWords(refusal.floor)} 토큰보다 크게 해 주세요.`,
        en: `The context is only ${tokenWords(refusal.window)} tokens. Make it larger than ${tokenWords(refusal.floor)}.`,
      }
    case 'request_refused':
      return { ko: refusal.detail, en: refusal.detail }
    case 'nobody_answers':
      return refusal.place.kind !== 'seat' && refusal.place.step === null
        ? { ko: '부를 수 있는 모델이 하나도 안 남습니다.', en: 'This would leave no model that can be called.' }
        : { ko: '켜진 계정이 없습니다.', en: 'No account is on.' }
    case 'accounts_undecided': {
      const service = serviceNamed(settings, refusal.service)?.label ?? refusal.service
      return { ko: `${service} 계정 순서를 먼저 정해 주세요.`, en: `Put the ${service} accounts in order first.` }
    }
    case 'order_in_use': {
      const fusion = fusionWords(refusal.fusionSeats)
      const uses: readonly BilingualCopy[] = [
        ...(refusal.keepers.length > 0 ? [{ ko: `Keeper ${refusal.keepers.length}명`, en: `by ${counted(refusal.keepers.length, 'Keeper')}` }] : []),
        ...(refusal.isDefault ? [{ ko: '따로 정하지 않은 Keeper', en: 'as the default' }] : []),
        ...(refusal.isSpare ? [{ ko: '예비', en: 'as the spare' }] : []),
        ...(refusal.fusionSeats.length > 0 ? [{ ko: fusion.ko, en: `by ${fusion.en}` }] : []),
      ]
      return {
        ko: `「${refusal.order}」 순서를 아직 쓰는 곳이 있습니다: ${list(uses.map((use) => use.ko))}`,
        en: `“${refusal.order}” is still used ${list(uses.map((use) => use.en))}.`,
      }
    }
    case 'order_exists':
      return { ko: `「${refusal.order}」 이름은 이미 쓰고 있습니다. 다른 이름을 적어 주세요.`, en: `The name “${refusal.order}” is already in use. Choose another one.` }
    case 'differs_only_in_case':
      return caseWords(refusal)
    case 'order_absent':
      return { ko: `「${refusal.order}」 순서가 없어졌습니다.`, en: `The order “${refusal.order}” is gone.` }
    case 'model_in_use': {
      const others = [...refusal.jobs.map((job) => jobWords(job).name), ...refusal.seats.map((seat) => seatWords(seat).name)]
      return {
        ko: `${refusal.model} 모델을 아직 부르는 곳이 있습니다: ${list([...refusal.orders, ...others.map((name) => name.ko)])}`,
        en: `${refusal.model} is still called by ${list([...refusal.orders, ...others.map((name) => name.en)])}.`,
      }
    }
    case 'count_missing': {
      const account = accountName(settings, refusal.account)
      return {
        ko: `${account.ko} 계정의 동시 호출 제한을 설정해 주세요.`,
        en: `Set the concurrency limit for ${account.en}.`,
      }
    }
    // Nothing on this screen writes it, so the place in the file is named.
    case 'deadline_missing': {
      const account = accountName(settings, refusal.account)
      return {
        ko: `${account.ko} 계정의 답을 언제까지 기다릴지 알아야 합니다. 설정 파일의 [providers.${refusal.account}] 아래에 exact-body-timeout-s 값을 적어 주세요.`,
        en: `It has to know how long to wait for the ${account.en}. Write exact-body-timeout-s under [providers.${refusal.account}] in the settings file.`,
      }
    }
    case 'answer_form_unstated':
      return {
        ko: '정해진 형식으로 답하는지 알 수 없어 내부 작업에 쓸 수 없습니다.',
        en: 'Not for internal jobs: nothing says whether it answers in a set form.',
      }
    case 'service_does_no_jobs':
      return { ko: '이 제공자는 내부 작업에 쓸 수 없습니다.', en: 'This service is not for internal jobs.' }
    case 'cannot_judge':
      return CANNOT_JUDGE
    // Of images the server refuses a model that nobody has said it of, too.
    case 'reads_no_images':
      return {
        ko: '이 모델은 이미지를 읽는다고 확인되지 않았습니다. 다른 모델을 고르세요.',
        en: 'This model is not known to read images. Choose another model.',
      }
    case 'makes_no_images':
      return {
        ko: '이 모델은 이미지를 만든다고 확인되지 않았습니다. 다른 모델을 고르세요.',
        en: 'This model is not known to make images. Choose another model.',
      }
    case 'limit_missing':
      return { ko: `「${jobWords(refusal.job).name.ko}」 작업은 출력 길이를 정해야 돌아갑니다.`, en: `“${jobWords(refusal.job).name.en}” runs only with an output length limit.` }
    case 'invalid':
    case 'unreadable':
      return { ko: refusal.message, en: refusal.message }
  }
}
