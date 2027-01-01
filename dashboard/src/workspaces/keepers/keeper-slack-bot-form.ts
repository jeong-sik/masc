/**
 * The form that registers one Keeper's own Slack bot or replaces its tokens:
 * the app token and the bot token.
 *
 * The typed tokens live only in this form. A save that succeeds closes it, and
 * closing it drops them; they are never shown back. A save Slack refused keeps
 * them for another try, since the server changed nothing.
 */

import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { isValidSlackToken, slackTokenCheckMessage } from '../runtime/gate-slack-token-check'
import {
  defaultSlackOptions, MANIFEST_COPY_NOTICE_MS, SLACK_BOT_OPTIONS, SLACK_REQUIRED_BOT_SCOPES,
  slackAgentManifestJson, type SlackBotOption,
} from '../runtime/slack-agent-manifest'
import { changeUncertain, readSlackAppChange, SLACK_APPS_PATH } from '../runtime/gate-slack-app-change'
import { slackConnectorChanged } from './keeper-slack-bot-read'
import '../../styles/features/account-surface.css'
import './keeper-config-sections.css'

type CopyState = 'idle' | 'copied' | 'failed'

const COPY_LABEL: Readonly<Record<CopyState, string>> = {
  idle: '앱 설정 템플릿 복사',
  copied: '복사했습니다',
  failed: '복사 실패',
}

// A Keeper change remounts this selector. Its choices affect only the
// clipboard, including when replacing the tokens of an existing bot.
function SlackManifestCopy({ disabled }: { disabled: boolean }): ReactElement {
  const [selection, setSelection] = useState(defaultSlackOptions)
  const [copyState, setCopyState] = useState<CopyState>('idle')
  const request = useRef(0)
  useEffect(() => () => { request.current++ }, [])
  useEffect(() => {
    if (copyState === 'idle') return
    const timer = setTimeout(() => setCopyState('idle'), MANIFEST_COPY_NOTICE_MS)
    return () => clearTimeout(timer)
  }, [copyState])

  const select = (scope: SlackBotOption, enabled: boolean) => {
    request.current++
    setCopyState('idle')
    setSelection(current => {
      const next = new Set(current)
      if (enabled) next.add(scope)
      else next.delete(scope)
      return next
    })
  }
  const copyManifest = async () => {
    const epoch = ++request.current
    setCopyState('idle')
    const copied = await copyToClipboard(slackAgentManifestJson(selection))
    if (epoch === request.current) setCopyState(copied ? 'copied' : 'failed')
  }
  return html`
    <div className="kp-slack-manifest">
      <details>
        <summary>템플릿 권한 · 필수 ${SLACK_REQUIRED_BOT_SCOPES.length}개 · 선택 ${selection.size}개</summary>
        <p>앱 확인, 에이전트 기능, 봇 DM과 직접 멘션에 필요한 권한을 포함합니다. 여기서 고른 권한은 복사할 템플릿에만 적용됩니다.</p>
        <p><code>${SLACK_REQUIRED_BOT_SCOPES.join(', ')}</code></p>
        ${SLACK_BOT_OPTIONS.map(option => html`
          <label key=${option.scope}>
            <input type="checkbox" value=${option.scope} disabled=${disabled}
              checked=${selection.has(option.scope)}
              onChange=${(event: SyntheticEvent<HTMLInputElement>) => select(option.scope, event.currentTarget.checked)} />
            <span>${option.label} · <code>${option.scope}</code>
              ${'event' in option && html` · <code>${option.event}</code>`}
            </span>
          </label>
        `)}
      </details>
      <button type="button" className="btn-ghost btn-sm" data-action="copy-manifest" disabled=${disabled}
        onClick=${() => { void copyManifest() }}>
        ${COPY_LABEL[copyState]}
      </button>
    </div>
  `
}

