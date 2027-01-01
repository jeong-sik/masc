import { useEffect, useRef, useState } from 'react'
import type { SlackAppsStatus } from '../../api/schemas/gate-connectors'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiGet, apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { pushShellToast } from '../../shell/shell-state'
import { changeUncertain, readSlackAppChange, SLACK_APPS_PATH } from '../runtime/gate-slack-app-change'

type Orphan = { keeper_name: string; file_name: string }
type Check =
  | { kind: 'idle' | 'checking' }
  | { kind: 'error'; message: string }
  | { kind: 'ready'; apps: Orphan[]; target?: Orphan }
  | { kind: 'deleting'; target: Orphan }

// stray_files includes unrelated directory entries. Only the server can
// identify an app and supply the Keeper name for the orphan-only DELETE.
function decodeOrphans(raw: unknown, status: number): Orphan[] {
  if (status !== 200 || !isRecord(raw) || raw.ok === false || !Array.isArray(raw.orphan_apps)) throw new Error('Missing orphan_apps')
  const names = new Set<string>()
  return raw.orphan_apps.map((app: unknown) => {
    if (!isRecord(app) || typeof app.keeper_name !== 'string' || !app.keeper_name.trim()
      || app.file_name !== app.keeper_name + '.toml' || names.has(app.keeper_name)) {
      throw new Error('Invalid orphan app')
    }
    names.add(app.keeper_name)
    return { keeper_name: app.keeper_name, file_name: app.file_name }
  })
}

// Mounted only for an admin, for one session and one connector read.
export function SlackOrphanCleanup({ status, onMutated }: {
  status: SlackAppsStatus; onMutated: () => void
}) {
  const [check, setCheck] = useState<Check>({ kind: 'idle' })
  const flight = useRef<AbortController | null>(null)
  useEffect(() => () => {
    flight.current?.abort()
    flight.current = null
  }, [])

  const run = async (target?: Orphan) => {
    if (flight.current) return
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    flight.current = controller
    const active = () => flight.current === controller && isEpochCurrent(epoch)
    try {
      if (!target) {
        setCheck({ kind: 'checking' })
        const res = await apiGet(SLACK_APPS_PATH, {
          signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, cache: 'no-store', decode: decodeOrphans,
        })
        if (!active()) return
        if (!res.ok) {
          setCheck({ kind: 'error', message: '삭제 가능한 앱 설정을 확인하지 못했습니다. 다시 확인해 주세요.' })
          return
        }
        const files = new Set(status.stray_files)
        const registered = new Set(status.apps.map(app => app.keeper_name))
        const apps = res.value.filter(app => files.has(app.file_name) && !registered.has(app.keeper_name))
        setCheck({ kind: 'ready', apps })
        return
      }
      setCheck({ kind: 'deleting', target })
      const res = await apiMutate('DELETE', SLACK_APPS_PATH, {
        keeper_name: target.keeper_name, orphan_only: true,
      }, { timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: readSlackAppChange(target.keeper_name) })
      if (!isEpochCurrent(epoch)) return
      if (res.ok || changeUncertain(res.error)) onMutated()
      if (!active()) return
      if (res.ok && res.value === 'orphan_removed') {
        setCheck({ kind: 'idle' })
        pushShellToast(target.file_name + ' 파일을 삭제했습니다.', 'success')
      } else {
        const reason = !res.ok && (res.error.status === 409 || res.error.status === 404)
          ? '파일이나 Keeper 등록 상태가 바뀌었습니다. 다시 확인해 주세요.'
          : '삭제를 확인하지 못했습니다. 다시 확인해 주세요.'
        const message = target.file_name + ' · ' + reason
        setCheck({ kind: 'error', message })
        // The refreshed list can replace this editor, including its alert.
        if (res.ok || changeUncertain(res.error)) pushShellToast(message, 'error')
      }
    } finally {
      if (flight.current === controller) flight.current = null
    }
  }

  const target = check.kind === 'ready' || check.kind === 'deleting' ? check.target : undefined
  const deleting = check.kind === 'deleting'
  return html`<div>
    ${!deleting && html`<div className="conn-row-actions">
      <button type="button" className="btn-ghost btn-sm" disabled=${check.kind === 'checking'}
        onClick=${() => void run()}>${check.kind === 'checking' ? '확인 중…' : '삭제 가능한 앱 설정 확인'}</button>
      ${check.kind === 'ready' && check.apps.map(app => html`
        <button type="button" key=${app.file_name} className="btn-ghost btn-sm" aria-expanded=${app === target}
          onClick=${() => setCheck({ ...check, target: app })}><span><bdi>${app.file_name}</bdi> 삭제</span></button>`)}
    </div>`}
    ${target && html`<div className="conn-confirm-bar" role="region" aria-label=${target.file_name + ' 삭제 확인'}>
      <span className="conn-confirm-text">
        <bdi className="mono">${target.file_name}</bdi> 파일과 그 안의 앱 연결 토큰, 봇 토큰을 이 서버에서 삭제합니다.
        복구하려면 두 토큰을 다시 등록해야 합니다. Slack 워크스페이스의 앱과 토큰은 그대로 남습니다.
      </span>
      <div className="conn-row-actions">
        <button type="button" className="btn-danger btn-sm" disabled=${deleting}
          onClick=${() => void run(target)}>${deleting ? '삭제 중…' : '삭제 확인'}</button>
        ${check.kind === 'ready' && html`<button type="button" className="btn-ghost btn-sm"
          onClick=${() => setCheck({ kind: 'ready', apps: check.apps })}>취소</button>`}
      </div>
    </div>`}
    ${check.kind === 'ready' && !check.apps.length && html`
      <p className="conn-muted" role="status">목록에 삭제 가능한 앱 설정이 없습니다.</p>`}
    ${check.kind === 'error' && html`<div className="ap-error" role="alert">${check.message}</div>`}
  </div>`
}
