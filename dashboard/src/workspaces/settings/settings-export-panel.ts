/**
 * Choose what moves to another server and download it as one file.
 */

import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { SECRET_GROUPS, sealSecrets, type SecretGroup } from '../../api/settings-secrets'
import {
  exportSettings, loadTransferItems, type LeftOut, type SecretPlace, type TransferItem,
} from '../../api/settings-transfer'
import { SECRET_GROUP_LABEL, SETTINGS_ITEM_LABEL } from './settings-item-label'
import { downloadMoveFile } from './settings-move-file'
import { toggled } from './toggled'
import './settings-export-panel.css'
import './settings-import-panel.css'

/** The server refuses a shorter one. */
const SHORTEST_PASSPHRASE = 12

const SECRET_GROUP_NOTE: Readonly<Record<SecretGroup, string | null>> = {
  keeper_values: 'OAuth 로그인이 든 값은 옛 서버를 끌 때만 옮기세요. 두 서버가 같이 쓰면 한쪽 로그인이 풀립니다.',
  provider_keys: null,
  connector_tokens: '두 서버가 같은 토큰으로 켜져 있으면 둘 다 답합니다.',
}

type Listing =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly items: readonly TransferItem[] }

interface Made {
  readonly lockWarnings: readonly string[]
  readonly leftOut: readonly string[]
  readonly openSecrets: readonly string[]
}

type Making =
  | { readonly kind: 'idle' }
  | { readonly kind: 'making' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'made'; readonly made: Made }

function secretPlaceText(place: SecretPlace): string {
  switch (place.kind) {
    case 'provider_inline_key': return `runtime.toml의 ${place.provider} 키`
    case 'provider_header': return `runtime.toml의 ${place.provider} 헤더 ${place.header}`
    case 'repository_url': return `저장소 ${place.repository}의 주소`
  }
}

function leftOutText({ path, reason }: LeftOut): string {
  switch (reason) {
    case 'persons_own': return `${path} · 다른 사람의 것`
    case 'not_recognized': return `${path} · 어느 항목에도 속하지 않음`
  }
}

function holdingText({ holding }: TransferItem): string {
  switch (holding.kind) {
    case 'documents': return `${holding.count.toLocaleString()}개`
    case 'unreadable': return '읽지 못함'
  }
}

function Listed({ label, rows, open = false }: {
  readonly label: string
  readonly rows: readonly string[]
  readonly open?: boolean
}) {
  return rows.length > 0 && html`
    <details open=${open}>
      <summary>${label} ${rows.length.toLocaleString()}개</summary>
      <ul>${rows.map((row) => html`<li key=${row}>${row}</li>`)}</ul>
    </details>
  `
}

