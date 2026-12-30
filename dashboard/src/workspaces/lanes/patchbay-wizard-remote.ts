/** Registers the new address with GitHub or Linear, from the last step of the trigger wizard. */

import { useCallback, useEffect, useState, type SyntheticEvent } from 'react'
import { CheckCircle2, Zap } from 'lucide-react'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { useLatestRead, type OneWrite } from '../../lib/use-request'
import { pushShellToast } from '../../shell/shell-state'
import type { WebhookProtocol } from '../runtime/addon-inputs'
import {
  fetchRemoteWebhookTargets,
  registerRemoteWebhook,
  type RemoteWebhookCredentialOption,
  type RemoteWebhookProvider,
  type RemoteWebhookRegistrationReceipt,
  type RemoteWebhookTargets,
} from '../runtime/addon-webhooks'
import type { WebhookTunnel } from './patchbay-webhook-tunnel'
import type { WizardCompletion } from './patchbay-wizard-connect'
import { ToggleChip } from './patchbay-wizard-parts'

/** The writes of the last step that change one binding, so only one may run. */
export type BindingWrite = 'register' | 'replace_key' | 'retry_key' | 'check_key'

const PROVIDER_NAMES: Readonly<Record<RemoteWebhookProvider, string>> = { github: 'GitHub', linear: 'Linear' }

function providerOf(protocol: WebhookProtocol): RemoteWebhookProvider | null {
  switch (protocol) {
    case 'github_v1': return 'github'
    case 'linear_v1': return 'linear'
    default: return null
  }
}

function credentialKey(credential: RemoteWebhookCredentialOption): string {
  return credential.kind === 'keeper' ? `keeper:${credential.keeper}` : credential.kind
}

/** What the operator picked in the registration form. */
interface RemoteChoice {
  readonly credential: string
  readonly repo: string
  readonly allPublicTeams: boolean
  readonly teamId: string
  readonly events: readonly string[]
}

const NOTHING_CHOSEN: RemoteChoice = { credential: '', repo: '', allPublicTeams: true, teamId: '', events: [] }

/** Keeps what the new targets still offer and fills in the rest. */
function chooseFrom(targets: RemoteWebhookTargets, held: RemoteChoice): RemoteChoice {
  const keys = targets.credentials.map(credentialKey)
  const events = held.events.filter((event) => targets.availableEvents.includes(event))
  return {
    ...held,
    credential: keys.includes(held.credential) ? held.credential : keys[0] ?? '',
    repo: targets.provider === 'github' && held.repo.trim() === '' ? targets.repositories[0]?.slug ?? '' : held.repo,
    teamId: targets.teams.some((team) => team.id === held.teamId) ? held.teamId : '',
    events: events.length > 0 ? events : targets.defaultEvents,
  }
}

type Receipt = RemoteWebhookRegistrationReceipt & { readonly requestKey: string }

export interface RemoteWebhook {
  /** `null` when nothing can be registered from here. */
  readonly provider: RemoteWebhookProvider | null
  readonly targets: RemoteWebhookTargets | null
  readonly loading: boolean
  readonly loadError: string | null
  readonly reload: () => void
  readonly choice: RemoteChoice
  readonly choose: (patch: Partial<RemoteChoice>) => void
  readonly chooseCredential: (key: string) => void
  readonly origin: string | null
  readonly receipt: Receipt | null
  /** The receipt is for what is chosen now. */
  readonly same: boolean
  /** The address registered then is not the address of this server now. */
  readonly moved: boolean
  readonly error: string | null
  readonly registering: boolean
  /** Everything is chosen, the address is public and no other write holds the binding. */
  readonly canRegister: boolean
  readonly register: () => void
  /** Drops the receipt: the service holds a key this server no longer has. */
  readonly forget: () => void
}

