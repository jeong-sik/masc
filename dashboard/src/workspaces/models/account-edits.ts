/** What a person does to the accounts of a service. */

import { setService } from './changes'
import type { Edit } from './edit'
import { accountsInOrder, serviceNamed, type ModelAccount, type ModelService, type ModelSettings } from './model-types'

/** The accounts in the order a change starts from. Those nobody has put in order are shown as they come; the first drag or press puts them so. */
export const accountsAsShown = (service: ModelService): readonly ModelAccount[] =>
  service.undecided ? service.accounts.filter((account) => account.enabled) : accountsInOrder(service)

const orderToChange = (service: ModelService): readonly string[] => accountsAsShown(service).map((account) => account.name)

function inOrder(service: ModelService, names: readonly string[]): ModelService {
  const placed = names.flatMap((name, place) => {
    const account = service.accounts.find((entry) => entry.name === name)
    return account ? [{ ...account, place }] : []
  })
  const aside = service.accounts.filter((account) => !names.includes(account.name)).map((account) => ({ ...account, place: null }))
  return { ...service, undecided: false, accounts: [...placed, ...aside] }
}

/** Whether the order of its accounts can be written: it goes with the start, and one this build does not know cannot be named. */
export const canOrder = (service: ModelService): boolean => setService(service) !== null

function serviceEdit({ name, label }: ModelService, { says, deed }: Pick<Edit, 'says' | 'deed'>, change: (service: ModelService) => ModelService | null): Edit {
  return {
    target: { kind: 'service', service: name },
    title: { ko: `${label} 계정 순서`, en: `The ${label} accounts` },
    says,
    deed,
    draw: (settings: ModelSettings) => {
      const before = serviceNamed(settings, name)
      const after = before && change(before)
      return after && canOrder(after) ? { ...settings, services: settings.services.map((entry) => (entry === before ? after : entry)) } : null
    },
    changes: (drawn) => {
      const after = serviceNamed(drawn, name)
      const change = after && setService(after)
      return change ? [change] : []
    },
  }
}

export function moveAccount(service: ModelService, account: ModelAccount, to: number): Edit {
  return serviceEdit(
    service,
    {
      says: {
        ko: `${service.label} 서비스에서 「${account.label}」 계정을 ${to + 1}번으로 옮겼습니다.`,
        en: `Moved “${account.label}” to number ${to + 1} in ${service.label}.`,
      },
      deed: {
        ko: `${service.label} 서비스에서 「${account.label}」 계정을 ${to + 1}번으로 옮긴 것`,
        en: `moving “${account.label}” to number ${to + 1} in ${service.label}`,
      },
    },
    (before) => {
      const names = orderToChange(before)
      if (!before.accounts.some((entry) => entry.name === account.name)) return null
      const rest = names.filter((name) => name !== account.name)
      return inOrder(before, [...rest.slice(0, to), account.name, ...rest.slice(to)])
    },
  )
}

/** Says that the accounts are called in the order they are shown in. */
export function settleAccounts(service: ModelService): Edit {
  return serviceEdit(
    service,
    {
      says: { ko: `${service.label} 계정 순서를 정했습니다.`, en: `Set the order of the ${service.label} accounts.` },
      deed: { ko: `${service.label} 계정 순서를 정한 것`, en: `setting the order of the ${service.label} accounts` },
    },
    (before) => inOrder(before, orderToChange(before)),
  )
}

/** An account that is set aside answers only a step that names it. */
export function setAside(service: ModelService, account: ModelAccount, aside: boolean): Edit {
  return serviceEdit(
    service,
    aside
      ? {
          says: { ko: `「${account.label}」 계정은 이름을 적은 순서에서만 씁니다.`, en: `“${account.label}” now answers only steps that name it.` },
          deed: { ko: `「${account.label}」 계정을 이름을 적은 순서에서만 쓰게 한 것`, en: `keeping “${account.label}” for steps that name it` },
        }
      : {
          says: { ko: `「${account.label}」 계정을 ${service.label} 순서에 넣었습니다.`, en: `Put “${account.label}” in the ${service.label} order.` },
          deed: { ko: `「${account.label}」 계정을 ${service.label} 순서에 넣은 것`, en: `putting “${account.label}” in the ${service.label} order` },
        },
    (before) => {
      if (!before.accounts.some((entry) => entry.name === account.name)) return null
      const rest = orderToChange(before).filter((name) => name !== account.name)
      return inOrder(before, aside ? rest : [...rest, account.name])
    },
  )
}

export function setStart(service: ModelService, start: 'FIRST' | 'BY_KEEPER'): Edit {
  return serviceEdit(
    service,
    start === 'FIRST'
      ? {
          says: { ko: `${service.label} 서비스는 1번 계정부터 부릅니다.`, en: `${service.label} is now called from account 1.` },
          deed: { ko: `${service.label} 서비스를 1번 계정부터 부르게 한 것`, en: `calling ${service.label} from account 1` },
        }
      : {
          says: { ko: `Keeper를 ${service.label} 계정들에 나눠 둡니다.`, en: `Keepers are now spread over the ${service.label} accounts.` },
          deed: { ko: `Keeper를 ${service.label} 계정들에 나눠 둔 것`, en: `spreading Keepers over the ${service.label} accounts` },
        },
    (before) => ({ ...before, start }),
  )
}

