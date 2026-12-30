// The subscriptions a signed-in person may connect on the account server, as
// `Query.personIntegrations` lists them
// (lib/person_integrations_view.mli): each provider of
// runtime.toml the person may use, how it is connected (`login` through its
// official client, `key` with an API key), and whether the server refuses its
// calls. 계정 → 내 모델 계정 lists them below the accounts the person has
// connected.

import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { ReactElement } from 'react'
import type { MultiAccountIntegration, PersonIntegrationRefusal } from '../runtime/types'

export type ConnectWay = 'login' | 'key'

export interface PersonConnectRow {
  readonly integrationId: string
  readonly displayName: string
  /** The ways the server offers, in its order. */
  readonly ways: readonly ConnectWay[]
  /** Labels the server sent that this page does not know. Shown, not acted on. */
  readonly unknownWays: readonly string[]
  /** Why the server calls no model with an account of it; null when it does. */
  readonly refusal: PersonIntegrationRefusal | null
  /** The person already holds an account of this provider. */
  readonly connected: boolean
}

function connectWayOf(label: string): ConnectWay | null {
  switch (label) {
    case 'login':
      return 'login'
    case 'key':
      return 'key'
    default:
      return null
  }
}

export function personConnectRows(
  integrations: readonly MultiAccountIntegration[],
  connectedIntegrationIds: ReadonlySet<string>,
): readonly PersonConnectRow[] {
  return integrations.map((integration) => {
    const ways: ConnectWay[] = []
    const unknownWays: string[] = []
    for (const label of integration.connect) {
      const way = connectWayOf(label)
      if (way === null) unknownWays.push(label)
      else if (!ways.includes(way)) ways.push(way)
    }
    return {
      integrationId: integration.integration_id,
      displayName: integration.display_name,
      ways,
      unknownWays,
      refusal: integration.calls === 'refused' ? integration.refusal : null,
      connected: connectedIntegrationIds.has(integration.integration_id),
    }
  })
}

/** Why the service cannot be connected, and what the person can do about it. */
function refusalWords(why: PersonIntegrationRefusal): string {
  switch (why) {
    case 'native_unpublished':
      return resolveCopy({ ko: '서버가 아직 준비되지 않았습니다. 잠시 뒤 새로고침하세요.', en: 'The server is not ready yet. Refresh in a moment.' })
    case 'native_tools_reach_other_homes':
    case 'native_tools_reach_person_homes':
      return resolveCopy({ ko: '개인 계정으로는 연결할 수 없게 막아 두었습니다. 내장 도구가 같은 컴퓨터에 있는 다른 계정의 파일까지 읽을 수 있기 때문입니다.', en: 'It cannot be used with a personal account, because its built-in tools could read the account files of other people.' })
    case 'person_homes_unread':
      return resolveCopy({ ko: '지금은 쓸 수 없습니다. 서버가 계정 폴더를 읽지 못했으니 관리자에게 알려 주세요.', en: 'It cannot be used now, because the server could not read the account folders. Tell its administrator.' })
  }
}

export function PersonConnectList({
  rows,
  busy,
  keyForm,
  onLogin,
  onKey,
}: {
  readonly rows: readonly PersonConnectRow[]
  readonly busy: boolean
  /** The form for a key, in the row of the service it is for. */
  readonly keyForm: { readonly integrationId: string; readonly form: ReactElement } | null
  readonly onLogin: (integrationId: string) => void
  readonly onKey: (integrationId: string) => void
}): ReactElement {
  const offered = rows.filter((row) => row.refusal === null)
  const refused = rows.filter((row) => row.refusal !== null)
  return html`
    <div data-testid="person-connect-list" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>${resolveCopy({ ko: '연결할 수 있는 서비스', en: 'Services you can connect' })}</div>
      ${offered.length === 0
        ? html`<div className="dtable-absent">${resolveCopy({ ko: '이 서버에는 연결할 수 있는 서비스가 없습니다. 관리자에게 문의하세요.', en: 'This server has no service to connect. Ask its administrator.' })}</div>`
        : offered.map((row) => html`
            <div
              key=${row.integrationId}
              data-testid="person-connect-row"
              style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-quiet)', borderRadius: 'var(--radius-sm)', flexWrap: 'wrap' }}
            >
              <div>
                <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }} title=${row.integrationId}>${row.displayName}</div>
                <div className="ap-muted">
                  ${[
                    ...(row.connected ? [resolveCopy({ ko: '연결됨', en: 'Connected' })] : []),
                    ...(row.unknownWays.length > 0 ? [`${resolveCopy({ ko: '모르는 연결 방식', en: 'Unknown way to connect' })}: ${row.unknownWays.join(', ')}`] : []),
                  ].join(' · ')}
                </div>
              </div>
              <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                ${row.ways.map((way) => way === 'login'
                  ? html`<button key="login" type="button" className="btn-ghost" disabled=${busy} onClick=${() => onLogin(row.integrationId)}>${resolveCopy({ ko: '로그인으로 연결', en: 'Connect by signing in' })}</button>`
                  : html`<button key="key" type="button" className="btn-ghost" disabled=${busy} onClick=${() => onKey(row.integrationId)}>${resolveCopy({ ko: 'API 키로 연결', en: 'Connect with an API key' })}</button>`)}
              </div>
              ${keyForm?.integrationId === row.integrationId && keyForm.form}
            </div>
          `)}
      ${refused.map((row) => html`
        <p key=${row.integrationId} data-testid="person-connect-refused" className="ap-muted" style=${{ margin: 0 }}>
          <strong>${row.displayName}</strong> ${row.refusal !== null && refusalWords(row.refusal)}
        </p>
      `)}
    </div>
  `
}