export function useRemoteWebhook(input: {
  readonly completion: WizardCompletion
  readonly tunnel: WebhookTunnel
  readonly writes: OneWrite<BindingWrite>
  readonly onReplaced: () => void
  readonly onRefresh: () => void
  /** The service took the key of this server, so no key is left to bring back from it. */
  readonly onKeyShared: () => void
}): RemoteWebhook {
  const { completion, tunnel, writes } = input
  const { protocol, direction, registration } = completion
  const receives = direction === 'inbound' && completion.choice.source === 'webhook' && registration.kind === 'registered'
  const [targets, setTargets] = useState<RemoteWebhookTargets | null>(null)
  const [unsupported, setUnsupported] = useState(false)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [choice, setChoice] = useState(NOTHING_CHOSEN)
  const [error, setError] = useState<string | null>(null)
  const [receipt, setReceipt] = useState<Receipt | null>(null)
  const { loading, run: read } = useLatestRead()
  const provider = receives && !unsupported ? providerOf(protocol) : null

  /** Linear's teams belong to the workspace of the Keeper that signed in, so they are read for one. */
  const load = useCallback((keeper: string | null) => read(async (signal, wanted) => {
    setLoadError(null)
    if (keeper !== null) {
      setTargets((held) => held && { ...held, teams: [], teamsError: null })
      setChoice((held) => ({ ...held, teamId: '' }))
    }
    const result = await fetchRemoteWebhookTargets(protocol, { keeper, signal })
    if (!wanted()) return
    if (!result.ok) {
      if (result.error.status === 404) setUnsupported(true)
      else setLoadError(result.error.message)
      return
    }
    setTargets(result.value)
    setChoice((held) => chooseFrom(result.value, held))
  }), [protocol, read])

  useEffect(() => {
    if (provider !== null) void load(null)
  }, [provider, load])

  const credential = targets?.credentials.find((c) => credentialKey(c) === choice.credential) ?? null
  /** Who registers. Linear takes a Keeper that signed in there, GitHub also the server's own token. */
  const registrant = credential !== null && provider === 'github'
    ? { provider, credential }
    : credential?.kind === 'keeper' && provider === 'linear' ? { provider, credentialKeeper: credential.keeper } : null
  const origin = tunnel.status !== null ? tunnel.status.effectivePublicOrigin : targets?.publicOrigin ?? null
  const requestKey = JSON.stringify([
    origin,
    targets?.provider === 'github' ? choice.repo.trim().toLowerCase() : choice.credential,
    choice.allPublicTeams ? null : choice.teamId,
    [...choice.events].sort(),
  ])
  const same = receipt?.requestKey === requestKey
  const targetChosen = provider === 'github'
    ? /^[^/\s]+\/[^/\s]+$/.test(choice.repo.trim())
    : choice.allPublicTeams || targets?.teams.some((team) => team.id === choice.teamId) === true
  const canRegister = targets?.supported === true && origin !== null && registrant !== null && targetChosen
    && !same && !loading && loadError === null && writes.running === null && !tunnel.changing

  const choose = (patch: Partial<RemoteChoice>) => {
    setError(null)
    setChoice((held) => ({ ...held, ...patch }))
  }

  const register = () => {
    if (targets === null || registrant === null || !canRegister || tunnel.changeInFlight()
      || !isEpochCurrent(completion.createdEpoch)) return
    const binding = {
      installationId: completion.installationId,
      bindingId: completion.bindingId,
      expectedSourceRevision: completion.sourceRevision,
    }
    const events = choice.events.length > 0 ? choice.events : targets.defaultEvents
    void writes.run('register', async (wanted) => {
      setError(null)
      const result = await registerRemoteWebhook(registrant.provider === 'github'
        ? {
            ...registrant,
            ...binding,
            repoSlug: choice.repo.trim(),
            events,
          }
        : {
            ...registrant,
            ...binding,
            ...(choice.allPublicTeams
              ? { allPublicTeams: true as const }
              : { allPublicTeams: false as const, teamId: choice.teamId }),
            resourceTypes: events,
            label: `MASC (${completion.installationId}/${completion.bindingId})`,
          })
      if (!wanted()) return
      if (!result.ok) {
        const { kind, code, message, status } = result.error
        if (kind === 'aborted' || kind === 'epoch_stale') return
        if (code === 'declaration_changed') return input.onReplaced()
        setError(message)
        if (status === 409 || kind === 'conflict_cas') input.onRefresh()
        return
      }
      const { targetLabel, remoteId, active } = result.value
      setReceipt({ ...result.value, requestKey })
      // Linear installs the provisioned key during automatic registration.
      if (result.value.provider === 'linear') input.onKeyShared()
      if (active) pushShellToast(`${targetLabel}에 Webhook #${remoteId} 등록 완료`, 'success')
      else pushShellToast(`${targetLabel}의 Webhook #${remoteId}이 비활성 상태입니다.`, 'warning')
    })
  }

  return {
    provider,
    targets,
    loading,
    loadError,
    reload: () => void load(registrant?.provider === 'linear' ? registrant.credentialKeeper : null),
    choice,
    choose,
    chooseCredential: (key) => {
      choose({ credential: key })
      const next = targets?.credentials.find((c) => credentialKey(c) === key)
      if (provider === 'linear' && next?.kind === 'keeper') void load(next.keeper)
    },
    origin,
    receipt,
    same,
    moved: receipt !== null && !receipt.endpointUrl.startsWith(`${origin}/`),
    error,
    registering: writes.running === 'register',
    canRegister,
    register,
    forget: () => {
      setReceipt(null)
      setError(null)
    },
  }
}

