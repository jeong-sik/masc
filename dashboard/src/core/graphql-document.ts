/**
 * How a request names its GraphQL document (RFC
 * the-registry-knows-who-reads-each-field §3.5).
 *
 * A build names it by id first, `masc-dashboard~<bundle hash>~<hash>`. The
 * bundle hash is the SHA-256 of the persisted documents the build shipped
 * (dev/persisted-documents-plugin.ts). The hash is Relay's id of the
 * operation, the SHA-256 of its text (persistConfig in package.json).
 * `vite serve` and the tests have no bundle hash and send only texts: the
 * server `pnpm dev` talks to does not hold a document that so far exists only
 * in this working tree.
 *
 * A server holds the documents of the bundle it serves now. This tab can hold
 * one of another bundle: it stayed open over an install, or the workspace it
 * reads is another server. So the text follows an id the server refuses.
 */

import type { RequestParameters } from 'relay-runtime'
import type { Result } from '../lib/result'
import { currentSessionEpoch, isEpochCurrent } from './auth'
import { GRAPHQL_CLIENT_NAME } from './graphql-client'
import type { ApiError } from './transport'

export type GraphqlDocument =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'id'; readonly documentId: string }

export const BUNDLE_HASH: string | null = __MASC_DASHBOARD_BUNDLE_HASH__

const HTTP_BAD_REQUEST = 400

/** Null when this tab has no bundle hash or the operation has no id. */
export function documentIdOf(params: RequestParameters, bundleHash: string | null): string | null {
  return bundleHash === null || params.id === null
    ? null
    : `${GRAPHQL_CLIENT_NAME}~${bundleHash}~${params.id}`
}

/**
 * Calls `send` with the id, then with the text if the answer is 400. Without
 * an id it calls `send` once, with the text.
 *
 * A mutation sent twice still runs once: `./transport` asks for
 * `application/json`, and to that the server answers 400 only when it did not
 * run the request (`handle_graphql` in lib/server/server_routes_http_pages.mli).
 * The second request goes out only in the session that sent the first.
 *
 * The first `send` is called before this returns: a screen that preloads its
 * query expects the request to be out when it mounts.
 */
export function sendDocument<T>(
  documentId: string | null,
  text: string,
  send: (document: GraphqlDocument) => Promise<Result<T, ApiError>>,
): Promise<Result<T, ApiError>> {
  const sendText = () => send({ kind: 'text', text })
  if (documentId === null) return sendText()
  const epoch = currentSessionEpoch()
  return send({ kind: 'id', documentId }).then(answer =>
    !answer.ok && answer.error.status === HTTP_BAD_REQUEST && isEpochCurrent(epoch)
      ? sendText()
      : answer)
}