export type AccountSetting =
  | { readonly kind: 'enabled'; readonly enabled: boolean }
  | { readonly kind: 'label'; readonly label: string }
  | { readonly kind: 'max_concurrent'; readonly max: number }

export function setAccount(account: ModelAccount, setting: AccountSetting): Edit {
  const parts = accountSettingParts(account, setting)
  return {
    target: { kind: 'account', account: account.name, field: setting.kind },
    title: parts.title,
    says: parts.says,
    deed: parts.deed,
    draw: (settings) => settings.services.some((service) => service.accounts.some((entry) => entry.name === account.name))
      ? {
          ...settings,
          services: settings.services.map((service) => ({
            ...service,
            accounts: service.accounts.map((entry) => (entry.name === account.name ? { ...entry, ...parts.drawn } : entry)),
          })),
        }
      : null,
    changes: () => [{ change: 'set_account', account: account.name, ...parts.body }],
  }
}

/**
 * Takes an account away. The server refuses while a step has nobody else to answer it, and names each one. `agreedOn` is
 * the revision it named them on, once the person lets them go too: on newer settings others could go with them.
 */
export function disconnectAccount({ name, label }: ModelAccount, agreedOn: string | null): Edit {
  return {
    target: { kind: 'account', account: name, field: 'there' },
    title: { ko: `「${label}」 계정 연결 끊기`, en: `Disconnect “${label}”` },
    says: { ko: `「${label}」 계정의 연결을 끊었습니다.`, en: `Disconnected “${label}”.` },
    deed: { ko: `「${label}」 계정의 연결을 끊은 것`, en: `disconnecting “${label}”` },
    gone: { ko: '그 사이에 설정이 바뀌어 연결을 끊지 않았습니다. 다시 확인하세요.', en: 'The settings changed meanwhile, so it was not disconnected. Look again.' },
    held: { ko: `「${label}」 계정은 이미 연결이 끊겨 있습니다.`, en: `“${label}” was already disconnected.` },
    isUndrawn: true,
    draw: (settings) => {
      const isIt = (account: ModelAccount): boolean => account.name === name
      if (!settings.services.some(({ accounts }) => accounts.some(isIt))) return settings
      if (agreedOn !== null && settings.revision !== agreedOn) return null
      return {
        ...settings,
        services: settings.services.map((service) => ({ ...service, accounts: service.accounts.filter((account) => !isIt(account)) })),
      }
    },
    changes: () => [{ change: 'disconnect_account', account: name, with_steps: agreedOn !== null }],
  }
}

function accountSettingParts(account: ModelAccount, setting: AccountSetting): Pick<Edit, 'title' | 'says' | 'deed'> & {
  readonly drawn: Partial<ModelAccount>
  readonly body: { readonly enabled?: boolean; readonly label?: string; readonly max_concurrent?: number }
} {
  switch (setting.kind) {
    case 'enabled':
      return {
        title: setting.enabled
          ? { ko: `「${account.label}」 계정 켜기`, en: `Turn on “${account.label}”` }
          : { ko: `「${account.label}」 계정 끄기`, en: `Turn off “${account.label}”` },
        says: setting.enabled
          ? { ko: `「${account.label}」 계정을 켰습니다.`, en: `Turned on “${account.label}”.` }
          : { ko: `「${account.label}」 계정을 껐습니다.`, en: `Turned off “${account.label}”.` },
        deed: setting.enabled
          ? { ko: `「${account.label}」 계정을 켠 것`, en: `turning on “${account.label}”` }
          : { ko: `「${account.label}」 계정을 끈 것`, en: `turning off “${account.label}”` },
        drawn: { enabled: setting.enabled },
        body: { enabled: setting.enabled },
      }
    case 'label':
      return {
        title: { ko: `「${account.label}」 계정의 새 이름 「${setting.label}」`, en: `Rename “${account.label}” to “${setting.label}”` },
        says: { ko: `계정 이름을 바꿨습니다. 새 이름은 「${setting.label}」 입니다.`, en: `Renamed the account to “${setting.label}”.` },
        deed: { ko: `「${account.label}」 계정의 이름을 바꾼 것`, en: `renaming “${account.label}”` },
        drawn: { label: setting.label },
        body: { label: setting.label },
      }
    case 'max_concurrent':
      return {
        title: { ko: `「${account.label}」 계정을 한 번에 ${setting.max}개까지 부르기`, en: `Let “${account.label}” take ${setting.max} calls at once` },
        says: { ko: `「${account.label}」 계정은 한 번에 ${setting.max}개까지 부릅니다.`, en: `“${account.label}” now takes ${setting.max} calls at once.` },
        deed: { ko: `「${account.label}」 계정을 한 번에 ${setting.max}개까지 부르게 한 것`, en: `letting “${account.label}” take ${setting.max} calls at once` },
        drawn: { maxConcurrent: setting.max },
        body: { max_concurrent: setting.max },
      }
  }
}
