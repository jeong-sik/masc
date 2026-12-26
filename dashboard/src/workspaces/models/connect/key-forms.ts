/**
 * Where a key is pasted: for a service, for another key of an account, and beside the address of a server of one's own.
 * The field is the only place that holds a key, and it is emptied as the key is sent. One that was not taken comes back
 * to it.
 */

import { useEffect, useId, useRef, useState, type RefObject, type SyntheticEvent } from 'react'
import { html } from '../../../lib/html'
import { useModels } from '../models-view'
import { say } from '../words'
import { isFocusLost, OutcomeLines, PageLink, Press } from './connect-parts'
import { isOfTheKey } from './connect-refusals'
import type { KeyResult, RowOutcome } from './row-state'

function KeyInput({ id, input, placeholder, isHeld, isBad, says }: {
  readonly id: string
  readonly input: RefObject<HTMLInputElement | null>
  readonly placeholder?: string
  /** What was sent is out. A key that is pasted meanwhile would go with the form. */
  readonly isHeld: boolean
  readonly isBad: boolean
  readonly says?: string
}) {
  // A browser and a password manager would keep what is typed into a password field. Each has its own way to be asked not to.
  return html`
    <input
      id=${id} ref=${input} className="ap-input mdl-key" type="password" placeholder=${placeholder} readOnly=${isHeld}
      autoComplete="off" autoCapitalize="off" spellCheck=${false}
      data-1p-ignore="true" data-lpignore="true" data-bwignore="true" data-form-type="other"
      aria-invalid=${isBad ? 'true' : undefined} aria-describedby=${says}
    />
  `
}

function takeKey(input: HTMLInputElement | null): string {
  const key = input?.value.trim() ?? ''
  if (input) input.value = ''
  return key
}

/** Another one that is pasted takes its place. To select it would take the cursor along, which can be somewhere else. */
function giveKeyBack(input: HTMLInputElement | null, key: string): void {
  if (!input) return
  input.value = key
  if (document.activeElement === input) input.select()
}

/** Puts the cursor where the person can put it right, unless they are at something else by now. */
function comeBack(form: HTMLElement | null, field: HTMLElement | null): void {
  if (form && (isFocusLost(form) || form.contains(document.activeElement))) field?.focus()
}

export interface KeyFormProps {
  /** What the field is called where another one beside it takes a key too. */
  readonly label?: string
  readonly outcome: RowOutcome | null
  readonly isWaiting: boolean
  /** Where its keys are made. */
  readonly page: string | null
  readonly press: string
  /** The words of the button while the key is out. */
  readonly waits: string
  /** With `rejected` the key comes back to the field, to be sent once more. */
  readonly onKey: (key: string) => Promise<KeyResult>
}

