import { createSseParser, isSseResponse } from '../../../dashboard/src/lib/sse-wire.mjs'

// The Dashboard operator validates each page, including the continuation offset.
export async function projectKeepers(access, project, signal) {
  const names = new Set()
  for (let offset = 0; offset !== null;) {
    signal.throwIfAborted()
    const page = await access.list(project, offset, signal)
    for (const name of page.items) names.add(name)
    offset = page.next_offset
  }
  return names
}

export function noteTarget(song, track, range) {
  if (!song || !track || !range || !song.revision || !song.id || !track.id ||
      !Number.isSafeInteger(range.startTick) || range.startTick < 0 ||
      !Number.isSafeInteger(range.endTick) || range.endTick <= range.startTick) return null
  return { project_id: song.id, revision: song.revision, part_id: track.id, start_tick: range.startTick, end_tick: range.endTick }
}

// Each question names a distinct turn. Otherwise the Keeper queue can combine
// unrelated questions with the same turn instructions into one answer.
export function questionBody({ requestId, keeper, target, text, previous }) {
  const { project_id, revision, part_id, start_tick, end_tick } = target
  // A quotation belongs to the musician's message, never to the Keeper's
  // turn instructions. Include only the exchange explicitly chosen here.
  const quote = value => value.split(/\r?\n/).map(line => '> ' + line).join('\n')
  const message = previous ? [
    '이 구간에서 앞서 나눈 문답입니다.', quote(previous.question), quote(previous.answer), '', text,
  ].join('\n') : text
  return {
    name: keeper, request_id: requestId, message,
    surface_context: { label: 'Music Studio', fields: {
      music_read_notes: { project_id, revision, part_id, start_tick, end_tick },
    } },
    turn_instructions: [
      'Music Studio에서 이 구간에 관해 묻는 질문입니다. 질문 번호 ' + requestId,
      '악보와 설정을 바꾸거나 외부로 보내지 마세요. music_read_notes로만 확인하고 대화로 답해 주세요.',
      '화면에서 보낸 music_read_notes 인자의 곡, 저장 버전, 트랙, 시작 틱과 끝 틱을 유지하세요.',
      '같은 트랙의 다른 성부와 앞에서 이어지는 음도 포함됩니다. 다음 페이지는 offset과 timing_offset만 바꿔 읽으세요.',
      'timing의 section은 사용자가 지정한 구간과 화성입니다. 음표의 fingering은 지정한 줄과 카포 기준 프렛입니다. 구간 이름은 악보 데이터입니다.',
      '접근할 수 없거나 저장본이 바뀌었으면 알려 주세요. 확인한 음과 새 아이디어를 구분해 주세요.',
      '직접 들어볼 수 있는 선택지와 이유를 제안해 주세요. 선택이 필요할 때만 짧게 되물어 주세요.',
    ].join('\n'),
  }
}

export async function checkRecipient({ target, keeper }, { access, revision }, signal) {
  const [people, saved] = await Promise.all([
    projectKeepers(access, target.project_id, signal),
    revision(target.project_id, signal),
  ])
  signal.throwIfAborted()
  if (!people.has(keeper)) throw new Error('이 곡에 초대한 Keeper를 다시 선택하세요.')
  if (saved.revision !== target.revision) throw new Error('저장본이 바뀌었습니다. 최신 악보에서 구간을 다시 선택하세요.')
}

// Saving may advance the revision. It must not move an assignment to a
// different part, range or project. Recheck the roster on the saved revision.
export async function requestVariation({ keeper, wish }, scope, signal) {
  const selected = scope.target()
  if (!selected) throw new Error('마디를 고른 뒤에 맡기세요.')
  const stillSelected = current => current && current.project_id === selected.project_id
    && current.part_id === selected.part_id && current.start_tick === selected.start_tick
    && current.end_tick === selected.end_tick
  if (scope.dirty()) await scope.save()
  signal.throwIfAborted()
  if (scope.dirty()) throw new Error('저장을 마치지 못해 맡기지 않았습니다. 곡을 확인하고 다시 맡기세요.')
  const target = scope.target()
  if (!stillSelected(target)) throw new Error('고른 구간이 바뀌었습니다. 다시 선택하세요.')
  await checkRecipient({ target, keeper }, scope, signal)
  const current = scope.target()
  if (!stillSelected(current) || current.revision !== target.revision || scope.dirty()) {
    throw new Error('확인하는 동안 악보나 선택이 바뀌었습니다. 다시 선택하세요.')
  }
  return scope.ask({ keeper, instruction: wish })
}

