import { parseUniqueJson } from '../lib/json-unique'
import { parseUrl } from '../lib/parse-url'
import { isNonBlank, isRecord } from '../lib/type-guards'

export type SetupLoginScope = 'personal' | 'host'

export interface SetupLoginReceipt {
  readonly loginId: string
  readonly integrationId: string
  readonly status: 'running' | 'failed' | 'cancelled' | 'interrupted' | 'complete'
  readonly accountRef: string | null
  readonly authentication: 'authenticated' | 'login_completed' | null
}

export interface LoginTarget {
  readonly integrationId: string
  readonly scope: SetupLoginScope
}

export function parseHttpsUrl(raw: unknown): string | null {
  if (typeof raw !== 'string' || !raw.trim()) return null
  const parsed = parseUrl(raw.trim())
  return parsed?.protocol === 'https:' ? parsed.toString() : null
}

function requireLogin(condition: unknown): asserts condition {
  if (!condition) throw new Error('요청한 로그인과 수신한 상태를 대조할 수 없습니다.')
}

// Never include an input, output or parser excerpt in a failure banner.
export function parseLoginJson(text: unknown): Record<string, unknown> {
  requireLogin(typeof text === 'string')
  let value: unknown
  try {
    value = parseUniqueJson(text)
  } catch {
    throw new Error('로그인 응답을 읽을 수 없습니다.')
  }
  requireLogin(isRecord(value))
  return value
}

/** Runtime_setup_login_receipt.Linked uses the login ID as the person's
 * provider account ID. A published host reference belongs to a different
 * registry. Neither a running record nor a login proves a model invocation. */
export function decodeSetupLoginReceipt(
  raw: Record<string, unknown>,
  target: LoginTarget,
  started: Pick<SetupLoginReceipt, 'loginId' | 'accountRef'> | null,
): SetupLoginReceipt {
  const { login_id: loginId, integration_id: integrationId, status, authentication } = raw
  requireLogin(isNonBlank(loginId) && loginId === loginId.trim() && loginId !== '.' && loginId !== '..'
    && isNonBlank(integrationId) && integrationId === target.integrationId
    && (!started || loginId === started.loginId) && raw.invocation_verified === false)
  const allowed = ['login_id', 'integration_id', 'status', 'invocation_verified', 'authentication', 'account', 'account_ref']
  requireLogin(Object.keys(raw).every(key => allowed.includes(key)))
  requireLogin(status === 'running' || status === 'complete' || status === 'cancelled'
    || status === 'interrupted' || status === 'failed')
  if (status === 'complete') requireLogin(authentication === 'authenticated' || authentication === 'login_completed')
  else requireLogin(!('authentication' in raw))

  let accountRef: string | null = null
  if (target.scope === 'personal') {
    requireLogin(!('account_ref' in raw))
    if (status === 'complete') {
      requireLogin(raw.account === 'linked')
      accountRef = loginId
    } else requireLogin(!('account' in raw))
  } else {
    if ('account_ref' in raw) {
      requireLogin(!('account' in raw) && isNonBlank(raw.account_ref))
      accountRef = raw.account_ref
    } else requireLogin(raw.account === 'keyring_host')
    requireLogin(!started || started.accountRef === accountRef)
  }
  return {
    loginId, integrationId, status, accountRef,
    authentication: authentication === 'authenticated' || authentication === 'login_completed' ? authentication : null,
  }
}

type LoginEvent =
  | { readonly kind: 'started' | 'complete'; readonly receipt: SetupLoginReceipt }
  | { readonly kind: 'error'; readonly receipt: SetupLoginReceipt; readonly message: string }
  | { readonly kind: 'output'; readonly stream: 'stdout' | 'stderr'; readonly text: string }
  | { readonly kind: 'screen'; readonly text: string }
  | { readonly kind: 'auth_url'; readonly url: string }
  | { readonly kind: 'device_code'; readonly code: string; readonly url: string | null }
  | { readonly kind: 'input_ready' }

/** A stream has one owner. A different start or a malformed known event
 * ends observation. Only an independent read of the original ID can recover it. */
export function readLoginEvent(
  name: string, data: string, target: LoginTarget, started: SetupLoginReceipt | null,
): LoginEvent | null {
  switch (name) {
    case 'started':
    case 'complete': {
      requireLogin(name === 'started' ? !started : !!started)
      const receipt = decodeSetupLoginReceipt(parseLoginJson(data), target, started)
      requireLogin(receipt.status === (name === 'started' ? 'running' : 'complete'))
      return { kind: name, receipt }
    }
    case 'error': {
      // Startup can fail before the CLI is ready for input.
      const { message, ...rest } = parseLoginJson(data)
      const receipt = decodeSetupLoginReceipt(rest, target, started)
      requireLogin(receipt.status !== 'complete' && receipt.status !== 'running' && isNonBlank(message))
      return { kind: name, receipt, message }
    }
    case 'auth_url':
    case 'device_code': {
      const raw = parseLoginJson(data)
      requireLogin(started && raw.login_id === started.loginId)
      if (name === 'auth_url') {
        const url = parseHttpsUrl(raw.url)
        requireLogin(url !== null)
        return { kind: name, url }
      }
      const url = parseHttpsUrl(raw.verification_uri)
      requireLogin(isNonBlank(raw.code) && (!('verification_uri' in raw) || url !== null))
      return { kind: name, code: raw.code, url }
    }
    case 'input_ready':
      requireLogin(started && Object.keys(parseLoginJson(data)).length === 0)
      return { kind: name }
    case 'output':
    case 'screen': {
      const raw = parseLoginJson(data)
      requireLogin(started && typeof raw.text === 'string' && (!('login_id' in raw) || raw.login_id === started.loginId))
      if (name === 'screen') return { kind: name, text: raw.text }
      requireLogin(raw.stream === 'stdout' || raw.stream === 'stderr')
      return { kind: name, stream: raw.stream, text: raw.text }
    }
    default:
      return null
  }
}
