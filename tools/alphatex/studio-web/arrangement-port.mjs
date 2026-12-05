// The installed companion uses the same workspace prefix and session as its Dashboard.
import { createSseParser, isSseResponse } from '../../../dashboard/src/lib/sse-wire.mjs'

const actions = new Set(['request_arrangement', 'list_arrangements', 'get_arrangement', 'apply_arrangement', 'discard_arrangement'])
const terminal = new Set(['Failed', 'Cancelled'])
const accepted = new Set(['Queued', 'Running', 'Succeeded'])
const stale = () => new Error('Music Lane 연결이 바뀌었습니다. 작업실을 다시 여세요.')

async function operationIdFor({ project_id, request_id }) {
  const bytes = new TextEncoder().encode(JSON.stringify({ project_id, request_id }))
  const hash = await crypto.subtle.digest('SHA-256', bytes)
  return 'music-arrange-' + Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2, '0')).join('')
}

async function readAcceptance(response, keeper, operationId) {
  if (!isSseResponse(response)) throw new Error('Keeper가 요청을 접수했는지 확인할 수 없습니다.')
  const reader = response.body.getReader()
  const decoder = new TextDecoder()
  let received = false
  const parse = createSseParser((_event, data) => {
    const frame = JSON.parse(data)
    if (frame.type === 'RUN_ERROR') throw new Error(frame.message || 'Keeper가 요청을 거절했습니다.')
    if (frame.type !== 'RUN_STARTED' || !frame.metadata?.masc) return
    const receipt = frame.metadata.masc
    if (receipt.operationId !== operationId || frame.threadId !== 'keeper:' + keeper)
      throw new Error('다른 Keeper 요청의 응답을 받았습니다.')
    if (terminal.has(receipt.state)) throw new Error('Keeper 작업이 종료됐습니다. 새 편곡 요청을 만드세요.')
    if (!accepted.has(receipt.state)) throw new Error('Keeper 요청 상태를 확인할 수 없습니다.')
    received = true
  }, { until: () => received })
  try {
    while (!received) {
      const { value, done } = await reader.read()
      parse(decoder.decode(value, { stream: !done }))
      if (done && !received) throw new Error('Keeper 접수 결과를 확인하지 못했습니다. 같은 요청을 다시 전달하세요.')
    }
  } finally {
    // The durable operation continues after the subscriber leaves.
    void reader.cancel().catch(() => {})
    reader.releaseLock()
  }
}

