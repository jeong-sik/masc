import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { bindArrangementPort } from '../studio-web/arrangement-port.mjs'
import { noteTarget, questionBody, readKeeperChat, requestVariation } from '../studio-web/score-chat.mjs'
import { questionDrafts, sectionConversation } from '../studio-web/score-conversation.mjs'
import { barTakes } from '../studio-web/bar-takes.mjs'

const frames = JSON.parse(readFileSync(new URL('../../../apps/fixtures/keeper_chat/agui_frames.json', import.meta.url), 'utf8'))
  .map(row => row.frame)
const head = frames.find(frame => frame.type === 'RUN_STARTED' && frame.metadata?.masc.state === 'Queued')
const done = frames.find(frame => frame.type === 'RUN_FINISHED' && frame.outcome.type === 'success')
const cancelled = frames.find(frame => frame.type === 'RUN_FINISHED' && frame.outcome.type === 'cancelled')
const failed = frames.find(frame => frame.type === 'RUN_ERROR')
const delta = frames.find(frame => frame.type === 'TEXT_MESSAGE_CONTENT')
const details = frames.find(frame => frame.name === 'masc.KEEPER_REPLY_DETAILS')
const startTurn = frames.find(frame => frame.name === 'masc.KEEPER_TURN_STARTED')
const endTurn = frames.find(frame => frame.name === 'masc.KEEPER_TURN_FINISHED')
const headers = { 'Content-Type': 'text/event-stream' }
const event = frame => 'data: ' + JSON.stringify(frame) + '\r\n\r\n'
const stream = (...messages) => new Response(messages.map(event).join(''), { headers })
const keeper = 'imp'
const requestId = head.metadata.masc.operationId
const request = { name: keeper, request_id: requestId }

test('a queued question finishes with the server’s visible reply, across continuations and split SSE frames', async () => {
  let write
  const stream = new ReadableStream({ start(controller) { write = data => controller.enqueue(data) } })
  const arrival = Promise.withResolvers()
  const received = readKeeperChat(new Response(stream, { headers }), request, { until: 'reply', onAccepted: arrival.resolve })
  const encode = text => new TextEncoder().encode(text)
  write(encode('retry: 500\r\n\r\n' + event(head)))
  assert.equal(await arrival.promise, 'Queued')
  const checkpoint = { ...details, value: { ...details.value, turn_outcome: 'continuation_checkpoint' } }
  const reply = '마지막 박에서 길게 잡아 보세요.'
  const answer = { ...details, value: { ...details.value, reply } }
  const response = [startTurn, delta, checkpoint, endTurn, startTurn, delta, answer, endTurn, done, failed].map(event).join('')
  const split = encode(response.slice(0, response.indexOf(reply))).length + 1
  write(encode(response).slice(0, split))
  write(encode(response).slice(split))
  assert.equal(await received, reply)
})

test('an acceptance, partial text, wrong run or unconfirmed turn cannot be a section answer', async () => {
  const wrong = { ...details, metadata: { masc: { ...details.metadata.masc, runId: 'other-run' } } }
  const approval = { ...details, value: { ...details.value, turn_outcome: 'external_effect_pending' } }
  const otherQuestion = { ...head, metadata: { masc: { ...head.metadata.masc, operationId: 'other' } } }
  for (const messages of [
    [failed], [head], [head, delta, done], [head, details, endTurn], [head, details, cancelled],
    [head, details, failed], [otherQuestion, details, done], [head, wrong, done], [head, approval, done],
    [head, details, endTurn, startTurn, done], [head, details, { ...done, threadId: 'keeper:other' }],
  ]) await assert.rejects(readKeeperChat(stream(...messages), request, { until: 'reply' }))
})

const song = { id: 'project-1', revision: 'r1', title: 'Untitled', source: { data: 'source-bytes' } }
const track = { id: 'part-1', name: 'Guitar', notes: [{ pitch: 55, duration: 48, tick: 120 }] }
const range = { startTick: 96, endTick: 192, firstBar: 2, lastBar: 2 }
const target = noteTarget(song, track, range)
const input = { requestId, keeper, target, text: '이 마디가 다음 후렴과 어떻게 이어지면 좋을까요?' }