/** What to do after the trigger is made, for a trigger registered from here. `null` when it was not. */
export function registeredNextStep(remote: RemoteWebhook): string | null {
  if (remote.receipt === null) return null
  if (!remote.same || remote.moved) return '이전 등록과 현재 선택이 다릅니다. 대상과 이벤트를 확인한 뒤 기존 등록을 관리하세요.'
  return remote.receipt.active
    ? '등록한 이벤트를 한 번 발생시키고 수신 기록과 연결된 대상의 기록을 확인하세요.'
    : '서비스에서 기존 웹훅을 활성화한 뒤 이벤트를 보내고 수신 기록을 확인하세요.'
}

export function RemoteWebhookPanel(props: { readonly remote: RemoteWebhook }) {
  const { remote } = props
  const { provider, targets, loading, loadError } = remote
  if (provider === null || (targets === null && !loading && loadError === null)) return null
  const name = PROVIDER_NAMES[provider]
  return html`
    <div className="pb-wiz-box pb-wiz-remote-box" data-testid="pb-wiz-remote-register">
      <div className="pb-wiz-box-head">
        <span className="pb-wiz-label">${name}에 1클릭 자동 등록 (URL·서명 키 서버 직접 등록)</span>
        ${loading && html`<span className="pb-wiz-hint">대상 불러오는 중...</span>`}
      </div>
      ${loadError !== null && html`
        <div className="ap-error">
          <span role="alert">${loadError}</span>
          <button type="button" className="pb-btn pb-btn--sm" data-testid="pb-wiz-remote-retry" onClick=${remote.reload}>
            대상 다시 불러오기
          </button>
        </div>
      `}
      ${remote.receipt !== null && html`<${RegistrationReceipt} remote=${remote} receipt=${remote.receipt} name=${name} />`}
      ${targets?.supported && html`
        ${remote.origin === null && html`
          <div className="pb-wiz-tunnel-note" data-testid="pb-wiz-remote-needs-https">
            <span>먼저 위의 <strong>공개 HTTPS 터널 열기</strong> 버튼을 눌러 공개 주소를 연결하면 ${name}에 바로 등록할 수 있습니다.</span>
          </div>
        `}
        ${targets.credentialsError !== null && html`
          <div className="pb-wiz-hint">읽지 못한 ${name} 인증이 있습니다. ${targets.credentialsError}</div>
        `}
        ${targets.credentials.length === 0
          ? targets.credentialsError === null && html`
              <div className="pb-wiz-hint" data-testid="pb-wiz-remote-no-creds">
                ${provider === 'github'
                  ? '사용할 GitHub 인증이 없습니다. runtime.toml [repositories] github_token_file을 설정하거나 Keeper Identity에서 GitHub 로그인을 연결하세요.'
                  : '사용할 Linear OAuth 인증이 없습니다. Keeper Identity에서 먼저 Linear를 연결하세요.'}
              </div>
            `
          : html`<${RegistrationForm} remote=${remote} provider=${provider} targets=${targets} />`}
      `}
    </div>
  `
}

