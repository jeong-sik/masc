/**
 * Choose which settings go into the file that moves to another server, read
 * what the file will hold and leave out, and download it.
 */

import { useEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import {
  exportSettings, loadTransferItems, type LeftOut, type SecretPlace, type SettingsExport, type SettingsItem,
  type TransferItem,
} from '../../api/settings-transfer'
import { toggled } from './host-account-models'
import './settings-export-panel.css'

const ITEM_LABEL: Readonly<Record<SettingsItem, string>> = {
  identity_overrides: '서비스 연결 정의',
  groups: '그룹',
  runtime: '모델·계정·배정 (runtime.toml)',
  prompt_overrides: '바꾼 프롬프트',
  skills: 'Skill',
  keepers: 'Keeper 선언',
  patches: '패치',
  lane_addons: 'Lane Add-on 선언',
  candle_policy: 'Candle 정책',
  live_parameters: '실시간 파라미터',
  repositories: '저장소 목록',
  presets: '프리셋',
  approval_modes: '승인 모드',
  lane_subscriptions: 'Lane 구독',
  channel_bindings: '채널 연결',
  schedules: '예약',
}

const STAYS_HERE = [
  '포트, TLS 인증서, 로그인과 권한 기록, 늘 허용한 승인',
  '사람이 주인인 Keeper 와 패치',
  '비밀값: API 키, 토큰, 비밀번호',
  'Memory, 대화, Task, Goal, Board',
] as const

type Listing =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly items: readonly TransferItem[] }

type Making =
  | { readonly kind: 'idle' }
  | { readonly kind: 'making' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'made'; readonly made: SettingsExport }

function secretPlaceText(place: SecretPlace): string {
  switch (place.kind) {
    case 'provider_inline_key': return `runtime.toml 의 ${place.provider} 키`
    case 'provider_header': return `runtime.toml 의 ${place.provider} 헤더 ${place.header}`
    case 'repository_url': return `저장소 ${place.repository} 의 주소`
  }
}

function leftOutText(reason: LeftOut['reason']): string {
  switch (reason) {
    case 'persons_own': return '사람의 것이라 담지 않음'
    case 'not_recognized': return '어느 항목에도 속하지 않음'
  }
}

function holdingText({ holding }: TransferItem): string {
  switch (holding.kind) {
    case 'documents': return `${holding.count.toLocaleString()}개`
    case 'unreadable': return '읽지 못함'
  }
}

function download(made: SettingsExport) {
  const url = URL.createObjectURL(new Blob([JSON.stringify(made.bundle, null, 2)], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = `masc-settings-${new Date().toISOString().slice(0, 10)}.json`
  link.click()
  URL.revokeObjectURL(url)
}

function MadeFile({ made }: { readonly made: SettingsExport }) {
  return html`
    <section className="set-export-made" data-testid="settings-export-made">
      <h3>파일을 만들었습니다</h3>
      <p>지시문과 프롬프트에 사람이 적은 글이 그대로 들어 있습니다. 비밀 문서로 다루세요.</p>
      ${made.secretPlaces.length > 0 && html`
        <div role="alert" className="ap-error">
          비밀값이 들어 있을 수 있는 자리
          <ul>${made.secretPlaces.map((place) => html`<li key=${secretPlaceText(place)}>${secretPlaceText(place)}</li>`)}</ul>
        </div>
      `}
      ${made.leftOut.length > 0 && html`
        <details>
          <summary>담지 않은 것 ${made.leftOut.length.toLocaleString()}개</summary>
          <ul>
            ${made.leftOut.map((row) => html`
              <li key=${`${row.path}/${row.reason}`}><span className="mono">${row.path}</span> · ${leftOutText(row.reason)}</li>
            `)}
          </ul>
        </details>
      `}
      ${made.lockWarnings.map((warning) => html`<p key=${warning}>설정 잠금을 풀 때 경고: ${warning}</p>`)}
      <button type="button" className="btn-primary" data-testid="settings-export-download" onClick=${() => download(made)}>
        내려받기
      </button>
    </section>
  `
}

export function SettingsExportPanel() {
  const [listing, setListing] = useState<Listing>({ kind: 'loading' })
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set())
  const [making, setMaking] = useState<Making>({ kind: 'idle' })
  const makingAbort = useRef<AbortController | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    void loadTransferItems(controller.signal).then((res) => {
      if (controller.signal.aborted) return
      if (!res.ok) {
        setListing({ kind: 'failed', message: res.error.message })
        return
      }
      setListing({ kind: 'read', items: res.value })
      setChosen(new Set(res.value
        .filter((row) => row.selectedByDefault && row.holding.kind === 'documents')
        .map((row) => row.item)))
    })
    return () => {
      controller.abort()
      makingAbort.current?.abort()
    }
  }, [])

  if (listing.kind === 'loading') return html`<div className="dtable-absent">불러오는 중…</div>`
  if (listing.kind === 'failed') {
    return html`<div role="alert" className="ap-error" data-testid="settings-export-failed">설정 항목을 읽지 못했습니다: ${listing.message}</div>`
  }

  const make = () => {
    const controller = new AbortController()
    makingAbort.current = controller
    setMaking({ kind: 'making' })
    const items = listing.items.map((row) => row.item).filter((item) => chosen.has(item))
    void exportSettings(items, controller.signal).then((res) => {
      if (controller.signal.aborted) return
      setMaking(res.ok ? { kind: 'made', made: res.value } : { kind: 'failed', message: res.error.message })
    })
  }

  // A made file holds what was ticked then. A new choice needs a new file.
  const choose = (item: SettingsItem) => {
    setChosen((before) => toggled(before, item))
    setMaking({ kind: 'idle' })
  }

  return html`
    <div className="set-export-wrap" data-testid="settings-export-panel">
      <p>다른 서버로 옮길 설정을 고르세요.</p>
      <ul className="set-export-items">
        ${listing.items.map((row) => html`
          <li key=${row.item}>
            <label>
              <input type="checkbox" data-item=${row.item} checked=${chosen.has(row.item)}
                disabled=${row.holding.kind === 'unreadable' || making.kind === 'making'}
                onChange=${() => choose(row.item)} />
              <span>${ITEM_LABEL[row.item]}</span>
              <span className="set-export-count">${holdingText(row)}</span>
            </label>
            ${row.holding.kind === 'unreadable' && html`<div className="ap-error">${row.holding.message}</div>`}
            ${row.afterKeepersStart && html`<div className="set-export-note">받는 서버에서 Keeper 를 켠 뒤에 들어갑니다.</div>`}
          </li>
        `)}
      </ul>
      <details>
        <summary>옮기지 않는 것</summary>
        <ul>${STAYS_HERE.map((text) => html`<li key=${text}>${text}</li>`)}</ul>
      </details>
      ${making.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 만들지 못했습니다: ${making.message}</div>`}
      ${making.kind === 'made'
        ? html`<${MadeFile} made=${making.made} />`
        : html`
            <div className="set-export-actions">
              <button type="button" className="btn-primary" data-testid="settings-export-make"
                disabled=${chosen.size === 0 || making.kind === 'making'} onClick=${make}>
                ${making.kind === 'making' ? '만드는 중…' : '파일 만들기'}
              </button>
            </div>
          `}
    </div>
  `
}