function studio(t) {
  const origin = 'https://music.example', revision = 'a'.repeat(64)
  const oldLocation = globalThis.location
  globalThis.location = new URL(origin)
  t.after(() => { if (oldLocation) globalThis.location = oldLocation; else delete globalThis.location })
  const music = {
    granted: true, saved: song.revision, workspace: { base_path: '/band', masc_root: '/band/.masc' },
    sent: [], respond: () => stream(head, startTurn, details, endTurn, done),
  }
  t.mock.method(globalThis, 'fetch', async (path, init) => {
    switch (path) {
      case '/ws/band/api/v1/music/capabilities':
        return Response.json({ protocol: 1, installed: true, revision, workspace: music.workspace,
          lanes: [{ instance_id: 'music', incarnation: '1' }] })
      case '/ws/band/auth/session':
        return Response.json({ user_id: 'musician', csrf_token: '***' })
      case '/ws/band/api/v1/keepers/chat/stream':
        assert.equal(init.method, 'POST')
        assert.equal(init.credentials, 'same-origin')
        assert.equal(init.headers['X-Masc-CSRF-Token'], '***')
        music.sent.push(JSON.parse(init.body))
        return music.respond()
      default: throw new Error('Unexpected request to ' + path)
    }
  })
  const access = {
    async list(projectId, offset) {
      assert.equal(projectId, song.id)
      if (offset === 0 && music.granted) return { items: ['another'], next_offset: 1 }
      if (offset === 1 && music.granted) return { items: [keeper], next_offset: null }
      return { items: ['another'], next_offset: null }
    },
  }
  const signal = new AbortController().signal
  const arrangements = bindArrangementPort(origin + '/ws/band/api/v1/music/assets/' + revision + '/studio.mjs', signal)
  const options = { access, revision: async id => { assert.equal(id, song.id); return { revision: music.saved } } }
  return { music, arrangements, options }
}

test('a variation stays on the selected bars and checks the invited Keeper after saving', async t => {
  const { music, options } = studio(t)
  const asked = []
  let current = target, dirty = true
  const scope = {
    ...options, target: () => current, dirty: () => dirty,
    save: async () => {
      dirty = false
      music.saved = 'b'.repeat(64)
      current = { ...current, revision: music.saved }
    },
    ask: request => asked.push(request),
  }
  const send = () => requestVariation({ keeper, wish: '요청' }, scope, new AbortController().signal)
  await send()
  assert.deepEqual(asked, [{ keeper, instruction: '요청' }])
  dirty = true
  const save = scope.save
  scope.save = async () => { await save(); music.granted = false }
  await assert.rejects(send(), /다시 선택/)
  music.granted = true
  dirty = true
  scope.save = async () => { await save(); current = { ...current, part_id: 'other' } }
  await assert.rejects(send(), /구간/)
  current = { ...target, revision: music.saved }
  scope.revision = async () => {
    current = { ...current, end_tick: current.end_tick + 1 }
    return { revision: music.saved }
  }
  await assert.rejects(send(), /선택/)
  assert.equal(asked.length, 1)
})

test('send the exact music_read_notes input to a Keeper on page two after checking the active workspace', async t => {
  const { music, arrangements, options } = studio(t)
  assert.equal(await arrangements.question(input, options), details.value.reply)
  const [body] = music.sent
  assert.deepEqual(body.expected_workspace, music.workspace)
  assert.equal(body.name, keeper)
  assert.equal(body.message, input.text)
  assert.equal(body.request_id, input.requestId)
  assert.deepEqual(body.surface_context.fields, {
    music_read_notes: { project_id: song.id, revision: song.revision, part_id: track.id, start_tick: range.startTick, end_tick: range.endTick },
  })
  music.granted = false
  await assert.rejects(arrangements.question(input, options))
  music.granted = true
  music.saved = 'revision-from-another-editor'
  await assert.rejects(arrangements.question(input, options))
  music.saved = song.revision
  music.workspace = { base_path: '/other', masc_root: '/other/.masc' }
  await assert.rejects(arrangements.question(input, options))
  assert.equal(music.sent.length, 1)
})

test('a grant or revision lost after dispatch prevents showing an outdated answer', async t => {
  const { music, arrangements, options } = studio(t)
  await assert.rejects(arrangements.question(input, { ...options, onAccepted() { music.granted = false } }))
  music.granted = true
  await assert.rejects(arrangements.question(input, { ...options, onAccepted() { music.saved = 'r2' } }))
  assert.equal(music.sent.length, 2)
})