export function bindArrangementPort(assetUrl, lifetime) {
  const asset = new URL(assetUrl)
  const route = /^(.*)\/api\/v1\/music\/assets\/([a-f0-9]{64})\/studio\.mjs$/.exec(asset.pathname)
  if (!route || !globalThis.location || asset.origin !== location.origin || !lifetime) return undefined
  const [, prefix, revision] = route
  let lane, account, workspace
  const fetchAt = (path, signal, options = {}) => fetch(prefix + path, {
    credentials: 'same-origin', mode: 'same-origin', redirect: 'error', cache: 'no-store', signal, ...options,
  })
  async function json(path, signal, options) {
    const response = await fetchAt(path, signal, options)
    if (!response.ok) throw new Error('Music 요청 실패 (HTTP ' + response.status + ')')
    return response.json()
  }
  async function context(signal) {
    const [cap, session] = await Promise.all([
      json('/api/v1/music/capabilities', signal), json('/auth/session', signal),
    ])
    const next = cap.lanes?.[0], scope = cap.workspace
    if (!scope || typeof scope.base_path !== 'string' || !scope.base_path || typeof scope.masc_root !== 'string' || !scope.masc_root ||
        (workspace && (scope.base_path !== workspace.base_path || scope.masc_root !== workspace.masc_root))) throw stale()
    if (cap.protocol !== 1 || cap.installed !== true || cap.revision !== revision || cap.lanes.length !== 1 ||
        typeof next?.instance_id !== 'string' || !next.instance_id || typeof next.incarnation !== 'string' || !next.incarnation ||
        (lane && (lane.instance_id !== next.instance_id || lane.incarnation !== next.incarnation))) throw stale()
    if (!session.user_id || !session.csrf_token || (account && account !== session.user_id)) throw stale()
    workspace = { base_path: scope.base_path, masc_root: scope.masc_root }
    lane = next
    account = session.user_id
    return { 'Content-Type': 'application/json', 'X-Masc-CSRF-Token': session.csrf_token }
  }
  const scope = signal => signal ? AbortSignal.any([lifetime, signal]) : lifetime
  async function action(kind, fields, signal) {
    if (!actions.has(kind)) throw new Error('알 수 없는 편곡 작업입니다.')
    const bound = scope(signal)
    const headers = await context(bound)
    const reply = await json('/api/v1/lane-addons/operator', bound, { method: 'POST', headers,
      body: JSON.stringify({ mode: 'invoke', instance_id: lane.instance_id, expected_incarnation: lane.incarnation,
        arguments: { action: { ...fields, kind } } }),
    })
    if (reply.status !== 'confirmed' || !reply.result || typeof reply.result !== 'object')
      throw new Error(reply.result?.message || 'Music Lane 처리 결과를 확인하지 못했습니다. 요청을 다시 확인하세요.')
    if (kind !== 'list_arrangements' && (reply.result.request_id !== fields.request_id || reply.result.project_id !== fields.project_id))
      throw new Error('다른 편곡 요청의 응답을 받았습니다.')
    return reply.result
  }
  async function notify(proposal, signal) {
    const { project_id, request_id } = proposal
    const current = await action('get_arrangement', { project_id, request_id }, signal)
    if (current.state !== 'requested' || current.keeper !== proposal.keeper) throw new Error('편곡 요청이 변경됐습니다. 다시 확인하세요.')
    const bound = scope(signal)
    const headers = await context(bound)
    const ids = JSON.stringify({ project_id, request_id })
    const operationId = await operationIdFor(current)
    const message = 'Music Studio 편곡 요청입니다. music_get_arrangement를 다음 인자로 호출해 선택 구간, 원본과 지시를 읽어주세요. ' +
      ids + '\n원본이 오디오 트랙이면 music_read_waveform으로 그 구간의 소리를 읽을 수 있습니다. ' +
      '요청한 파트를 music_propose_arrangement로 제출해 주세요. 작업자가 원곡과 비교해 듣고 적용합니다.'
    const response = await fetchAt('/api/v1/keepers/chat/stream', bound, { method: 'POST', headers: { ...headers, Accept: 'text/event-stream' },
      body: JSON.stringify({ name: current.keeper, expected_workspace: workspace, request_id: operationId, message }) })
    if (!response.ok) {
      void response.body?.cancel().catch(() => {})
      throw new Error('Keeper 전달 실패 (HTTP ' + response.status + ')')
    }
    await readAcceptance(response, current.keeper, operationId)
  }
  async function delivery(proposal, signal) {
    const bound = scope(signal)
    // The caller has just read this assigned request through the captured Lane.
    const id = await operationIdFor(proposal)
    const path = '/api/v1/keepers/' + encodeURIComponent(proposal.keeper) + '/chat/operations/' + id
    const response = await fetchAt(path, bound)
    if (response.status === 404) return 'undelivered'
    if (!response.ok) throw new Error('Keeper 작업 상태를 확인하지 못했습니다.')
    const operation = await response.json()
    if (operation.schema !== 'masc.keeper_chat_operation.v1' || operation.operation_id !== id)
      throw new Error('Keeper 작업 응답을 확인하지 못했습니다.')
    if (operation.state === 'Queued' || operation.state === 'Running') return 'waiting'
    if (operation.state === 'Succeeded' || terminal.has(operation.state)) return 'ended'
    throw new Error('Keeper 작업 상태를 읽을 수 없습니다.')
  }
  return { action, notify, delivery }
}