function Passphrase({ label, value, disabled, onInput, testId }: {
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

export function SettingsExportPanel() {
  const [listing, setListing] = useState<Listing>({ kind: 'loading' })
  const [items, setItems] = useState<ReadonlySet<string>>(new Set())
  const [groups, setGroups] = useState<ReadonlySet<string>>(new Set(SECRET_GROUPS))
  const [passphrase, setPassphrase] = useState('')
  const [again, setAgain] = useState('')
  const [making, setMaking] = useState<Making>({ kind: 'idle' })
  const abort = useRef<AbortController | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    void loadTransferItems(controller.signal).then((res) => {
      if (controller.signal.aborted) return
      if (!res.ok) {
        setListing({ kind: 'failed', message: res.error.message })
        return
      }
      setListing({ kind: 'read', items: res.value })
      setItems(new Set(res.value.filter((row) => row.holding.kind === 'documents').map((row) => row.item)))
    })
    return () => {
      controller.abort()
      abort.current?.abort()
    }
  }, [])

  if (listing.kind === 'loading') return html`<div className="dtable-absent" role="status">불러오는 중…</div>`
  if (listing.kind === 'failed') {
    return html`<div role="alert" className="ap-error" data-testid="settings-export-failed">설정 항목을 읽지 못했습니다: ${listing.message}</div>`
  }

  const make = async () => {
    const controller = new AbortController()
    abort.current = controller
    setMaking({ kind: 'making' })
    const chosenItems = listing.items.map((row) => row.item).filter((item) => items.has(item))
    const chosenGroups = SECRET_GROUPS.filter((group) => groups.has(group))
    const [settings, secrets] = await Promise.all([
      chosenItems.length > 0 ? exportSettings(chosenItems, controller.signal) : null,
      chosenGroups.length > 0 ? sealSecrets(chosenGroups, passphrase, controller.signal) : null,
    ])
    if (controller.signal.aborted) return
    if (settings?.ok === false) {
      setMaking({ kind: 'failed', message: settings.error.message })
      return
    }
    if (secrets?.ok === false) {
      setMaking({ kind: 'failed', message: secrets.error.message })
      return
    }
    downloadMoveFile({ settings: settings?.value.bundle, secrets: secrets?.value.file })
    setMaking({
      kind: 'made',
      made: {
        lockWarnings: settings?.value.lockWarnings ?? [],
        leftOut: [
          ...(settings?.value.leftOut ?? []).map(leftOutText),
          ...(secrets?.value.leftOut ?? []).map((row) => `${row.name} · ${row.reason}`),
        ],
        openSecrets: (settings?.value.secretPlaces ?? []).map(secretPlaceText),
      },
    })
  }

  const busy = making.kind === 'making'
  const sealing = groups.size > 0
  const passphraseReady = passphrase.length >= SHORTEST_PASSPHRASE && again === passphrase
  return html`
    <div className="set-export-wrap" data-testid="settings-export-panel">
      <ul className="set-export-items">
        ${listing.items.map((row) => html`
          <li key=${row.item}>
            <label>
              <input type="checkbox" data-item=${row.item} checked=${items.has(row.item)}
                disabled=${row.holding.kind === 'unreadable' || busy}
                onChange=${() => setItems((before) => toggled(before, row.item))} />
              <span>${SETTINGS_ITEM_LABEL[row.item]}</span>
              <span className="set-export-count">${holdingText(row)}</span>
            </label>
            ${row.holding.kind === 'unreadable' && html`<div className="ap-error">${row.holding.message}</div>`}
          </li>
        `)}
        ${SECRET_GROUPS.map((group) => html`
          <li key=${group}>
            <label>
              <input type="checkbox" data-item=${group} checked=${groups.has(group)} disabled=${busy}
                onChange=${() => setGroups((before) => toggled(before, group))} />
              <span>${SECRET_GROUP_LABEL[group]}</span>
            </label>
            ${SECRET_GROUP_NOTE[group] !== null && html`<div className="set-export-note">${SECRET_GROUP_NOTE[group]}</div>`}
          </li>
        `)}
      </ul>
      ${sealing && html`
        <${Passphrase} label=${`시크릿을 묶을 암호 (${SHORTEST_PASSPHRASE}자 이상)`} value=${passphrase} disabled=${busy}
          onInput=${setPassphrase} testId="settings-export-passphrase" />
        <${Passphrase} label="암호 다시" value=${again} disabled=${busy} onInput=${setAgain}
          testId="settings-export-passphrase-again" />
        ${again !== '' && again !== passphrase && html`<div role="alert" className="ap-error">두 암호가 다릅니다.</div>`}
        <p className="set-export-note">암호는 어디에도 저장하지 않습니다. 잊으면 파일을 다시 만들어야 합니다.</p>
      `}
      ${items.size > 0 && html`
        <p data-testid="settings-export-open-part">
          ${sealing && '암호는 시크릿 부분만 묶습니다. '}설정 부분은 지시문과 프롬프트까지 그대로 읽히니 보안 문서로 다루세요.
        </p>
      `}
      <p className="set-export-note">
        로그인(Claude·Codex·GitHub), 포트와 인증서, 샌드박스 이미지, 대화·Memory·Board 같은 기록은 담지 않습니다.
      </p>
      ${making.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 만들지 못했습니다: ${making.message}</div>`}
      <div className="set-export-actions">
        <button type="button" className="btn-primary" data-testid="settings-export-make"
          disabled=${busy || (items.size === 0 && !sealing) || (sealing && !passphraseReady)} onClick=${() => void make()}>
          ${busy ? '만드는 중…' : '내보내기'}
        </button>
      </div>
      ${making.kind === 'made' && html`
        <section className="set-export-made" data-testid="settings-export-made">
          <p>파일을 내려받았습니다.</p>
          <${Listed} label="암호로 묶이지 않은 시크릿" rows=${making.made.openSecrets} open=${true} />
          <${Listed} label="설정 파일 잠금 경고" rows=${making.made.lockWarnings} open=${true} />
          <${Listed} label="담지 않은 것" rows=${making.made.leftOut} />
        </section>
      `}
    </div>
  `
}