test('switching passage during the permission check stops the question before POST', async t => {
  const { music, arrangements, options } = studio(t)
  const reading = Promise.withResolvers(), release = Promise.withResolvers()
  const chat = sectionConversation({ arrangements, access: options.access, active: () => true,
    revision: async id => { reading.resolve(); await release.promise; return options.revision(id) },
  }, () => {})
  chat.select(target, keeper)
  const question = chat.send(input.text)
  await reading.promise
  chat.select({ ...target, part_id: 'another' }, keeper)
  release.resolve()
  await question
  assert.deepEqual(music.sent, [])
  assert.deepEqual(chat.rows(), [])
})

test('after a cut response the same operation retrieves the settled reply without creating another question', async t => {
  const { music, arrangements, options } = studio(t)
  music.respond = () => {
    const id = music.sent.at(-1).request_id, runId = 'keeper-operation-run-' + id
    const receipt = { ...head, runId, metadata: { masc: { ...head.metadata.masc, operationId: id } } }
    if (music.sent.length === 1) return stream(receipt)
    receipt.metadata.masc.state = 'Succeeded'
    return stream(receipt, { ...details, metadata: { masc: { ...details.metadata.masc, runId } } }, { ...done, runId })
  }
  const chat = sectionConversation({ arrangements, ...options, active: () => true }, () => {})
  chat.select(target, keeper)
  await chat.send(input.text)
  assert.equal(chat.rows().at(-1).state, 'interrupted')
  await chat.retry(chat.rows().at(-1))
  assert.deepEqual(music.sent[1], music.sent[0])
  assert.deepEqual(chat.rows().map(row => row.reply), [details.value.reply])
})

test('an interrupted follow-up reconnects in place only for its own Keeper, passage and saved revision', async () => {
  const attempts = []
  const arrangements = { async question(request) {
    attempts.push(request)
    if (attempts.length === 2) throw new Error('Connection closed')
    return '답변 ' + attempts.length
  } }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  chat.select(target, keeper)
  await chat.send('처음')
  await chat.send('다음', chat.rows()[0])
  const interrupted = chat.rows()[1]
  await chat.send('마지막')
  await chat.retry(chat.rows()[2])
  chat.select(target, 'someone-else')
  await chat.retry(interrupted)
  chat.select({ ...target, part_id: 'other' }, keeper)
  await chat.retry(interrupted)
  assert.equal(attempts.length, 3)
  chat.select(target, keeper)
  await chat.retry(interrupted)
  assert.equal(attempts[3], attempts[1])
  assert.deepEqual(attempts[3].previous, { question: '처음', answer: '답변 1' })
  assert.deepEqual(chat.rows().map(row => row.reply), ['답변 1', '답변 4', '답변 3'])
  await chat.retry(interrupted)
  assert.equal(attempts.length, 4)
})

test('unsent questions follow the same passage through a save without crossing recipients or projects', () => {
  const select = questionDrafts()
  const other = { ...target, start_tick: 192, end_tick: 288 }
  assert.equal(select(target, '', ''), '')
  assert.equal(select(target, keeper, '초안'), '초안')
  assert.equal(select(other, keeper, '첫 질문'), '')
  assert.equal(select(other, 'another', '둘째 질문'), '')
  assert.equal(select(target, 'another', '다른 Keeper에게'), '')
  assert.equal(select({ ...target, revision: 'r2' }, keeper, ''), '첫 질문')
  assert.equal(select({ ...other, revision: 'r2' }, keeper, ''), '둘째 질문')
  assert.equal(select({ ...other, revision: 'r2' }, 'another', ''), '다른 Keeper에게')
  assert.equal(select({ ...target, project_id: 'other' }, 'another', '남은 질문'), '')
  assert.equal(select(other, 'another', ''), '')
})

test('a late reply to A stays with A, including its request id, and never attaches to B', async () => {
  const reply = Promise.withResolvers(), calls = []
  const arrangements = { question(request, { signal }) {
    calls.push({ request, signal })
    return calls.length === 1 ? reply.promise : Promise.resolve(request.text)
  } }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  const takes = barTakes(range, song, { past: 0, future: 0 })
  const select = () => chat.select(target, keeper, undefined, target, takes)
  select()
  const waiting = chat.send('원래 운지')
  const [first] = chat.rows()
  takes.choose('B', song, song)
  select()
  assert.equal(calls[0].signal.aborted, true)
  reply.resolve('늦게 온 답')
  await waiting
  assert.deepEqual(chat.rows(), [])
  await chat.retry(first)
  assert.equal(calls.length, 1)
  await chat.send('다른 운지')
  const [second] = chat.rows()
  assert.equal(second.reply, '다른 운지')
  takes.choose('A', song, song)
  select()
  assert.equal(chat.rows()[0], first)
  assert.equal(first.state, 'interrupted')
  await chat.send('인용', second)
  assert.equal(calls.length, 2)
  await chat.retry(first)
  assert.equal(calls[2].request.requestId, calls[0].request.requestId)
  assert.equal(first.reply, '원래 운지')
  takes.choose('B', song, song)
  select()
  chat.select(target, keeper)
  assert.equal(chat.rows()[0], second)
})

