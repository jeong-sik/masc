import { useEffect, useRef, useState } from 'react'
import { CircleAlert, CircleCheck, ScanLine } from 'lucide-react'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { providers, type Channel } from '../keepers/external-activity'
import { ActivityTime } from './connector-activity'

const outcomes = {
  verified: '봇 계정을 확인했습니다. 실제 전달 여부는 발신 기록에서 확인하세요.',
  schema_ready: '메시지 DB에서 수신 쿼리를 준비했습니다. 발신 권한은 확인하지 않았습니다.',
  disabled: '설정에서 연결을 켠 뒤 다시 점검하세요.',
  invalid_config: '설정을 적용하지 못했습니다. 아래 설정을 확인하세요.',
  not_configured: '봇 토큰을 등록하면 계정을 확인할 수 있습니다.',
  inactive: '선택한 전용 앱이 열리지 않았습니다. 아래에서 해당 Keeper의 앱 상태를 확인하세요.',
  changed: '점검 중 설정이나 계정이 바뀌었습니다. 새로고침한 뒤 다시 점검하세요.',
  identity_mismatch: '응답한 봇이나 워크스페이스가 현재 접속한 계정과 다릅니다. 선택한 연결의 토큰을 확인하세요.',
  unauthorized: '서비스에서 인증을 거부했습니다. 봇 토큰이 만료되거나 취소됐는지 확인하세요.',
  forbidden: '서비스에서 접근을 거부했습니다. 앱 권한을 확인하세요.',
  rate_limited: '서비스의 요청 한도에 도달했습니다. 잠시 뒤 다시 점검하세요.',
  unavailable: '서비스에 연결할 수 없습니다. 네트워크와 서비스 상태를 확인하세요.',
  invalid_response: '응답에서 봇 계정을 확인하지 못했습니다. 토큰 종류를 확인하세요.',
  db_missing: '메시지 DB를 찾지 못했습니다. Mac에서 메시지 앱에 로그인하고 아래 DB 경로를 확인하세요.',
  db_denied: 'Mac에서 MASC를 실행하는 앱의 전체 디스크 접근 권한과 폴더 읽기 권한을 확인하세요.',
  db_unreadable: '메시지 DB를 열거나 수신 쿼리를 준비할 수 없습니다. DB 경로와 파일 형식을 확인하세요.',
} as const

type Verdict = keyof typeof outcomes
type Target = { name: Channel; keeper: string | null }
type Result = { verdict: Verdict; date: Date }
const localOnly = new Set<Verdict>(['schema_ready', 'db_missing', 'db_denied', 'db_unreadable'])
const common = new Set<Verdict>(['disabled', 'invalid_config', 'changed'])

export function decodeCheck(raw: unknown, target: Target): Result {
  if (isRecord(raw) && raw.schema === 'masc.connector_check.v1' && raw.name === target.name
    && raw.keeper === target.keeper && typeof raw.checked_at === 'string'
    && typeof raw.status === 'string' && Object.prototype.hasOwnProperty.call(outcomes, raw.status)) {
    const verdict = raw.status as Verdict
    const date = new Date(raw.checked_at)
    const allowed = common.has(verdict) || (localOnly.has(verdict) === (target.name === 'imessage')
      && (verdict !== 'inactive' || !!target.keeper))
    if (allowed && Number.isFinite(date.getTime())) return { verdict, date }
  }
  throw new Error('점검한 연결과 응답이 일치하지 않습니다.')
}

type Progress = { kind: 'idle' | 'checking' | 'error' } | ({ kind: 'done' } & Result)