function RegistrationReceipt(props: { readonly remote: RemoteWebhook; readonly receipt: Receipt; readonly name: string }) {
  const { remote, receipt, name } = props
  const works = remote.same && receipt.active && !remote.moved
  const standing = !receipt.active
    ? '비활성 상태입니다. 외부 서비스에서 활성화하세요.'
    : remote.moved
      ? '등록된 주소와 현재 수신 주소가 다릅니다.'
      : remote.same ? '등록 완료' : '현재 선택과 다릅니다.'
  return html`
    <div className="pb-wiz-status-banner" data-tone=${works ? 'ok' : 'warn'} role="status" data-testid="pb-wiz-remote-receipt">
      <span>
        ${works && html`<${CheckCircle2} size=${13} aria-hidden="true" />`}
        ${!remote.same && '이전 등록 · '}${receipt.targetLabel} · Webhook <code className="mono">#${receipt.remoteId}</code> ${standing}
      </span>
      ${receipt.manageUrl !== null && html`
        <a className="pb-btn pb-btn--sm pb-btn--quiet" href=${receipt.manageUrl} target="_blank" rel="noopener noreferrer">${name} 설정에서 보기 ↗</a>
      `}
    </div>
  `
}

function RegistrationForm(props: {
  readonly remote: RemoteWebhook
  readonly provider: RemoteWebhookProvider
  readonly targets: RemoteWebhookTargets
}) {
  const { remote, provider, targets } = props
  const { choice, choose, registering } = remote
  const name = PROVIDER_NAMES[provider]
  const toggleEvent = (event: string) => {
    if (!choice.events.includes(event)) choose({ events: [...choice.events, event] })
    // A webhook with no event says nothing, so the last one stays.
    else if (choice.events.length > 1) choose({ events: choice.events.filter((e) => e !== event) })
  }
  return html`
    <form
      className="pb-wiz-remote-form"
      onSubmit=${(e: SyntheticEvent) => {
        e.preventDefault()
        remote.register()
      }}
    >
      <div className="pb-wiz-remote-grid">
        ${provider === 'github'
          ? html`<${RepositoryField} remote=${remote} targets=${targets} />`
          : html`<${TeamField} remote=${remote} targets=${targets} />`}
        <label className="pb-wiz-field">
          <span className="pb-wiz-label">사용할 인증</span>
          <select
            className="pb-wiz-input"
            data-testid="pb-wiz-remote-credential"
            value=${choice.credential}
            disabled=${registering}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) => remote.chooseCredential(e.currentTarget.value)}
          >
            ${targets.credentials.map((c) => html`
              <option key=${credentialKey(c)} value=${credentialKey(c)}>${c.label}</option>
            `)}
          </select>
        </label>
      </div>
      <div className="pb-wiz-field">
        <span className="pb-wiz-label">${provider === 'github' ? '수신할 이벤트' : '수신할 리소스'}</span>
        <div className="pb-wiz-remote-events">
          ${targets.availableEvents.map((event) => html`
            <${ToggleChip}
              key=${event}
              className="pb-wiz-chip"
              active=${choice.events.includes(event)}
              disabled=${registering}
              onPick=${() => toggleEvent(event)}
            >${event}<//>
          `)}
        </div>
      </div>
      <div className="pb-wiz-tunnel-head">
        <span className="pb-wiz-tunnel-scope">
          호스트에 저장된 서명 키를 서버에서 ${name} API로 직접 HTTPS 전송합니다 (브라우저를 거치지 않음).
        </span>
        <button
          type="submit"
          className="pb-btn pb-btn--sm pb-btn--primary"
          data-testid="pb-wiz-remote-submit"
          disabled=${!remote.canRegister}
        >
          <${Zap} size=${13} aria-hidden="true" />
          ${remote.same ? '이미 등록됨' : registering ? `${name}에 등록 중...` : `${name}에 바로 등록`}
        </button>
      </div>
      ${remote.error !== null && html`
        <div className="ap-error" role="alert" data-testid="pb-wiz-remote-error">${remote.error}</div>
      `}
    </form>
  `
}