test('a save in B archives replies and interruptions in A without enabling a stale quote or retry', async () => {
  const requests = []
  const arrangements = { async question(request) {
    requests.push(request)
    if (requests.length === 2) throw new Error('연결 끊김')
    return request.text
  } }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  const takes = barTakes(range, song, { past: 0, future: 0 })
  const show = (revision, who = keeper) => {
    const selected = { ...target, revision }
    chat.select(selected, who, undefined, selected, takes)
  }
  show('r1')
  await chat.send('처음')
  await chat.send('답을 기다리는 질문')
  const [reply, interrupted] = chat.rows()
  takes.choose('B', song, song)
  show('r1')
  await chat.send('다른 안')
  show('r2')
  assert.deepEqual(chat.rows(), [])
  assert.deepEqual(chat.history().map(row => row.reply), ['다른 안'])
  takes.choose('A', song, song)
  show('r2', 'other')
  assert.deepEqual(chat.history(), [])
  show('r2')
  assert.deepEqual(chat.history(), [reply, interrupted])
  assert.deepEqual(chat.rows(), [])
  await chat.retry(interrupted)
  await chat.send('이전 저장본 인용', reply)
  assert.equal(requests.length, 3)
  await chat.send('현재 안')
  assert.equal(requests[3].target.revision, 'r2')
  assert.equal(requests[3].previous, undefined)
  assert.deepEqual(chat.rows().map(row => row.reply), ['현재 안'])
  chat.select({ ...target, project_id: 'other' }, keeper)
  assert.deepEqual(chat.history(), [])
})

test('drafts split only for passages touching the comparison and keep the chosen version through a save', () => {
  const takes = barTakes(range, song, { past: 0, future: 0 })
  const select = questionDrafts()
  const both = { ...target, end_tick: range.endTick + 96 }
  const outside = { ...both, start_tick: range.endTick }
  const show = (where, text, versions = takes) => select(where, keeper, text, undefined, song.id, versions)
  assert.equal(show(both, '', null), '')
  assert.equal(show(outside, '처음'), '')
  takes.choose('B', song, song)
  assert.equal(show(both, '공통'), '')
  takes.choose('C', song, song)
  assert.equal(show(outside, '두 번째'), '공통')
  assert.equal(show(both, '공통'), '')
  takes.choose('A', song, song)
  assert.equal(show(both, '세 번째'), '처음')
  takes.choose('B', song, song)
  assert.equal(show({ ...both, revision: 'r2' }, '처음'), '두 번째')
  assert.equal(show(both, '두 번째', null), '두 번째')
  const another = barTakes(range, song, { past: 0, future: 0 })
  another.choose('B', song, song)
  assert.equal(show(both, '두 번째', another), '')
  another.choose('A', song, song)
  assert.equal(show(both, '', another), '두 번째')
})

test('a roster read failure hides the answer until the same Keeper is available again', async () => {
  const arrangements = { question: async () => '의견' }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  chat.select(target, keeper)
  await chat.send('이 악절은?')
  chat.select(target, '')
  assert.deepEqual(chat.rows(), [])
  await chat.send('명단이 없어요')
  chat.select(target, 'another')
  assert.deepEqual(chat.rows(), [])
  chat.select(target, keeper)
  assert.deepEqual(chat.rows().map(row => row.reply), ['의견'])
  chat.select({ ...target, revision: 'new' }, '')
  chat.select(target, keeper)
  assert.deepEqual(chat.rows(), [])
})

