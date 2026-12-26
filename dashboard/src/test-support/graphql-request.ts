import { isRecord } from '../lib/type-guards'

/** Decode the two request shapes produced by relay-environment. A text
 * fallback and its document-id request name the same operation. */
function request(input: RequestInfo | URL, init?: RequestInit) {
  const raw = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
  const url = new URL(raw, 'http://dashboard.test')
  if (!url.pathname.endsWith('/graphql')) return null
  try {
    let name: unknown
    let variables: unknown
    let text: unknown
    if (init?.body != null) {
      if (typeof init.body !== 'string') return null
      const body: unknown = JSON.parse(init.body)
      if (!isRecord(body)) return null
      name = body.operationName
      variables = body.variables
      text = body.query
    } else {
      name = url.searchParams.get('operationName')
      text = url.searchParams.get('query')
      const encoded = url.searchParams.get('variables')
      variables = encoded === null ? null : JSON.parse(encoded)
    }
    if (name != null && typeof name !== 'string') return null
    if (variables != null && !isRecord(variables)) return null
    return { op: name ?? '', vars: variables ?? null, text: typeof text === 'string' ? text : null }
  } catch (error) {
    if (error instanceof SyntaxError) return null
    throw error
  }
}

export function parseGraphqlRequest(input: RequestInfo | URL, init?: RequestInit) {
  const parsed = request(input, init)
  return parsed && { op: parsed.op, vars: parsed.vars ?? {} }
}

export function graphqlOperation(input: RequestInfo | URL, init?: RequestInit): string | null {
  return request(input, init)?.op || null
}

export function graphqlVariables(input: RequestInfo | URL, init?: RequestInit) {
  return request(input, init)?.vars ?? null
}

/** What the request asks, for a test that executes it. A request that names a stored document has no text. */
export function graphqlText(input: RequestInfo | URL, init?: RequestInit): string | null {
  return request(input, init)?.text ?? null
}
