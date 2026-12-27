/** The field that hides what a person does not look for. The orders alone can be many screens long. */

import { useEffect, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, isSubmitEnter } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { useModels } from './models-view'
import { isAccountFound, isJobFound, isOrderFound, isSeatFound, isUnassignedFound, seek, sought } from './sought'
import { counted, say } from './words'

/** A Keeper or a step that has the words itself comes first, then what stands in the first card that has them. */
const FIRST = ['[data-found]', '.mdl-step', '.mdl-account button', '.mdl-job button']

/** Moves to the first thing that was found, and opens it when it is what the words name: why a Keeper is answered as it is, or a step to change. */
function goToFirst(): void {
  const columns = document.querySelector('.mdl-columns')
  for (const what of FIRST) {
    const first = [...columns?.querySelectorAll<HTMLElement>(what) ?? []].find((element) => element.closest('[hidden]') === null)
    if (!first) continue
    first.scrollIntoView({ block: 'center' })
    first.focus({ preventScroll: true })
    if (first.dataset.found && first.getAttribute('aria-expanded') === 'false') first.click()
    return
  }
}

export function Seek() {
  const { stored } = useModels()
  useEffect(() => () => { sought.value = null }, [])
  return html`
    <label className="mdl-search mdl-seek">
      <${ShellIcon} name="search" size=${14} />
      <input
        type="search"
        data-shortcut-search="true"
        aria-keyshortcuts="/"
        aria-label=${say('이 화면에서 찾기', 'Find on this screen')}
        placeholder=${say('모델, Keeper, 계정 찾기', 'Find a model, Keeper, account')}
        autoComplete="off"
        spellCheck=${false}
        value=${sought.value?.typed ?? ''}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => seek(event.currentTarget.value, stored)}
        onKeyDown=${(event: KeyboardEvent<HTMLInputElement>) => {
          if (sought.peek() === null) return
          if (isSubmitEnter(event)) goToFirst()
          else if (isDismissEscape(event)) sought.value = null
          else return
          event.preventDefault()
        }}
      />
    </label>
  `
}

/** How much was found, for a person who does not see the cards go, and for everybody when there is nothing. */
export function Found() {
  const { shown } = useModels()
  const looks = sought.value
  const orders = looks === null ? 0 : shown.orders.filter(({ name }) => isOrderFound(looks, shown, [name])).length
  const accounts = looks === null ? 0 : shown.services.flatMap((service) => service.accounts).filter(({ name }) => isAccountFound(looks, shown, name)).length
  const jobs = looks === null ? 0 : shown.jobs.filter((job) => isJobFound(looks, shown, job)).length + shown.media.filter((media) => isSeatFound(looks, shown, media)).length
  const isNothing = looks !== null && orders + accounts + jobs === 0 && !isUnassignedFound(looks, shown)
  return html`<p role="status" className=${isNothing ? 'mdl-hint' : 'sr-only'}>${looks !== null && (isNothing
    ? say(`「${looks.typed.trim()}」에 맞는 순서, 계정, 내부 작업이 없습니다.`, `No order, account or internal job has “${looks.typed.trim()}”.`)
    : say(`순서 ${orders}개, 계정 ${accounts}개, 내부 작업 ${jobs}개`, `${counted(orders, 'order')}, ${counted(accounts, 'account')}, ${counted(jobs, 'internal job')}`))}</p>`
}
