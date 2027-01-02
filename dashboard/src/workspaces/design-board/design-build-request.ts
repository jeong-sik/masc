/** 「Keeper에게 맡기기」: a Keeper puts a design into an app, with the same files that the window of 「코드 받기」 gives a person. */

import { useId, type ChangeEvent, type FormEvent } from 'react'
import { html } from '../../lib/html'
import type { KeeperRosterItem } from '../keepers/types'
import type { Board } from './design-board'
import { KITS, type Kit } from './design-kits'
import { admit, cameIn, comesIn, guestsFor, lookAgain, notFor } from './design-readers'
import { keptRequests, nobodyToChoose, receipt, send, useRecipients, type Writing } from './design-request'
import { revisionRecipients } from './design-revision'
import { isChosen } from './design-store'

interface Build extends Writing {
  readonly recipient: string | null
  readonly where: string
}
const blank: Build = { kind: 'writing', recipient: null, where: '' }
const requestOf = keptRequests(blank)

/** What is to be built: a draft, or the version of it that went out, as this kind of code. */
interface Goods {
  readonly design: string
  readonly draft: number
  readonly version?: string
  readonly kit: Kit
}

export function messageOf({ design, draft, version, kit }: Goods, where: string): string {
  const [what, files] = version === undefined
    ? [`${design}/${draft} 시안을`, 'design_release'] : [`${design}@${version} 판을`, 'design_read']
  return [
    `Design Studio의 ${what} ${KITS[kit].into}에 넣어 주세요.`,
    where.trim() && `넣을 곳 — ${where.trim()}`,
    `${files}로 받은 묶음의 DESIGN.md에 넣는 방법이 있습니다. 다음 판으로 바꿀 수 있게 release.json도 함께 넣어 주세요.`,
    '어디에 넣을지 이 글로 알 수 없으면 먼저 물어 주세요.',
    '다 넣으면 실행한 화면을 시안과 견주어 보고 알려 주세요.',
  ].filter(Boolean).join('\n')
}

export function BuildRequest({ board, ...goods }: Goods & { board: Board }) {
  const { design, draft, version, kit } = goods
  const title = useId()
  const recipients = useRecipients()
  const { people } = recipients
  const known = board.store.design(design).value
  // The same design for another kind of app is another request.
  const request = requestOf(board, design, version ?? draft, kit)
  const state = request.value
  // Whoever opens the window has the design before them.
  if (known.kind !== 'known') return null
  const { owner } = known.value
  const inside = revisionRecipients(known.value)

  const body = () => {
    if (state.kind !== 'writing') return receipt(request, state, blank, people, '답은 대화로 옵니다.')
    // Any Keeper can have the files of a version, and of a draft that a person chose. For another draft it has to be let in.
    const isOpen = version !== undefined || isChosen(known.value, draft)
    const own = people.filter(({ name }) => inside.includes(name))
    const others = isOpen ? people.filter(({ name }) => !inside.includes(name)) : guestsFor(people, inside)
    const choices = [...own, ...others]
    const recipient = choices.find(({ name }) => name === state.recipient)
    const guest = !isOpen && recipient !== undefined && !inside.includes(recipient.name) ? recipient.name : null
    const write = (change: Partial<Pick<Build, 'recipient' | 'where'>>) => {
      if (request.peek() === state) request.value = { ...state, error: undefined, ...change }
    }
    const options = (label: string, members: readonly KeeperRosterItem[]) => members.length > 0 && html`
      <optgroup label=${label}>${members.map(({ name, paused }) => html`
        <option key=${name} value=${name}>${`${name}${name === owner ? ' (작성자)' : ''}${paused ? ' · 일시정지' : ''}`}</option>`)}</optgroup>`
    return html`
      <form className="db-code-order" onSubmit=${(event: FormEvent) => {
        event.preventDefault()
        if (recipient === undefined) return
        void send(request, state, recipient.name, messageOf(goods, state.where), undefined, {
          guest: guest === null ? null : { name: guest, admit: () => admit(board, design, guest, true) },
          check: isOpen ? undefined : () => lookAgain(board.store, design, now =>
            isChosen(now, draft) || revisionRecipients(now).includes(recipient.name) ? null : notFor(recipient.name)),
        })
      }}>
        <select aria-label="받는 Keeper" value=${recipient?.name ?? ''}
          onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => write({ recipient: currentTarget.value })}>
          <option value="" disabled>받는 Keeper 선택</option>
          ${options('이 디자인의 Keeper', own)}
          ${options('다른 Keeper', others)}
        </select>
        <input aria-label="넣을 곳" placeholder="어디에 넣을까요? 예) 주문 앱의 첫 화면" value=${state.where}
          onInput=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => write({ where: currentTarget.value })} />
        <button type="submit" className="db-code-main" disabled=${recipient === undefined}>맡기기</button>
      </form>
      ${nobodyToChoose({ ...recipients, people: choices })
        ?? (state.recipient !== null && recipient === undefined && html`<p role="alert">받는 Keeper를 다시 선택해 주세요.</p>`)}
      ${guest !== null && comesIn(guest)}
      ${state.error && html`<p role="alert">${state.error}</p>`}`
  }
  return html`
    <section className="db-code-way" aria-labelledby=${title}>
      <h3 id=${title}>Keeper에게 맡기기</h3>
      ${body()}
      ${cameIn(state, inside)}
    </section>`
}