// Keyed by session, connector, selected app and the status revision. Neither a
// late response nor a previous badge can outlive a change of those inputs.
function CheckButton({ target }: { target: Target }) {
  const [progress, setProgress] = useState<Progress>({ kind: 'idle' })
  const flight = useRef<AbortController | null>(null)
  useEffect(() => () => {
    flight.current?.abort()
    flight.current = null
  }, [])

  const run = async () => {
    if (flight.current || !canManageWorkspaceContent(authSession.peek())) return
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    const current = () => flight.current === controller && !controller.signal.aborted && isEpochCurrent(epoch)
    flight.current = controller
    setProgress({ kind: 'checking' })
    try {
      const response = await apiMutate('POST', '/api/v1/gate/connector/check',
        target.keeper ? target : { name: target.name },
        { signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode: raw => decodeCheck(raw, target) })
      if (current()) setProgress(response.ok ? { kind: 'done', ...response.value } : { kind: 'error' })
    } catch {
      if (current()) setProgress({ kind: 'error' })
    } finally {
      if (flight.current === controller) flight.current = null
    }
  }

  const ok = progress.kind === 'done' && (progress.verdict === 'verified' || progress.verdict === 'schema_ready')
  const checking = progress.kind === 'checking'
  const local = target.name === 'imessage'
  const action = local ? 'DB 점검' : '봇 계정 점검'
  const Icon = ok ? CircleCheck : CircleAlert
  return html`
    <button className="btn-ghost conn-check-button" type="button" onClick=${run}
      disabled=${checking} aria-busy=${checking} aria-label=${providers[target.name] + ' ' + action}>
      <${ScanLine} aria-hidden="true" size=${16} />${checking ? '점검 중…' : action}
    </button>
    <div className="conn-check-result" data-tone=${ok ? 'ok' : 'warn'} role="status" aria-live="polite">
      ${progress.kind === 'done' && html`<${Icon} size=${16} aria-hidden="true" />
        <span>${outcomes[progress.verdict]}</span><${ActivityTime} date=${progress.date} />`}
      ${progress.kind === 'error' && html`<${Icon} size=${16} aria-hidden="true" />
        <span>점검 결과를 받지 못했습니다. 새로고침한 뒤 다시 시도하세요.</span>`}
    </div>`
}

function slackTargets(row: GateConnectorRow) {
  const apps = row.gateway?.slackApps?.apps ?? []
  const shared = apps.find(app => app.kind === 'shared')
  const dedicated = apps.flatMap(app => app.kind === 'keeper' && app.keeper_name
    ? [{ key: app.keeper_name, label: app.keeper_name + ' 전용 봇', app }] : [])
  return [{ key: '', label: '공용 앱', app: shared }, ...dedicated]
}

export function ConnectorCheck({ id, row, keeper, ready, revision }: {
  id: Channel; row: GateConnectorRow; keeper?: string; ready: boolean; revision: number
}) {
  const options = id === 'slack' ? slackTargets(row) : []
  const [selected, select] = useState(() =>
    options.find(item => keeper && item.key === keeper)?.key
    ?? options.find(item => item.app?.phase === 'open' && item.app.connected)?.key
    ?? (!row.gateway?.bot_token_present && options[1] ? options[1].key : ''))
  const choice = options.find(item => item.key === selected)
  const chosen = choice?.app
  const missing = id === 'slack' && !choice
  const scope = id === 'imessage' ? '대화 내용을 읽지 않고 수신 준비 상태를 확인합니다.'
    : '메시지를 보내지 않고 계정 인증만 확인합니다.'
  return html`<div className="conn-check" data-testid="connector-check">
    <div className="conn-check-note">
      ${options.length > 1 || missing ? html`
        <select aria-label="점검할 Slack 앱" value=${selected}
          onChange=${(e: Event) => select((e.currentTarget as HTMLSelectElement).value)}>
          ${missing && html`<option value=${selected} disabled>앱을 다시 선택하세요</option>`}
          ${options.map(item => html`<option key=${item.key} value=${item.key}>
            ${item.label}${item.app?.workspace_id && ' · ' + item.app.workspace_id}
          </option>`)}
        </select>
        ${chosen && html`<span data-tone=${chosen.connected ? 'ok' : 'idle'}>
          ${chosen.connected ? '접속 중' : chosen.phase === 'not_configured' ? '미설정' : '미접속'}
        </span>`}
      ` : null}
      <span>${ready ? scope : '최신 상태를 확인한 뒤 점검할 수 있습니다.'}</span>
    </div>
    ${!missing && ready && html`<${CheckButton} target=${{ name: id, keeper: selected || null }}
      key=${JSON.stringify([revision, id, selected])} />`}
  </div>`
}