test('clearing a passage detaches its listener and a save while cleared invalidates only the old answers', async () => {
  const saved = { project_id: target.project_id, revision: target.revision }
  const edited = { ...saved, revision: 'r2' }
  const calls = []
  const pending = Promise.withResolvers()
  const arrangements = { question(request, { signal }) {
    calls.push({ request, signal })
    return calls.length === 1 ? pending.promise : Promise.resolve('답변')
  } }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  const draft = questionDrafts()
  chat.select(target, keeper)
  const live = chat.send(input.text)
  const [row] = chat.rows()
  draft(target, keeper, '')
  chat.select(null, keeper, undefined, saved)
  assert.equal(calls[0].signal.aborted, true)
  assert.equal(draft(null, keeper, '다음 질문', undefined, saved.project_id), '')
  await chat.retry(row)
  await chat.send(input.text)
  assert.equal(calls.length, 1)
  pending.resolve('늦은 응답')
  await live
  assert.deepEqual(chat.rows(), [])
  chat.select(target, keeper)
  assert.equal(chat.rows()[0].state, 'interrupted')
  await chat.retry(row)
  assert.equal(calls[1].request, calls[0].request)
  assert.equal(chat.rows()[0].reply, '답변')
  chat.select(null, keeper, undefined, saved)
  chat.select(null, keeper, undefined, edited)
  chat.select(target, keeper)
  assert.deepEqual(chat.rows(), [])
  assert.equal(draft({ ...target, ...edited }, keeper, ''), '다음 질문')
  draft(null, keeper, '다른 프로젝트에 숨길 글', undefined, saved.project_id)
  draft(null, keeper, '', undefined, 'another')
  assert.equal(draft(target, keeper, ''), '')
})

test('a follow-up quotes just the chosen answer, bound to its Keeper, saved song and passage', async () => {
  const requests = [], replies = ['먼저 다이내믹을 바꿔 보세요.\n박은 그대로 두세요.', '쉼표를 넣어 보세요.', '짧게 끊어 보세요.']
  const arrangements = { async question(request) { requests.push(request); return replies[requests.length - 1] } }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  chat.select(target, keeper)
  await chat.send('처음 두 박은?')
  const first = chat.rows()[0]
  await chat.send('끝 박은?')
  assert.equal(requests[1].previous, undefined)
  await chat.send('얼마나?', first)
  assert.deepEqual(requests[2].previous, { question: requests[0].text, answer: replies[0] })
  const body = questionBody(requests[2])
  assert.ok(body.message.endsWith(requests[2].text))
  assert.ok(body.message.includes(requests[0].text) && replies[0].split('\n').every(line => body.message.includes(line)))
  assert.ok(!body.message.includes(replies[1]))
  assert.deepEqual(body.surface_context.fields, { music_read_notes: target })
  assert.equal(body.turn_instructions, questionBody({ ...requests[2], previous: undefined }).turn_instructions)
  chat.select(target, 'another')
  await chat.send('다른 Keeper', first)
  chat.select({ ...target, start_tick: 0 }, keeper)
  await chat.send('다른 마디', first)
  chat.select({ ...target, revision: 'r2' }, keeper)
  await chat.send('다른 저장본', first)
  assert.equal(requests.length, 3)
})

test('revisiting a passage reconnects its request without leaking late replies to a follow-up or another Keeper', async () => {
  const attempts = []
  const arrangements = { question(request, options) {
    const result = Promise.withResolvers()
    attempts.push({ request, ...options, ...result })
    options.onAccepted()
    return result.promise
  } }
  const chat = sectionConversation({ arrangements, active: () => true }, () => {})
  chat.select(target, keeper)
  const first = chat.send(input.text)
  assert.equal(chat.rows().at(-1).state, 'waiting')
  await chat.send(input.text)
  assert.equal(attempts.length, 1)
  chat.select({ ...target, start_tick: range.endTick, end_tick: range.endTick * 2 }, keeper)
  assert.equal(attempts[0].signal.aborted, true)
  assert.deepEqual(chat.rows(), [])
  chat.select(target, keeper)
  assert.equal(chat.rows().at(-1).state, 'interrupted')
  const reconnect = chat.retry(chat.rows().at(-1))
  assert.deepEqual(attempts[1].request, attempts[0].request)
  attempts[1].resolve('답변')
  await reconnect
  attempts[0].resolve('늦은 응답')
  await first
  assert.equal(chat.rows().at(-1).reply, '답변')
  const followUp = chat.send('리듬은 유지할까요?')
  assert.notEqual(attempts[2].request.requestId, attempts[1].request.requestId)
  attempts[2].resolve('후속 답변')
  await followUp
  chat.select(target, 'another')
  assert.deepEqual(chat.rows(), [])
  chat.select(target, keeper)
  assert.deepEqual(chat.rows().map(row => row.reply), ['답변', '후속 답변'])
  chat.select({ ...target, revision: 'r2' }, keeper)
  assert.deepEqual(chat.rows(), [])
})