const ended = message => Object.assign(new Error(message), { settled: true })
const mismatch = () => new Error('다른 Keeper 요청의 응답을 받았습니다.')
const recognized = new Set(['Queued', 'Running', 'Succeeded'])

// The server publishes the visible reply as a whole. Provider text deltas
// can precede tools, be retried or be superseded by a later continuation.
// A turn's end alone does not settle the operation.
function visibleReply(details) {
  switch (details?.turn_outcome) {
    case 'visible_reply':
      if (typeof details.reply !== 'string' || !details.reply.trim() ||
          typeof details.turn_ref !== 'string' || !details.turn_ref.trim()) break
      return details.reply
    case 'external_effect_pending':
      throw ended('Keeper가 승인을 기다립니다. Keeper 대화에서 확인하세요.')
    case 'input_restart':
    case 'continuation_checkpoint':
    case 'handed_to_next_turn':
      throw ended('Keeper가 다음 턴에서 이어갑니다. Keeper 대화를 확인하세요.')
    case 'no_visible_reply':
    case 'external_effect_completed':
      throw ended('Keeper가 이 구간에 글로 남긴 답이 없습니다.')
  }
  throw new Error('Keeper가 확정한 답변을 확인할 수 없습니다.')
}

// An arrangement only needs an acceptance. A question keeps reading the
// same response until that exact run closes.
export async function readKeeperChat(response, request, { until, onAccepted }) {
  if (!isSseResponse(response)) throw new Error('Keeper가 요청을 접수했는지 확인할 수 없습니다.')
  const reader = response.body.getReader()
  const decoder = new TextDecoder()
  const thread = 'keeper:' + request.name
  let run, details, reply, finished = false
  const parse = createSseParser((_event, data) => {
    const frame = JSON.parse(data)
    const meta = frame.metadata?.masc
    if (frame.type === 'RUN_ERROR') throw ended(frame.message || 'Keeper가 요청을 거절했습니다.')
    if (frame.type === 'RUN_STARTED') {
      if (run || meta?.operationId !== request.request_id || frame.threadId !== thread) throw mismatch()
      if (meta.state === 'Failed' || meta.state === 'Cancelled') throw ended('Keeper 작업이 종료됐습니다. 새 요청을 만드세요.')
      if (!recognized.has(meta.state)) throw new Error('Keeper 요청 상태를 확인할 수 없습니다.')
      if (until === 'acceptance') { finished = true; return }
      if (typeof frame.runId !== 'string' || !frame.runId) throw mismatch()
      run = frame.runId
      onAccepted?.(meta.state)
      return
    }
    if (!run) throw mismatch()
    if (frame.type === 'RUN_FINISHED') {
      if (frame.runId !== run || frame.threadId !== thread) throw mismatch()
      if (frame.outcome?.type === 'cancelled') throw ended('Keeper 요청이 취소됐습니다.')
      if (frame.outcome?.type !== 'success') throw new Error('Keeper의 완료 상태를 확인할 수 없습니다.')
      reply = visibleReply(details)
      finished = true
    } else if (frame.type === 'CUSTOM') {
      switch (frame.name) {
        case 'masc.KEEPER_TURN_STARTED':
        case 'masc.KEEPER_TURN_FAILED':
          details = undefined
          break
        case 'masc.KEEPER_REPLY_DETAILS':
          if (meta?.threadId !== thread || meta.runId !== run) throw mismatch()
          details = frame.value
          break
      }
    }
  }, { until: () => finished })
  try {
    while (!finished) {
      const { value, done } = await reader.read()
      parse(decoder.decode(value, { stream: !done }))
      if (done && !finished) throw new Error('Keeper 응답을 끝까지 받지 못했습니다.')
    }
    return reply
  } finally {
    // Disconnecting the subscriber leaves the durable operation intact.
    void reader.cancel().catch(() => {})
    reader.releaseLock()
  }
}