export function KeyForm({ label, outcome, isWaiting, page, press, waits, onKey }: KeyFormProps) {
  const { canChange } = useModels()
  const [isEmpty, setEmpty] = useState(false)
  const form = useRef<HTMLFormElement>(null)
  const input = useRef<HTMLInputElement>(null)
  const inputId = useId()
  const saysId = useId()
  const isBad = isEmpty || outcome?.kind === 'undone'
  useEffect(() => { input.current?.focus() }, [])
  // The key went with the request, so whatever came of it, the next one goes into the same field.
  useEffect(() => { if (outcome !== null) comeBack(form.current, input.current) }, [outcome])
  const send = async (key: string) => {
    if (await onKey(key) === 'rejected') giveKeyBack(input.current, key)
  }
  return html`
    <form
      ref=${form} className="mdl-key-form" autoComplete="off"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (isWaiting || !canChange) return
        const key = takeKey(input.current)
        setEmpty(key === '')
        if (key === '') input.current?.focus()
        else void send(key)
      }}
    >
      <div className="mdl-key-line">
        <label className="mdl-label" htmlFor=${inputId}>${label ?? say('키', 'Key')}</label>
        <${KeyInput} id=${inputId} input=${input} placeholder=${say('키를 붙여 넣으세요', 'Paste the key')} isHeld=${isWaiting} isBad=${isBad} says=${saysId} />
        <${Press} look="primary" isSubmit=${true} saves=${true} isWaiting=${isWaiting} waits=${waits}>${press}<//>
      </div>
      <div id=${saysId}>
        ${isEmpty
          ? html`<p className="ap-field-error" role="alert">${say('키를 붙여 넣으세요.', 'Paste the key.')}</p>`
          : html`<${OutcomeLines} outcome=${outcome} isWaiting=${isWaiting} />`}
      </div>
      <div className="mdl-key-side">
        ${page !== null && html`<${PageLink} href=${page}>${say('키를 만드는 곳', 'Where to make a key')}<//>`}
        <p className="mdl-hint">${say('MASC 서버가 파일에 보관합니다. 화면과 기록에는 남지 않습니다.', 'The MASC server keeps it in a file. It stays on no screen and in no log.')}</p>
      </div>
    </form>
  `
}

type AddressTrouble = 'unreadable' | 'has_password'

/** Reads the address of a server. One that carries a name or a password is not sent: it would stand in the settings for all to read. */
function readAddress(text: string): URL | AddressTrouble {
  if (!URL.canParse(text)) return 'unreadable'
  const url = new URL(text)
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return 'unreadable'
  return url.username !== '' || url.password !== '' ? 'has_password' : url
}

const isOfTheAddress = (outcome: RowOutcome): boolean => outcome.kind === 'undone' && outcome.why.kind === 'refused' && !outcome.why.refusals.some(isOfTheKey)

/** A model server a person runs. Its name is asked, and is its address unless they say one. */
export function AddressForm({ outcome, isWaiting, onServer }: {
  readonly outcome: RowOutcome | null
  readonly isWaiting: boolean
  /** With `rejected` the key comes back to its field, to be sent once more. */
  readonly onServer: (server: { readonly address: string; readonly key: string | null }, label: string) => Promise<KeyResult>
}) {
  const { canChange } = useModels()
  const [address, setAddress] = useState('')
  const [name, setName] = useState('')
  const [trouble, setTrouble] = useState<AddressTrouble | null>(null)
  const form = useRef<HTMLFormElement>(null)
  const addressField = useRef<HTMLInputElement>(null)
  const keyField = useRef<HTMLInputElement>(null)
  const id = useId()
  const read = readAddress(address.trim())
  const host = read instanceof URL ? read.host : null
  const isAtAddress = outcome !== null && isOfTheAddress(outcome)
  useEffect(() => {
    if (outcome !== null) comeBack(form.current, isOfTheAddress(outcome) ? addressField.current : keyField.current)
  }, [outcome])
  const send = async (label: string) => {
    const key = takeKey(keyField.current)
    if (await onServer({ address: address.trim(), key: key === '' ? null : key }, label) === 'rejected') giveKeyBack(keyField.current, key)
  }
  return html`
    <form
      ref=${form} className="mdl-address-form" autoComplete="off"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (isWaiting || !canChange) return
        if (!(read instanceof URL)) {
          setTrouble(read)
          return addressField.current?.focus()
        }
        setTrouble(null)
        void send(name.trim() || read.host)
      }}
    >
      <label className="mdl-label" htmlFor=${`${id}-address`}>${say('주소', 'Address')}</label>
      <div>
        <input
          id=${`${id}-address`} ref=${addressField} className="ap-input" type="text" inputMode="url" autoComplete="off" autoCapitalize="off" spellCheck=${false}
          placeholder="http://127.0.0.1:8000/v1" value=${address} readOnly=${isWaiting}
          aria-invalid=${trouble !== null || isAtAddress ? 'true' : undefined} aria-describedby=${`${id}-address-says`}
          onChange=${(event: SyntheticEvent<HTMLInputElement>) => setAddress(event.currentTarget.value)}
        />
        <div id=${`${id}-address-says`}>
          ${trouble !== null && html`<p className="ap-field-error" role="alert">${trouble === 'unreadable'
            ? say('http://나 https://로 시작하는 주소를 적으세요.', 'Write an address that starts with http:// or https://.')
            : say('주소에 아이디와 비밀번호를 적지 마세요. 키 칸에 적으세요.', 'Leave the name and password out of the address, and write them as the key.')}</p>`}
          ${trouble === null && isAtAddress && html`<${OutcomeLines} outcome=${outcome} />`}
        </div>
      </div>
      <label className="mdl-label" htmlFor=${`${id}-name`}>${say('이름', 'Name')}</label>
      <input
        id=${`${id}-name`} className="ap-input" type="text" autoComplete="off" spellCheck=${false} value=${name} readOnly=${isWaiting}
        placeholder=${host === null ? say('이 화면에서 부를 이름', 'What to call it here') : say(`비우면 ${host}`, `Left empty: ${host}`)}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => setName(event.currentTarget.value)}
      />
      <label className="mdl-label" htmlFor=${`${id}-key`}>${say('키', 'Key')}</label>
      <div>
        <${KeyInput}
          id=${`${id}-key`} input=${keyField} placeholder=${say('없으면 비워 두세요', 'Leave it empty if there is none')}
          isHeld=${isWaiting} isBad=${outcome?.kind === 'undone' && outcome.why.kind === 'refused' && !isAtAddress} says=${`${id}-key-says`}
        />
        <div id=${`${id}-key-says`}>${!isAtAddress && html`<${OutcomeLines} outcome=${outcome} isWaiting=${isWaiting} />`}</div>
      </div>
      <p className="mdl-hint">${say(
        '직접 띄운 모델 서버를 연결합니다. OpenAI API처럼 답하는 서버여야 합니다.',
        'Connects a model server you run. It has to answer like the OpenAI API.',
      )}</p>
      <div className="mdl-form-acts">
        <${Press} look="primary" isSubmit=${true} saves=${true} isWaiting=${isWaiting} waits=${say('연결하는 중', 'Connecting')}>${say('연결', 'Connect')}<//>
      </div>
    </form>
  `
}
