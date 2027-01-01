/**
 * 계정 → 내 모델 계정: the subscriptions and API keys a signed-in
 * member connects for their own Keeper turns.
 *
 * - Reads Query.providerAccounts (the person's accounts) and
 *   Query.personIntegrations (what each provider takes: a login, a key).
 * - A key goes to POST /api/v1/setup/accounts/key { integration_id, key }; a
 *   login streams /api/v1/setup/accounts/login*. A completed login is checked
 *   against a model at once when the provider names one.
 * - POST /api/v1/setup/accounts/verify ({@link CheckRequest}) checks an account;
 *   DELETE /api/v1/setup/accounts/key/<ref> removes a key.
 *
 * The accounts every Keeper shares are an Admin's, on the Models screen.
 */

import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { matchesEveryWord } from '../../lib/match-words'
import { useCallback, useEffect, useMemo, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import {
  apiMutate,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  refreshSessionCsrf,
  sessionEpoch,
} from '../../core'
import { ROUTE } from '../../routes/paths'
import { ReadAgain } from '../../components/common/read-state'
import { useLateRead } from '../../core/late-read'
import { pushShellToast } from '../../shell/shell-state'
import { checkDeadlineMs, checkPath, readChecked, type CheckChoice, type Checked, type CheckRequest } from './account-check'
import { checkOffer, firstCheck, noModelsWords } from './account-check-offer'
import { addPath, keyAddRefusalNeedsRefresh, readKeyAddAnswer, type Sent } from './account-key-add'
import { personConnectRows, PersonConnectList } from './person-connect'
import { askedName } from '../provider-credentials/account-facts'
import { LoginPanel } from '../provider-credentials/login-panel'
import { useProviderLogin } from '../provider-credentials/login-flow'
import { PersonalKeyForm } from './personal-key-form'
import './account-ux.css'
import {
  AccountFilterBar,
  useAccountListNav,
  useAccountSlashSearchFocus,
} from './account-keyboard'
import { loadProviderAccounts, useProviderAccountsRead } from './provider-accounts-read'
import {
  accountName,
  accountNumbersOf,
  accountPhrase,
  providerAccountRefOf,
  providerAccountSearchFields,
  ProviderAccountList,
} from './provider-account-list'

interface KeyForm {
  readonly providerId: string
  readonly secret: string
  readonly failure: string | null
}

export interface ProviderAccountsTabProps {
  readonly onNavigate?: (path: string) => void
}

export function ProviderAccountsTab(props: ProviderAccountsTabProps = {}): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const { accountsObs, integrationsObs, accounts, integrations } = useProviderAccountsRead()
  const accountsLate = useLateRead(accountsObs)
  const integrationsLate = useLateRead(integrationsObs)
  const [keyForm, setKeyForm] = useState<KeyForm | null>(null)
  const [busyRefs, setBusyRefs] = useState<ReadonlySet<string>>(() => new Set())
  const busyRefsRef = useRef<Set<string>>(new Set())
  const latestNotice = useRef(0)
  /* Apart from `busyRefs`: a check or a removal can end while a key is still being saved. */
  const [savingKey, setSavingKey] = useState(false)
  const savingKeyRef = useRef(false)
  const [banner, displayBanner] = useState<string | null>(null)
  // A new login or a different action can take the shared notice away
  // from a manual check, which has no login signal of its own.
  const setBanner = useCallback((message: string | null) => {
    latestNotice.current += 1
    displayBanner(message)
  }, [])
  const [query, setQuery] = useState('')
  const mountedRef = useRef(true)
  const sectionRef = useRef<HTMLElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setKeyForm(null)
    setBanner(null)
    busyRefsRef.current.clear()
    setBusyRefs(new Set())
    savingKeyRef.current = false
    setSavingKey(false)
  }, [epoch, session.kind, setBanner])

  const beginBusyRef = (ref: string): boolean => {
    if (busyRefsRef.current.has(ref)) return false
    busyRefsRef.current.add(ref)
    setBusyRefs((prev) => new Set(prev).add(ref))
    return true
  }

  const endBusyRef = (ref: string, startEpoch: number): void => {
    if (!isEpochCurrent(startEpoch)) return
    busyRefsRef.current.delete(ref)
    if (mountedRef.current) {
      setBusyRefs((prev) => {
        if (!prev.has(ref)) return prev
        const next = new Set(prev)
        next.delete(ref)
        return next
      })
    }
  }

  const connectRows = useMemo(() => {
    const connected = new Set<string>()
    for (const acc of accounts) {
      const pid = acc.integration_id ?? acc.provider
      if (pid) connected.add(pid)
    }
    return personConnectRows(integrations, connected)
  }, [integrations, accounts])
  /* The list can fail to load, or stop taking the service, while its form is open. */
  const orphanedFailure = keyForm === null || connectRows.some((row) => row.integrationId === keyForm.providerId && row.refusal === null)
    ? null
    : keyForm.failure
  const numbers = useMemo(() => accountNumbersOf(accounts), [accounts])
  const phraseOf = (integrationId: string, ref: string) =>
    accountPhrase(accountName(integrationId, integrations), numbers.get(ref))

  const offerOf = (integrationId: string) => checkOffer(integrationId, integrationsObs.kind === 'value' ? integrations : null)

  const verify = async (
    providerId: string, providerAccountId: string | undefined, choice: CheckChoice, loginOwner?: AbortSignal,
  ) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const acctId = (providerAccountId ?? '').trim()
    const account = phraseOf(providerId, acctId)
    if (!acctId) {
      setBanner(resolveCopy({ ko: `${account}을 찾지 못해 검증하지 않았습니다.`, en: `${account} was not found, so it was not checked.` }))
      return
    }
    if (!beginBusyRef(acctId)) return
    const startEpoch = currentSessionEpoch()
    setBanner(null)
    const notice = latestNotice.current
    const model = askedName(choice)
    const request: CheckRequest = { provider_account_id: acctId, ...choice }
    try {
      const res = await apiMutate<Checked>(
        'POST',
        checkPath,
        request,
        {
          timeoutMs: checkDeadlineMs,
          decode: (raw) => {
            const checked = readChecked(raw, request)
            if (checked === null) throw new Error(resolveCopy({ ko: '서버의 검증 결과를 읽지 못했습니다.', en: 'The result of the check could not be read.' }))
            return checked
          },
        },
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (latestNotice.current !== notice || loginOwner?.aborted) {
        // The account still needs a fresh observation. The banner and
        // completion notification belong to the current check or login.
        void loadProviderAccounts('manual')
        return
      }
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        const msg = resolveCopy({ ko: `${account}을 ${model} 모델로 검증하지 못했습니다: ${res.error.message}`, en: `${account} could not be checked with ${model}: ${res.error.message}` })
        setBanner(msg)
        pushShellToast(msg, 'error')
        if (res.error.kind === 'decode' || res.error.kind === 'timeout' || res.error.kind === 'network') {
          void loadProviderAccounts('manual')
        }
        return
      }
      const checked = res.value
      if (checked.kind === 'failed') {
        const reason = checked.reason?.trim() ?? ''
        const detail = reason.length > 0
          ? reason
          : checked.failure === 'unrecognised'
            ? resolveCopy({ ko: '모델이 검증을 통과하지 못했습니다.', en: 'The model did not pass the check.' })
            : resolveCopy({ ko: `검증 실패 코드: ${checked.failure}`, en: `The check failed: ${checked.failure}` })
        const msg = resolveCopy({ ko: `${account}이 ${model} 모델 검증을 통과하지 못했습니다: ${detail}`, en: `${account} did not pass the check with ${model}: ${detail}` })
        setBanner(msg)
        pushShellToast(msg, 'error')
        void loadProviderAccounts('manual')
        return
      }
      setBanner(null)
      const identity = checked.selectedModel === checked.observedModel
        ? checked.observedModel
        : `${checked.selectedModel} → ${checked.observedModel}`
      pushShellToast(resolveCopy({ ko: `${account}에서 ${identity} 모델이 답하고 도구를 쓰는 것을 확인했습니다.`, en: `${identity} answers and uses tools on ${account}.` }), 'success')
      void loadProviderAccounts('manual')
    } finally {
      endBusyRef(acctId, startEpoch)
    }
  }

  const login = useProviderLogin({
    allowed: canAccessMemberWorkspace,
    onFailure: setBanner,
    onClearFailure: () => setBanner(null),
    onComplete: (integrationId, accountRef, owner) => {
      void loadProviderAccounts('manual')
      const offer = offerOf(integrationId)
      if (accountRef && offer.kind === 'models') void verify(integrationId, accountRef, firstCheck(offer.models), owner)
    },
  })

  const verifyLogin = (integrationId: string, accountRef: string) => {
    const offer = offerOf(integrationId)
    switch (offer.kind) {
      case 'models':
        void verify(integrationId, accountRef, firstCheck(offer.models))
        return
      case 'none': {
        const account = phraseOf(integrationId, accountRef)
        const why = noModelsWords(offer.why)
        setBanner(resolveCopy({ ko: `${account}을 검증하지 않았습니다. ${why}`, en: `${account} was not checked. ${why}` }))
      }
    }
  }

  const saveKey = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (savingKeyRef.current || !keyForm || !keyForm.providerId.trim() || !keyForm.secret.trim()) return
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const providerId = keyForm.providerId.trim()
    savingKeyRef.current = true
    setSavingKey(true)
    setKeyForm((form) => form && { ...form, failure: null })
    try {
      const result = await apiMutate<Sent>('POST', addPath, {
        integration_id: providerId,
        key: keyForm.secret.trim(),
      }, { decode: (raw, status) => readKeyAddAnswer(status, raw) })
      if (!isEpochCurrent(startEpoch)) return
      const sent: Sent = result.ok
        ? result.value
        : result.error.status === null
          ? { kind: 'unreachable' }
          : readKeyAddAnswer(result.error.status, result.error.body)
      if (sent.kind === 'signed_out') {
        if (mountedRef.current) {
          setKeyForm(null)
          setBanner(resolveCopy({ ko: '세션이 만료되었습니다. 다시 로그인한 뒤 키를 등록하세요.', en: 'Your session has ended. Sign in again, then add the key.' }))
        }
        void refreshSessionCsrf()
        return
      }
      const uncertain = sent.kind === 'unreachable' || sent.kind === 'unreadable' || sent.kind === 'server_failed'
      const refresh = sent.kind === 'stored' || uncertain
        || (sent.kind === 'refused' && keyAddRefusalNeedsRefresh(sent.code))
      if (!mountedRef.current) {
        if (refresh) void loadProviderAccounts('manual')
        return
      }
      if (sent.kind === 'stored') {
        setKeyForm(null)
        pushShellToast(resolveCopy({ ko: `${accountName(providerId, integrations)} API 키를 저장했습니다.`, en: `The API key of ${accountName(providerId, integrations)} is saved.` }), 'success')
      } else if (uncertain) {
        setKeyForm((form) => form && { ...form, secret: '', failure: resolveCopy({ ko: 'API 키가 저장됐는지 확인하지 못했습니다. 다시 저장하기 전에 계정 목록을 확인하세요.', en: 'It is not known whether the API key was saved. See the list of accounts before you save it again.' }) })
      } else {
        const { reason, accountId } = sent
        const detail = reason ?? (result.ok ? resolveCopy({ ko: '서버의 답을 읽지 못했습니다.', en: 'The answer of the server could not be read.' }) : result.error.message)
        const failure = resolveCopy({ ko: `키를 저장하지 못했습니다: ${detail}${accountId ? ` (계정 ${accountId})` : ''}`, en: `The key was not saved: ${detail}${accountId ? ` (account ${accountId})` : ''}` })
        if (sent.code === 'unknown_integration' || sent.code === 'integration_takes_no_key') {
          // The page offered what the server does not take: the form goes with the offer.
          setKeyForm(null)
          setBanner(failure)
        } else setKeyForm((form) => form && { ...form, failure })
      }
      if (refresh) void loadProviderAccounts('manual')
    } finally {
      if (isEpochCurrent(startEpoch)) {
        savingKeyRef.current = false
        if (mountedRef.current) setSavingKey(false)
      }
    }
  }

  const removeKey = async (id: string, integrationId: string) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    if (!beginBusyRef(id)) return
    const account = phraseOf(integrationId, id)
    const startEpoch = currentSessionEpoch()
    setBanner(null)
    try {
      const res = await apiMutate<boolean>('DELETE', `${addPath}/${encodeURIComponent(id)}`, undefined, {
        // DELETE has only the removed account ID. A registration or
        // replacement reply can carry that same ID and a different result.
        decode: (raw, status) => status === 200 && isRecord(raw)
          && raw.provider_account_id === id && Object.keys(raw).length === 1,
      })
      if (!isEpochCurrent(startEpoch)) return
      // Even an interrupted deletion can change the account or its files.
      // Refresh without repeating the write, including after the tab closes.
      if (res.ok || (res.error.status !== 401 && res.error.status !== 403)) void loadProviderAccounts('manual')
      if (!mountedRef.current) return
      if (res.ok && res.value) {
        pushShellToast(resolveCopy({ ko: `${account}을 제거했습니다.`, en: `${account} is removed.` }), 'success')
        return
      }
      if (!res.ok && res.error.status !== null && res.error.status >= 400 && res.error.status < 500) {
        setBanner(resolveCopy({ ko: `${account}을 제거하지 못했습니다: ${res.error.message}`, en: `${account} could not be removed: ${res.error.message}` }))
        return
      }
      const detail = !res.ok && res.error.status !== null && res.error.status >= 500 ? ' ' + res.error.message : ''
      setBanner(resolveCopy({
        ko: `${account} 제거가 완료됐는지 확인하지 못했습니다. 다시 시도하기 전에 계정 목록을 확인하세요.${detail}`,
        en: `Could not confirm removal of ${account}. Check the account list before trying again.${detail}`,
      }))
    } finally {
      endBusyRef(id, startEpoch)
    }
  }

  const anyBusy = busyRefs.size > 0 || savingKey || login.busy !== null
  const filteredAccounts = useMemo(
    () => accounts.filter((acc, i) => matchesEveryWord(query, providerAccountSearchFields(acc, integrations, `acct-${i}`))),
    [accounts, integrations, query],
  )
  const filteredRefs = useMemo(
    () => filteredAccounts.map((acc, i) => {
      const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? `acct-${i}`
      return providerAccountRefOf(acc, pid)
    }),
    [filteredAccounts],
  )

  useAccountSlashSearchFocus(searchInputRef, accounts.length > 0)
  const { cursorKey, clearCursor } = useAccountListNav({
    keys: filteredRefs,
    rowAttr: 'data-provider-account-ref',
    containerRef: sectionRef,
    enabled: filteredAccounts.length > 0,
  })

  useEffect(() => {
    setQuery('')
    clearCursor()
  }, [epoch, session.kind, clearCursor])

  return html`
    <div className="ap-acct-stack" data-testid="account-provider-accounts">
      ${banner !== null && html`<div role="alert" className="ap-error">${banner}</div>`}
      ${orphanedFailure !== null && html`<div role="alert" className="ap-error">${orphanedFailure}</div>`}
      ${accountsObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">${resolveCopy({ ko: `내 계정을 읽지 못했습니다: ${accountsObs.error.message}`, en: `Your accounts could not be read: ${accountsObs.error.message}` })}</div>
      `}
      ${integrationsObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">${resolveCopy({ ko: `연결할 수 있는 서비스를 읽지 못했습니다: ${integrationsObs.error.message}`, en: `The services you can connect could not be read: ${integrationsObs.error.message}` })}</div>
      `}

      ${login.receipt !== null && html`
        <${LoginPanel}
          login=${login}
          receipt=${login.receipt}
          onFailure=${setBanner}
          onVerify=${verifyLogin}
        />
      `}

      <section ref=${sectionRef} className="ap-card" data-testid="personal-provider-accounts-section">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">${resolveCopy(NAV_L2_SEGMENT_COPY.providers)} (${accounts.length})</h2>
            <p className="ap-card-sub">
              ${resolveCopy({ ko: '나만 쓰는 개인 Keeper가 답할 때 쓰는 구독과 API 키입니다.', en: 'Subscriptions and API keys that only your personal Keepers answer with.' })}
            </p>
          </div>
          <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            ${canAccessAdmin(session) && props.onNavigate && html`
              <button
                type="button"
                className="btn-ghost"
                data-testid="goto-models"
                onClick=${() => props.onNavigate?.(ROUTE.models)}
              >
                함께 쓰는 모델 계정 →
              </button>
            `}
            <${ReadAgain} reads=${[accountsObs, integrationsObs]} late=${accountsLate || integrationsLate} onReread=${() => loadProviderAccounts('manual')} />
          </div>
        </header>

        ${accounts.length > 0 && html`
          <${AccountFilterBar}
            inputRef=${searchInputRef}
            value=${query}
            onChange=${setQuery}
            shown=${filteredAccounts.length}
            total=${accounts.length}
            label=${resolveCopy({ ko: '계정 필터', en: 'Filter accounts' })}
            placeholder=${resolveCopy({ ko: '계정 필터 (이름, ID, 연결 방식, 상태)', en: 'Filter accounts (name, ID, how it connects, state)' })}
            testId="provider-accounts-filter-bar"
          />
          <p className="ap-acct-filter-hint">${resolveCopy({ ko: 'J / K 이동 · / 필터', en: 'J / K to move · / to filter' })}</p>
        `}

        ${accounts.length === 0
          ? (accountsObs.kind === 'failed'
            ? null
            : html`<div className="dtable-absent">${accountsObs.kind === 'loading'
              ? resolveCopy({ ko: '불러오는 중…', en: 'Loading…' })
              : integrationsObs.kind === 'value' && connectRows.some(row => row.refusal === null && row.ways.length > 0)
                ? resolveCopy({ ko: '연결한 계정이 없습니다. 아래에서 연결하세요.', en: 'No account is connected. Connect one below.' })
                : resolveCopy({ ko: '연결한 계정이 없습니다.', en: 'No account is connected.' })}</div>`)
          : filteredAccounts.length === 0
            ? html`
              <div className="dtable-absent" style=${{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 'var(--sp-2)' }}>
                <span>${resolveCopy({ ko: '검색 조건에 맞는 계정이 없습니다.', en: 'No account matches the filter.' })}</span>
                <button
                  type="button"
                  className="btn-ghost btn-compact"
                  onClick=${() => {
                    setQuery('')
                    searchInputRef.current?.focus()
                  }}
                >
                  ${resolveCopy({ ko: '검색어 지우기', en: 'Clear filter' })}
                </button>
              </div>
            `
            : html`
              <${ProviderAccountList}
                accounts=${filteredAccounts}
                integrations=${integrations}
                offerOf=${offerOf}
                busyRefs=${busyRefs}
                cursorRef=${cursorKey}
                onVerify=${(integrationId: string, ref: string | undefined, choice: CheckChoice) => void verify(integrationId, ref, choice)}
                onLogin=${(integrationId: string) => void login.start(integrationId)}
                onRemove=${(ref: string, integrationId: string) => void removeKey(ref, integrationId)}
              />
            `}

        ${integrationsObs.kind === 'value' && html`
          <${PersonConnectList}
            rows=${connectRows}
            busy=${anyBusy}
            keyForm=${keyForm && {
              integrationId: keyForm.providerId,
              form: html`
                <${PersonalKeyForm}
                  key=${keyForm.providerId}
                  service=${accountName(keyForm.providerId, integrations)}
                  secret=${keyForm.secret}
                  saving=${savingKey}
                  failure=${keyForm.failure}
                  onSecret=${(secret: string) => setKeyForm((form) => form && { ...form, secret })}
                  onClose=${() => setKeyForm(null)}
                  onSubmit=${saveKey}
                />
              `,
            }}
            onLogin=${(id: string) => void login.start(id)}
            onKey=${(id: string) => setKeyForm({ providerId: id, secret: '', failure: null })}
          />
        `}
      </section>
    </div>
  `
}
