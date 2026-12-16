/**
 * The form that registers one Keeper's own Slack bot or replaces its tokens:
 * the app token, the bot token, and whether the Keeper's shared channel and
 * DM rows are released in the same save.
 *
 * The typed tokens live only in this form. A save that succeeds closes it, and
 * closing it drops them; they are never shown back. A save Slack refused keeps
 * them for another try, since the server changed nothing.
 */

import { useEffect, useId, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { isValidSlackToken, slackTokenCheckMessage } from '../runtime/gate-slack-token-check'
import { MANIFEST_COPY_NOTICE_MS, SLACK_AGENT_MANIFEST_JSON } from '../runtime/slack-agent-manifest'
import { slackConnectorChanged } from './keeper-slack-bot-read'

export const SLACK_APPS_PATH = '/api/v1/gate/connector/slack/apps'

type CopyState = 'idle' | 'copied' | 'failed'

const COPY_LABEL: Readonly<Record<CopyState, string>> = {
  idle: '앱 설정 템플릿 복사',
  copied: '복사했습니다',
  failed: '복사 실패',
}

export interface KeeperSlackBotFormProps {
  readonly keeperName: string
  /** The Keeper has an app already, so a save replaces its tokens. */
  readonly replacing: boolean
  readonly onSaved: () => void
  readonly onClose: () => void
}

export function KeeperSlackBotForm({ keeperName, replacing, onSaved, onClose }: KeeperSlackBotFormProps): ReactElement {
  const idPrefix = useId()
  const [appToken, setAppToken] = useState('')
  const [botToken, setBotToken] = useState('')
  const [unbindShared, setUnbindShared] = useState(true)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [copyState, setCopyState] = useState<CopyState>('idle')
  const mountedRef = useRef(true)
  const savingRef = useRef(false)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

  const copyManifest = () => {
    void copyToClipboard(SLACK_AGENT_MANIFEST_JSON).then((copied) => {
      if (!mountedRef.current) return
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
      setCopyState(copied ? 'copied' : 'failed')
      copyTimerRef.current = setTimeout(() => {
        copyTimerRef.current = null
        if (mountedRef.current) setCopyState('idle')
      }, MANIFEST_COPY_NOTICE_MS)
    })
  }

  const save = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (savingRef.current) return
    const app = appToken.trim()
    const bot = botToken.trim()
    if (!isValidSlackToken(app, 'xapp-')) {
      setError('앱 연결 토큰은 공백·제어문자 없이 xapp- 뒤에 실제 값이 있어야 합니다.')
      return
    }
    if (!isValidSlackToken(bot, 'xoxb-')) {
      setError('봇 토큰은 공백·제어문자 없이 xoxb- 뒤에 실제 값이 있어야 합니다.')
      return
    }
    const startEpoch = currentSessionEpoch()
    savingRef.current = true
    setSaving(true)
    setError(null)
    try {
      const res = await apiMutate<unknown>('POST', SLACK_APPS_PATH, {
        keeper_name: keeperName,
        app_token: app,
        bot_token: bot,
        unbind_shared: unbindShared,
      })
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) {
        // The write outlives this form: the connector reads go stale even when it is gone.
        slackConnectorChanged()
        if (!mountedRef.current) return
        setAppToken('')
        setBotToken('')
        onSaved()
        return
      }
      if (!mountedRef.current) return
      setError(slackTokenCheckMessage(res.error.body) ?? `전용 봇 저장 실패: ${res.error.message}`)
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch)) {
        savingRef.current = false
        setSaving(false)
      }
    }
  }

  const canSave = !saving && appToken.trim() !== '' && botToken.trim() !== ''

  return html`
    <form className="kp-slack-bot-form" data-testid="keeper-slack-bot-form"
      onSubmit=${(event: SyntheticEvent) => { void save(event) }}>
      <ol className="kp-slack-bot-steps">
        <li>
          <button type="button" className="btn-ghost btn-sm" data-action="copy-manifest" onClick=${copyManifest}>
            ${COPY_LABEL[copyState]}
          </button>
          ${' '}<code>api.slack.com/apps</code> → <strong>Create New App → From a manifest</strong>에 붙여넣으세요.
        </li>
        <li>
          Socket Mode 의 앱 연결 토큰(<code>xapp-</code>)과, 워크스페이스에 설치한 뒤 받은 봇 토큰(<code>xoxb-</code>)을 아래에 넣으세요.
        </li>
      </ol>
      <label htmlFor=${`${idPrefix}-xapp`}>앱 연결 토큰 (<code>xapp-...</code>)</label>
      <input id=${`${idPrefix}-xapp`} type="password" autoComplete="off" className="kp-input mono"
        data-testid="keeper-slack-app-token" placeholder="xapp-1-..." value=${appToken} disabled=${saving}
        onChange=${(event: { currentTarget: HTMLInputElement }) => setAppToken(event.currentTarget.value)} />
      <label htmlFor=${`${idPrefix}-xoxb`}>봇 토큰 (<code>xoxb-...</code>)</label>
      <input id=${`${idPrefix}-xoxb`} type="password" autoComplete="off" className="kp-input mono"
        data-testid="keeper-slack-bot-token" placeholder="xoxb-..." value=${botToken} disabled=${saving}
        onChange=${(event: { currentTarget: HTMLInputElement }) => setBotToken(event.currentTarget.value)} />
      <label className="kp-slack-bot-check">
        <input type="checkbox" data-testid="keeper-slack-unbind-shared" checked=${unbindShared} disabled=${saving}
          onChange=${(event: { currentTarget: HTMLInputElement }) => setUnbindShared(event.currentTarget.checked)} />
        <span>${keeperName}의 공용 봇 채널·DM 연결을 같이 풀기</span>
      </label>
      <p className="kp-roster-sub kp-wrap-text">
        공용 연결이 남아 있으면 두 봇이 겹쳐 전용 봇이 켜지지 않습니다.
        토큰은 서버에만 보호 저장(0600)되며 다시 표시되지 않습니다.
      </p>
      ${error !== null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="keeper-slack-bot-form-error">
          ${error}
        </div>
      `}
      <div className="ap-acct-actions">
        <button type="submit" className="btn-primary" data-action="save" disabled=${!canSave}>
          ${saving ? '연결 중…' : replacing ? '토큰 교체' : '등록하고 바로 연결'}
        </button>
        <button type="button" className="btn-ghost" data-action="close-form" disabled=${saving} onClick=${onClose}>
          취소
        </button>
      </div>
    </form>
  `
}