interface TargetFieldProps {
  readonly remote: RemoteWebhook
  readonly targets: RemoteWebhookTargets
}

function RepositoryField(props: TargetFieldProps) {
  const { choice, choose, registering } = props.remote
  const { repositories } = props.targets
  return html`
    <div className="pb-wiz-field">
      <span className="pb-wiz-label">대상 GitHub 저장소 (owner/repo)</span>
      ${repositories.length > 0 && html`
        <select
          className="pb-wiz-input"
          aria-label="등록된 GitHub 저장소 선택"
          data-testid="pb-wiz-remote-repo-select"
          value=${repositories.some((r) => r.slug === choice.repo) ? choice.repo : ''}
          disabled=${registering}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
            const picked = e.currentTarget.value
            if (picked !== '') choose({ repo: picked })
          }}
        >
          <option value="">직접 입력...</option>
          ${repositories.map((r) => html`<option key=${r.slug} value=${r.slug}>${r.slug}</option>`)}
        </select>
      `}
      <input
        type="text"
        className="pb-wiz-input mono"
        aria-label="대상 GitHub 저장소 (owner/repo)"
        data-testid="pb-wiz-remote-repo"
        value=${choice.repo}
        placeholder="owner/repo"
        spellCheck=${false}
        autoCapitalize="off"
        autoComplete="off"
        disabled=${registering}
        onInput=${(e: SyntheticEvent<HTMLInputElement>) => choose({ repo: e.currentTarget.value })}
      />
    </div>
  `
}

function TeamField(props: TargetFieldProps) {
  const { choice, choose, registering } = props.remote
  const { teams, teamsError } = props.targets
  return html`
    <div className="pb-wiz-field">
      <span className="pb-wiz-label">Linear 구독 범위</span>
      <div className="pb-wiz-tunnel-row">
        <${ToggleChip}
          className="pb-wiz-chip"
          active=${choice.allPublicTeams}
          disabled=${registering}
          onPick=${() => choose({ allPublicTeams: true })}
        >모든 공개 팀<//>
        <${ToggleChip}
          className="pb-wiz-chip"
          active=${!choice.allPublicTeams}
          disabled=${registering || teams.length === 0}
          onPick=${() => choose({ allPublicTeams: false, teamId: choice.teamId || (teams[0]?.id ?? '') })}
        >특정 팀 선택<//>
      </div>
      ${choice.allPublicTeams && html`
        <span className="pb-wiz-hint">이 작업 공간의 모든 공개 팀에서 선택한 이벤트를 받습니다.</span>
      `}
      ${!choice.allPublicTeams && teams.length > 0 && html`
        <select
          className="pb-wiz-input"
          aria-label="대상 팀 선택"
          data-testid="pb-wiz-remote-team-select"
          value=${choice.teamId}
          disabled=${registering}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) => choose({ teamId: e.currentTarget.value })}
        >
          ${choice.teamId === '' && html`<option disabled value="">팀 선택</option>`}
          ${teams.map((t) => html`<option key=${t.id} value=${t.id}>${t.key} · ${t.name}</option>`)}
        </select>
      `}
      ${teamsError !== null && html`
        <span className="pb-wiz-hint">팀 목록 조회 생략됨(${teamsError}) — "모든 공개 팀"으로 등록할 수 있습니다.</span>
      `}
    </div>
  `
}
