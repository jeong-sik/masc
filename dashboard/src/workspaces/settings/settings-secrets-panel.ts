/**
 * The secret values of a move: seal those of this server under a passphrase,
 * or open such a file and take what this server does not have.
 */

import { useEffect, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import {
  applySecrets, previewSecrets, sealSecrets, SECRET_GROUPS, type AppliedSecret, type SealedSecrets, type SecretGroup,
  type SecretRow,
} from '../../api/settings-secrets'
import { toggled } from './host-account-models'
import { OutcomeLine } from './settings-import-outcome'
import './settings-export-panel.css'
import './settings-import-panel.css'

/** The server refuses a shorter one. */
const SHORTEST_PASSPHRASE = 12

const GROUP_LABEL: Readonly<Record<SecretGroup, string>> = {
  keeper_values: 'Keeper 비밀값',
  provider_keys: 'API 키 파일',
  connector_tokens: 'Discord, Telegram, Slack 토큰',
}

const EXPORT_NOTE: Readonly<Record<SecretGroup, string | null>> = {
  keeper_values: 'OAuth 로그인이 든 값은 옛 서버를 끌 때만 옮기세요. 두 서버가 같이 쓰면 한쪽 로그인이 풀립니다.',
  provider_keys: null,
  connector_tokens: '두 서버가 같은 토큰을 쓰면 둘 다 답합니다.',
}

const IMPORT_NOTE: Readonly<Record<SecretGroup, string | null>> = {
  keeper_values: null,
  provider_keys: null,
  connector_tokens: '옛 서버의 커넥터를 끈 뒤에 고르세요. 이 서버를 다시 시작하면 붙습니다.',
}

function PassphraseField({ label, value, disabled, onInput, testId }: {
  readonly label: string
  readonly value: string
  readonly disabled: boolean
  readonly onInput: (value: string) => void
  readonly testId: string
}) {
  return html`
    <label className="set-import-file">
      ${label}
      <input type="password" autoComplete="new-password" className="ap-input" data-testid=${testId}
        value=${value} disabled=${disabled}
        onInput=${(event: SyntheticEvent<HTMLInputElement>) => onInput(event.currentTarget.value)} />
    </label>
  `
}

function download(sealed: SealedSecrets) {
  const url = URL.createObjectURL(new Blob([JSON.stringify(sealed.file)], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = `masc-secrets-${new Date().toISOString().slice(0, 10)}.json`
  link.click()
  URL.revokeObjectURL(url)
}

type Sealing =
  | { readonly kind: 'idle' }
  | { readonly kind: 'sealing' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'sealed'; readonly sealed: SealedSecrets }

export function SettingsSecretsExport() {
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set(['keeper_values', 'provider_keys']))
  const [passphrase, setPassphrase] = useState('')
  const [again, setAgain] = useState('')
  const [sealing, setSealing] = useState<Sealing>({ kind: 'idle' })
  // A made file opens with the passphrase it was made with. Once that is typed
  // over, the file is no longer offered.
  const typed = (set: (value: string) => void) => (value: string) => {
    set(value)
    setSealing({ kind: 'idle' })
  }
  const abort = useRef<AbortController | null>(null)

  useEffect(() => () => abort.current?.abort(), [])

  const seal = async () => {
    const controller = new AbortController()
    abort.current = controller
    setSealing({ kind: 'sealing' })
    const res = await sealSecrets(SECRET_GROUPS.filter((group) => chosen.has(group)), passphrase, controller.signal)
    if (controller.signal.aborted) return
    setSealing(res.ok ? { kind: 'sealed', sealed: res.value } : { kind: 'failed', message: res.error.message })
  }

  const busy = sealing.kind === 'sealing'
  const long = passphrase.length >= SHORTEST_PASSPHRASE
  return html`
    <section className="set-export-made" data-testid="settings-secrets-export">
      <h3>비밀값 파일</h3>
      <p>따로 저장한 비밀값은 설정 파일에 이름만 있습니다. 값은 암호로 묶은 파일에 따로 담습니다.</p>
      <ul className="set-export-items">
        ${SECRET_GROUPS.map((group) => html`
          <li key=${group}>
            <label>
              <input type="checkbox" data-group=${group} checked=${chosen.has(group)} disabled=${busy}
                onChange=${() => { setChosen((before) => toggled(before, group)); setSealing({ kind: 'idle' }) }} />
              <span>${GROUP_LABEL[group]}</span>
            </label>
            ${EXPORT_NOTE[group] !== null && html`<div className="set-export-note">${EXPORT_NOTE[group]}</div>`}
          </li>
        `)}
      </ul>
      <${PassphraseField} label=${`암호 (${SHORTEST_PASSPHRASE}자 이상)`} value=${passphrase} disabled=${busy}
        onInput=${typed(setPassphrase)} testId="settings-secrets-passphrase" />
      <${PassphraseField} label="암호 다시" value=${again} disabled=${busy}
        onInput=${typed(setAgain)} testId="settings-secrets-passphrase-again" />
      ${again !== '' && again !== passphrase && html`<div className="ap-error">두 암호가 다릅니다.</div>`}
      <p className="set-export-note">암호는 어디에도 저장하지 않습니다. 잊으면 파일을 다시 만들어야 합니다.</p>
      ${sealing.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 만들지 못했습니다: ${sealing.message}</div>`}
      ${sealing.kind === 'sealed'
        ? html`
            <details>
              <summary>담은 것 ${sealing.sealed.names.length.toLocaleString()}개</summary>
              <ul>${sealing.sealed.names.map((name) => html`<li key=${name} className="mono">${name}</li>`)}</ul>
            </details>
            ${sealing.sealed.leftOut.length > 0 && html`
              <details>
                <summary>담지 않은 것 ${sealing.sealed.leftOut.length.toLocaleString()}개</summary>
                <ul>${sealing.sealed.leftOut.map((row) => html`
                  <li key=${row.name}><span className="mono">${row.name}</span> · ${row.reason}</li>
                `)}</ul>
              </details>
            `}
            <button type="button" className="btn-primary" data-testid="settings-secrets-download"
              onClick=${() => download(sealing.sealed)}>내려받기</button>
          `
        : html`
            <button type="button" className="btn-primary" data-testid="settings-secrets-seal"
              disabled=${busy || chosen.size === 0 || !long || again !== passphrase} onClick=${() => void seal()}>
              ${busy ? '묶는 중… 몇 초 걸립니다' : '비밀값 파일 만들기'}
            </button>
          `}
    </section>
  `
}

type Picked =
  | { readonly kind: 'none' }
  | { readonly kind: 'unreadable'; readonly name: string }
  | { readonly kind: 'read'; readonly name: string; readonly file: unknown }

type Reading =
  | { readonly kind: 'closed' }
  | { readonly kind: 'opening' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'open'; readonly rows: readonly SecretRow[] }
  | { readonly kind: 'applying'; readonly rows: readonly SecretRow[] }
  | { readonly kind: 'unanswered'; readonly rows: readonly SecretRow[]; readonly message: string }
  | { readonly kind: 'applied'; readonly rows: readonly SecretRow[]; readonly applied: readonly AppliedSecret[] }

function SecretRows({ group, rows, chosen, locked, choose, outcomes }: {
  readonly group: SecretGroup
  readonly rows: readonly SecretRow[]
  readonly chosen: ReadonlySet<string>
  readonly locked: boolean
  readonly choose: (name: string) => void
  readonly outcomes: ReadonlyMap<string, AppliedSecret['outcome']>
}) {
  const same = rows.filter((row) => row.standing.kind === 'same').length
  return html`
    <section data-group=${group}>
      <h3>${GROUP_LABEL[group]}</h3>
      ${IMPORT_NOTE[group] !== null && html`<div className="set-import-warning">${IMPORT_NOTE[group]}</div>`}
      <ul className="set-import-rows">
        ${rows.filter((row) => row.standing.kind !== 'same').map((row) => {
          const outcome = outcomes.get(row.name)
          return html`
            <li key=${row.name} className="set-import-row" data-standing=${row.standing.kind}>
              <label className="set-import-head">
                ${row.standing.kind === 'add' && html`
                  <input type="checkbox" checked=${chosen.has(row.name)} disabled=${locked}
                    onChange=${() => choose(row.name)} />
                `}
                <span className="mono">${row.name}</span>
              </label>
              ${row.standing.kind === 'refused' && html`<div className="ap-error">${row.standing.reason}</div>`}
              ${row.restartRequired && row.standing.kind === 'add' && html`
                <div className="set-import-warning">저장 후 서버를 다시 시작할 때까지 이 범위의 Keeper 명령이 실패할 수 있습니다.</div>
              `}
              ${outcome !== undefined && html`<${OutcomeLine} outcome=${outcome} />`}
            </li>
          `
        })}
      </ul>
      ${same > 0 && html`<p className="set-export-note">여기와 같은 것 ${same.toLocaleString()}개</p>`}
    </section>
  `
}

export function SettingsSecretsImport() {
  const [picked, setPicked] = useState<Picked>({ kind: 'none' })
  const [passphrase, setPassphrase] = useState('')
  const [reading, setReading] = useState<Reading>({ kind: 'closed' })
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set())
  const abort = useRef<AbortController | null>(null)

  useEffect(() => () => abort.current?.abort(), [])

  const started = () => {
    abort.current?.abort()
    const controller = new AbortController()
    abort.current = controller
    return controller.signal
  }

  const pick = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.currentTarget.files?.[0]
    event.currentTarget.value = ''
    if (file === undefined) return
    const signal = started()
    setReading({ kind: 'closed' })
    try {
      const read: unknown = JSON.parse(await file.text())
      if (!signal.aborted) setPicked({ kind: 'read', name: file.name, file: read })
    } catch {
      if (!signal.aborted) setPicked({ kind: 'unreadable', name: file.name })
    }
  }

  // A token is ticked by the person who turned the old connector off.
  const open = async (file: unknown) => {
    const signal = started()
    setReading({ kind: 'opening' })
    const res = await previewSecrets(file, passphrase, signal)
    if (signal.aborted) return
    if (!res.ok) {
      setReading({ kind: 'failed', message: res.error.message })
      return
    }
    setReading({ kind: 'open', rows: res.value })
    setChosen(new Set(res.value
      .filter((row) =>
        row.standing.kind === 'add' && row.group !== 'connector_tokens' && !row.restartRequired)
      .map((row) => row.name)))
  }

  // What the file was opened with is what the save sends.
  const typePassphrase = (value: string) => {
    setPassphrase(value)
    setReading((before) => before.kind === 'open' || before.kind === 'failed' ? { kind: 'closed' } : before)
  }

  const apply = async (file: unknown, rows: readonly SecretRow[]) => {
    const signal = started()
    setReading({ kind: 'applying', rows })
    const res = await applySecrets(file, passphrase, rows.map((row) => row.name).filter((name) => chosen.has(name)), signal)
    if (signal.aborted) return
    setReading(res.ok
      ? { kind: 'applied', rows, applied: res.value }
      : { kind: 'unanswered', rows, message: res.error.message })
  }

  const busy = reading.kind === 'opening' || reading.kind === 'applying'
  const outcomes = new Map(reading.kind === 'applied' ? reading.applied.map((row) => [row.name, row.outcome]) : [])
  return html`
    <details data-testid="settings-secrets-import">
      <summary>비밀값 파일이 있으면 설정 파일보다 먼저 여세요</summary>
      <p>API 키 파일이 먼저 있어야 그 계정을 쓰는 runtime.toml 이 저장됩니다. 여기에 이미 있는 값은 바꾸지 않습니다.</p>
      <label className="set-import-file">
        비밀값 파일
        <input type="file" accept=".json,application/json" data-testid="settings-secrets-file" disabled=${busy}
          onChange=${(event: ChangeEvent<HTMLInputElement>) => void pick(event)} />
      </label>
      ${picked.kind === 'unreadable' && html`<div role="alert" className="ap-error">${picked.name}: JSON 파일이 아닙니다.</div>`}
      ${picked.kind === 'read' && html`
        <p className="mono">${picked.name}</p>
        <${PassphraseField} label="암호" value=${passphrase} disabled=${busy} onInput=${typePassphrase}
          testId="settings-secrets-open-passphrase" />
        <button type="button" className="btn-primary" data-testid="settings-secrets-open"
          disabled=${busy || passphrase.length < SHORTEST_PASSPHRASE} onClick=${() => void open(picked.file)}>
          ${reading.kind === 'opening' ? '여는 중… 몇 초 걸립니다' : '열어서 견주기'}
        </button>
        ${reading.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 열지 못했습니다: ${reading.message}</div>`}
        ${reading.kind === 'unanswered' && html`
          <div role="alert" className="ap-error">
            저장 결과를 받지 못했습니다: ${reading.message} 일부는 저장됐을 수 있으니 다시 열어 보세요.
          </div>
        `}
        ${'rows' in reading && SECRET_GROUPS.map((group) => {
          const rows = reading.rows.filter((row) => row.group === group)
          return rows.length > 0 && html`
            <${SecretRows} key=${group} group=${group} rows=${rows} chosen=${chosen} outcomes=${outcomes}
              locked=${reading.kind !== 'open'} choose=${(name: string) => setChosen((before) => toggled(before, name))} />
          `
        })}
        ${(reading.kind === 'open' || reading.kind === 'applying') && html`
          <button type="button" className="btn-primary" data-testid="settings-secrets-apply"
            disabled=${busy || chosen.size === 0} onClick=${() => void apply(picked.file, reading.rows)}>
            ${reading.kind === 'applying' ? '저장하는 중…' : `고른 비밀값 ${chosen.size.toLocaleString()}개 저장`}
          </button>
        `}
      `}
    </details>
  `
}