export interface KeeperSlackBotFormProps {
  /** Whose bot it is. Empty while no Keeper is picked, and then nothing can be saved. */
  readonly keeperName: string
  /** The last selection, now absent from the list of eligible Keepers. */
  readonly unavailableKeeper?: string
  /** No Keeper is left to pick: the form stays only to say why its save was refused. */
  readonly noKeeperLeft?: boolean
  /** Where the Keeper is picked, drawn over the fields. It cannot change while a save is on its way. */
  readonly keeperPicker?: (isSaving: boolean) => ReactElement
  /** The Keeper has an app already, so a save replaces its tokens. */
  readonly replacing: boolean
  /** A save is on its way. One that is refused can still have written the app. */
  readonly onSaveStarted?: () => void
  /** Refresh after a write, including a lost confirmation, even if the editor closed. */
  readonly onRecheck?: () => void
  readonly onSaved: () => void
  /** `null` where the form stands open and has nothing to close to. */
  readonly onClose: (() => void) | null
}

export function KeeperSlackBotForm({ keeperName, unavailableKeeper, noKeeperLeft = false, keeperPicker, replacing, onSaveStarted, onRecheck = slackConnectorChanged, onSaved, onClose }: KeeperSlackBotFormProps): ReactElement {
  const idPrefix = useId()
  const [appToken, setAppToken] = useState('')
  const [botToken, setBotToken] = useState('')
  const [saving, setSaving] = useState(false)
  const [refusal, setRefusal] = useState<string | null>(null)
  const [pressedWithoutKeeper, setPressedWithoutKeeper] = useState(false)
  const error = refusal ?? (pressedWithoutKeeper && keeperName === '' ? '봇을 붙일 Keeper를 고르세요.' : null)
  const mountedRef = useRef(true)
  const savingRef = useRef(false)
  const selection = useRef({ name: keeperName, unavailableKeeper })

  useLayoutEffect(() => {
    mountedRef.current = true
    const previous = selection.current.name
    if (previous !== keeperName || selection.current.unavailableKeeper !== unavailableKeeper) {
      // A draft typed before the first pick can still be assigned. Once
      // assigned, the tokens cannot travel to a different Keeper.
      selection.current = { name: keeperName, unavailableKeeper }
      if (previous !== '') {
        setAppToken('')
        setBotToken('')
      }
      // A failed reload can put that very Keeper on the list of bots.
      // Keep the explanation until someone picks a different Keeper.
      if (keeperName !== '' || unavailableKeeper !== previous) setRefusal(null)
      setPressedWithoutKeeper(false)
      savingRef.current = false
      setSaving(false)
    }
    return () => {
      mountedRef.current = false
    }
  }, [keeperName, unavailableKeeper])

  const save = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (savingRef.current) return
    if (keeperName === '') {
      setRefusal(null)
      setPressedWithoutKeeper(true)
      return
    }
    const app = appToken.trim()
    const bot = botToken.trim()
    if (!isValidSlackToken(app, 'xapp-')) {
      setRefusal('앱 연결 토큰은 공백·제어문자 없이 xapp- 뒤에 실제 값이 있어야 합니다.')
      return
    }
    if (!isValidSlackToken(bot, 'xoxb-')) {
      setRefusal('봇 토큰은 공백·제어문자 없이 xoxb- 뒤에 실제 값이 있어야 합니다.')
      return
    }
    const startEpoch = currentSessionEpoch()
    const owner = selection.current
    const current = () => mountedRef.current && owner === selection.current && isEpochCurrent(startEpoch)
    savingRef.current = true
    setSaving(true)
    setRefusal(null)
    onSaveStarted?.()
    try {
      const res = await apiMutate('POST', SLACK_APPS_PATH, {
        keeper_name: keeperName,
        app_token: app,
        bot_token: bot,
      }, { decode: readSlackAppChange(keeperName) })
      if (!isEpochCurrent(startEpoch)) return
      const withoutTokens = (text: string) => text.replaceAll(app, '•••').replaceAll(bot, '•••')
      if (!res.ok) {
        const reason = slackTokenCheckMessage(res.error.body)
        if (reason !== null || !changeUncertain(res.error)) {
          if (!current()) return
          const message = reason ?? `전용 봇 저장 실패: ${res.error.message}`
          setRefusal(withoutTokens(message))
          return
        }
      }
      onRecheck()
      if (!current()) return
      setAppToken('')
      setBotToken('')
      if (res.ok && res.value === 'saved') {
        onSaved()
        return
      }
      const detail = !res.ok && res.error.status === 503 ? ' ' + withoutTokens(res.error.message) : ''
      setRefusal(`${keeperName} 전용 봇 저장 결과를 확인하지 못했습니다. 다시 저장하기 전에 봇 목록과 연결 상태를 확인하세요.${detail}`)
    } finally {
      if (current()) {
        savingRef.current = false
        setSaving(false)
      }
    }
  }

  return html`
    <form className="kp-slack-bot-form" data-testid="keeper-slack-bot-form"
      onSubmit=${(event: SyntheticEvent) => { void save(event) }}>
      ${keeperPicker?.(saving)}
      <ol className="kp-slack-bot-steps">
        <li>
          <a href="https://api.slack.com/apps" target="_blank" rel="noopener noreferrer">api.slack.com/apps</a>에서 <strong>Create New App → From a manifest</strong>를 고르고 템플릿을 붙여넣으세요.${' '}
          <${SlackManifestCopy} key=${keeperName} disabled=${saving} />
        </li>
        <li>
          Socket Mode에서 <code>connections:write</code> 권한으로 앱 연결 토큰을 만들고, 워크스페이스에 설치해 봇 토큰을 받으세요.
        </li>
        <li>
          같은 앱에서 받은 두 토큰을 아래에 넣으세요.
        </li>
        ${!replacing && html`<li>연결한 뒤 그 Keeper의 설정에서 주인(일을 시킬 사람)을 등록합니다. 주인이 있어야 답합니다.</li>`}
      </ol>
      <div className="kp-secret-fields">
        <div className="ap-field">
          <label htmlFor=${`${idPrefix}-xapp`}>앱 연결 토큰 (<code>xapp-...</code>)</label>
          <input id=${`${idPrefix}-xapp`} type="password" autoComplete="off" spellCheck=${false} autoCapitalize="off" className="ap-input mono"
            data-testid="keeper-slack-app-token" placeholder="xapp-1-..." value=${appToken} disabled=${saving}
            onChange=${(event: { currentTarget: HTMLInputElement }) => { setRefusal(null); setAppToken(event.currentTarget.value) }} />
        </div>
        <div className="ap-field">
          <label htmlFor=${`${idPrefix}-xoxb`}>봇 토큰 (<code>xoxb-...</code>)</label>
          <input id=${`${idPrefix}-xoxb`} type="password" autoComplete="off" spellCheck=${false} autoCapitalize="off" className="ap-input mono"
            data-testid="keeper-slack-bot-token" placeholder="xoxb-..." value=${botToken} disabled=${saving}
            onChange=${(event: { currentTarget: HTMLInputElement }) => { setRefusal(null); setBotToken(event.currentTarget.value) }} />
        </div>
      </div>
      <p className="ap-service-note">토큰은 서버에만 저장하고 다시 보여 주지 않습니다.</p>
      ${error !== null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="keeper-slack-bot-form-error">
          ${error}
        </div>
      `}
      <div className="ap-acct-actions">
        <button type="submit" className="btn-primary" data-action="save" disabled=${saving || noKeeperLeft}>
          ${saving ? '저장 중…' : replacing ? '토큰 교체' : '봇 저장'}
        </button>
        ${onClose !== null && html`
          <button type="button" className="btn-ghost" data-action="close-form" disabled=${saving} onClick=${onClose}>
            취소
          </button>
        `}
      </div>
    </form>
  `
}
