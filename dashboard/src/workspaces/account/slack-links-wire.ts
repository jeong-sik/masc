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
 *
 * The transport adds the session's CSRF header to both POSTs.
 */

import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'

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
export const SLACK_LINK_START_PATH = '/auth/slack/link/start'
export const SLACK_LINK_UNLINK_PATH = '/auth/slack/link/unlink'

/** The start body that sends the browser back to this tab after Slack. */
const RETURN_TO_DASHBOARD = Object.freeze({ return: 'dashboard' })

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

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
    if (!linkId || !teamId || !slackUserId) throw new Error('Slack link row is missing link_id, team_id or slack_user_id')
    if (seen.has(linkId)) throw new Error(`Duplicate Slack link id: ${linkId}`)
    seen.add(linkId)
    links.push({ linkId, teamId, slackUserId })
  }
  return { links, connect: raw.connect }
}

/** The address of Slack's sign-in, which the page leaves for. Only an `https:` URL is followed. */
export function decodeAuthorizationUrl(raw: unknown): string {
  const text = isRecord(raw) ? nonEmptyString(raw.authorization_url) : null
  if (!text) throw new Error('The start answered no authorization_url')
  let url: URL
  try {
    url = new URL(text)
  } catch {
    throw new Error('The authorization_url is not a URL')
  }
  if (url.protocol !== 'https:') throw new Error('The authorization_url is not https')
  return url.href
}

export function listSlackLinks(signal?: AbortSignal, fetchImpl?: typeof fetch): Promise<Result<SlackLinks, ApiError>> {
  return apiGet<SlackLinks>(SLACK_LINKS_PATH, { fetchImpl, signal, decode: decodeSlackLinks })
}

export function startSlackLink(fetchImpl?: typeof fetch): Promise<Result<string, ApiError>> {
  return apiMutate<string>('POST', SLACK_LINK_START_PATH, RETURN_TO_DASHBOARD, {
    fetchImpl,
    decode: decodeAuthorizationUrl,
  })
}

export function unlinkSlackLink(linkId: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('POST', SLACK_LINK_UNLINK_PATH, { link_id: linkId }, { fetchImpl })
}
