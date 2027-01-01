/**
 * Account → Slack: the Slack accounts a signed-in person links to themselves
 * (lib/auth/slack_link_routes.mli).
 *
 * - `GET /api/v1/auth/slack-links` answers `{ slack_links: [{ link_id, team_id, slack_user_id }], connect }`.
 *   `connect` says whether the server has a Slack client to start a link with.
 * - `POST /auth/slack/link/start` with `{ return: 'dashboard' }` answers `{ authorization_url }` and sets the
 *   sealed transaction cookie. The browser then goes to Slack, and the callback sends it back to
 *   `/dashboard#/account/slack`: the server maps the closed choice `dashboard` to that path.
 * - `POST /auth/slack/link/unlink` with `{ link_id }` answers 204.
 * - `POST /auth/slack/link/code` with `{}` answers `{ code, expires_at_ms }`: a one-time code for the person of the
 *   session, which the Slack account to link sends a Keeper app by direct message. It works without a Slack client.
 * - `POST /auth/slack/link/owner-code` with `{ keeper }` answers the same shape: a one-time code that makes the Slack
 *   account that sends it to that Keeper's app the Keeper's owner. It too works without a Slack client.
 *
 * The transport adds the session's CSRF header to every POST.
 */

import { apiReadOnce, apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { slackAnswer, slackControlCode, slackRemoval } from '../../lib/slack-control'
import { isAuthzId } from './authz-id'
import { safeTimestampMs } from './wire'

export interface SlackLink {
  readonly linkId: string
  readonly teamId: string
  readonly slackUserId: string
}

export interface SlackLinks {
  readonly links: readonly SlackLink[]
  /** Whether the server can start a link. A server without a Slack client still lists and unlinks. */
  readonly connect: boolean
}

export const SLACK_LINKS_PATH = '/api/v1/auth/slack-links'
const SLACK_LINK_PAGE = '/auth/slack/link'
export const SLACK_LINK_START_PATH = `${SLACK_LINK_PAGE}/start`
export const SLACK_LINK_CALLBACK_PATH = `${SLACK_LINK_PAGE}/callback`
export const SLACK_LINK_UNLINK_PATH = `${SLACK_LINK_PAGE}/unlink`
export const SLACK_LINK_CODE_PATH = `${SLACK_LINK_PAGE}/code`
export const SLACK_OWNER_CODE_PATH = `${SLACK_LINK_PAGE}/owner-code`

/** A one-time link or owner code and the instant it ends, in milliseconds since the epoch. */
export interface SlackLinkCode {
  readonly code: string
  readonly expiresAtMs: number
}

/** The start body that sends the browser back to this tab after Slack. */
const RETURN_TO_DASHBOARD = Object.freeze({ return: 'dashboard' })

function nonEmptyString(v: unknown): string | null {
  return typeof v === 'string' && v.length > 0 ? v : null
}

export function decodeSlackLinks(raw: unknown): SlackLinks {
  if (!isRecord(raw) || !Array.isArray(raw.slack_links) || typeof raw.connect !== 'boolean') {
    throw new Error('Invalid Slack links payload')
  }
  const seen = new Set<string>()
  const links: SlackLink[] = []
  for (const row of raw.slack_links) {
    if (!isRecord(row)) throw new Error('Invalid Slack link row')
    const linkId = nonEmptyString(row.link_id)
    const teamId = nonEmptyString(row.team_id)
    const slackUserId = nonEmptyString(row.slack_user_id)
    if (!isAuthzId(linkId) || !teamId || !slackUserId) throw new Error('Slack link row is missing link_id, team_id or slack_user_id')
    if (seen.has(linkId)) throw new Error(`Duplicate Slack link id: ${linkId}`)
    seen.add(linkId)
    links.push({ linkId, teamId, slackUserId })
  }
  return { links, connect: raw.connect }
}

/** The endpoint and transaction fields from lib/auth/oidc_slack_exchange.ml. */
export function decodeAuthorizationUrl(raw: unknown): string {
  const text = isRecord(raw) ? nonEmptyString(raw.authorization_url) : null
  if (!text || !isRecord(raw) || Object.keys(raw).length !== 1) throw new Error('The start answered no authorization_url')
  let url: URL
  try {
    url = new URL(text)
  } catch {
    throw new Error('The authorization_url is not a URL')
  }
  if (url.protocol !== 'https:') throw new Error('The authorization_url is not https')
  const once = (key: string) => url.searchParams.getAll(key).length === 1 && !!url.searchParams.get(key)?.trim()
  if (url.origin !== 'https://slack.com' || url.pathname !== '/openid/connect/authorize'
    || url.username || url.password || url.hash || url.searchParams.get('response_type') !== 'code'
    || !['state', 'nonce', 'response_type', 'scope', 'client_id', 'redirect_uri'].every(once)) {
    throw new Error('Slack 로그인 주소를 확인하지 못했습니다.')
  }
  return url.href
}

function readCode(kind: 'link' | 'owner', raw: unknown): SlackLinkCode {
  if (!isRecord(raw) || Object.keys(raw).length !== 2) throw new Error('Slack 코드 응답을 확인하지 못했습니다.')
  const code = slackControlCode(kind, raw.code)
  const expiresAtMs = safeTimestampMs(raw.expires_at_ms)
  if (expiresAtMs === null || expiresAtMs <= Date.now()) throw new Error('Slack 코드 만료 시각을 확인하세요.')
  return { code, expiresAtMs }
}

const startAnswer = slackAnswer(decodeAuthorizationUrl)
const ownerCodeAnswer = slackAnswer(raw => readCode('owner', raw))
const linkCodeAnswer = slackAnswer(raw => readCode('link', raw))

export function listSlackLinks(signal?: AbortSignal, fetchImpl?: typeof fetch): Promise<Result<SlackLinks, ApiError>> {
  return apiReadOnce<SlackLinks>(
    { method: 'GET', path: SLACK_LINKS_PATH, cache: 'no-store' },
    { fetchImpl, signal, decode: slackAnswer(decodeSlackLinks) },
  )
}

export function registerSlackOwner(keeper: string): Promise<Result<string, ApiError>> {
  return apiMutate<string>('POST', SLACK_LINK_START_PATH, { keeper }, { decode: startAnswer })
}

/** Registers the owner without a Slack sign-in: the account that sends the code to the Keeper's app becomes the owner. */
export function takeSlackOwnerCode(keeper: string): Promise<Result<SlackLinkCode, ApiError>> {
  return apiMutate<SlackLinkCode>('POST', SLACK_OWNER_CODE_PATH, { keeper }, { decode: ownerCodeAnswer })
}

export function startSlackLink(fetchImpl?: typeof fetch): Promise<Result<string, ApiError>> {
  return apiMutate<string>('POST', SLACK_LINK_START_PATH, RETURN_TO_DASHBOARD, {
    fetchImpl,
    decode: startAnswer,
  })
}

export function unlinkSlackLink(linkId: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('POST', SLACK_LINK_UNLINK_PATH, { link_id: linkId }, { fetchImpl, decode: slackRemoval })
}

export function takeSlackLinkCode(fetchImpl?: typeof fetch): Promise<Result<SlackLinkCode, ApiError>> {
  return apiMutate<SlackLinkCode>('POST', SLACK_LINK_CODE_PATH, {}, { fetchImpl, decode: linkCodeAnswer })
}
