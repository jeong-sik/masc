import { createHash } from 'node:crypto'
import { describe, expect, it } from 'vitest'
import { buildGoogleFormsExample } from './patchbay-google-forms'

// Runs the generated script against stand-ins for the Google services it
// calls, the way one person would run it for one form.
interface Sent { readonly url: string; readonly authorization: string; readonly payload: string; readonly delivery: string }
interface FakeItem { readonly title: string; readonly type?: string; readonly rows?: readonly string[] }
interface FakeAnswer { readonly question: string; readonly answer: string | readonly (string | readonly string[])[] }
interface FakeTrigger { readonly handler: string; readonly getHandlerFunction: () => string }

const URL_ = 'https://hooks.example/api/v1/lane-webhooks/webhook/google-forms'
const RESPONDENT = 'resident@example.com'
const FORM_ID = 'the-form-id'
const ItemType = {
  TEXT: 'TEXT', GRID: 'GRID', CHECKBOX_GRID: 'CHECKBOX_GRID',
  SECTION_HEADER: 'SECTION_HEADER', PAGE_BREAK: 'PAGE_BREAK', IMAGE: 'IMAGE', VIDEO: 'VIDEO',
}

function form(code: string, items: readonly FakeItem[]) {
  const sent: Sent[] = []
  const triggers: FakeTrigger[] = []
  const trigger = (handler: string): FakeTrigger => ({ handler, getHandlerFunction: () => handler })
  // Google converts an item only to the type it has.
  const gridOf = (item: FakeItem, type: string) => () => {
    if (item.type !== type) throw new Error(`${item.title} is not a ${type}`)
    return { getRows: () => item.rows ?? [] }
  }
  const itemOf = (item: FakeItem) => ({
    getTitle: () => item.title,
    getType: () => item.type ?? ItemType.TEXT,
    asGridItem: gridOf(item, ItemType.GRID),
    asCheckboxGridItem: gridOf(item, ItemType.CHECKBOX_GRID),
  })
  const source = {
    getId: () => FORM_ID,
    getTitle: () => '민원 접수',
    getItems: () => items.map(itemOf),
  }
  const services = {
    UrlFetchApp: {
      fetch: (url: string, options: { headers: { Authorization: string; 'Idempotency-Key': string }; payload: string }) => {
        sent.push({ url, authorization: options.headers.Authorization, payload: options.payload,
          delivery: options.headers['Idempotency-Key'] })
      },
    },
    Utilities: {
      DigestAlgorithm: { SHA_256: 'sha256' },
      computeDigest: (algorithm: string, text: string) => [...createHash(algorithm).update(text).digest()],
      base64EncodeWebSafe: (bytes: readonly number[]) => Buffer.from(bytes).toString('base64url'),
    },
    FormApp: { ItemType, getActiveForm: () => source },
    ScriptApp: {
      getProjectTriggers: () => [...triggers],
      deleteTrigger: (removed: FakeTrigger) => { triggers.splice(triggers.indexOf(removed), 1) },
      newTrigger: (handler: string) => ({
        forForm: (target: typeof source) => {
          expect(target).toBe(source)
          return { onFormSubmit: () => ({ create: () => { triggers.push(trigger(handler)) } }) }
        },
      }),
    },
  }
  const names = Object.keys(services) as (keyof typeof services)[]
  const run = new Function(...names, `${code}
return { onFormAnswered, installTriggers }`)
  const script = run(...names.map(name => services[name])) as {
    onFormAnswered: (e: unknown) => void
    installTriggers: () => void
  }
  const submit = (id: string, at: string, answers: readonly FakeAnswer[]) => script.onFormAnswered({
    source,
    response: {
      getId: () => id,
      getTimestamp: () => new Date(at),
      getRespondentEmail: () => RESPONDENT,
      getItemResponses: () => answers.map(a => ({
        getItem: () => itemOf(items.find(item => item.title === a.question) ?? { title: a.question }),
        getResponse: () => a.answer,
      })),
    },
  })
  const bodies = () => sent.map(s => JSON.parse(s.payload) as { id: string; kind: string; detail: Record<string, unknown> })
  return { script, sent, bodies, submit, triggers, trigger }
}

const sending = (titles: readonly string[]) =>
  buildGoogleFormsExample(URL_, 'secret').replace('const SEND_QUESTIONS = [];', `const SEND_QUESTIONS = ${JSON.stringify(titles)};`)

describe('the script a Google Form runs', () => {
  const NOON = '2026-12-26T03:00:00.000Z'
  const questions = [{ title: '이름' }, { title: '무슨 일인가요' }, { title: '원하는 시간' }]
  const answers = [
    { question: '이름', answer: '홍길동' },
    { question: '무슨 일인가요', answer: '가로등이 꺼졌어요' },
    { question: '원하는 시간', answer: ['오전', '저녁'] },
  ]

  it('sends the listed questions of one answer to the address with the token', () => {
    const { sent, bodies, submit } = form(sending(['무슨 일인가요', '원하는 시간']), questions)
    submit('r1', NOON, answers)
    expect(sent).toHaveLength(1)
    expect(sent[0]).toMatchObject({ url: URL_, authorization: 'Bearer secret' })
    expect(sent.map(s => s.delivery)).toEqual(bodies().map(body => body.id))
    expect(bodies()[0]).toMatchObject({
      kind: 'form_answered',
      detail: {
        form: '민원 접수',
        submitted_at: NOON,
        answers: [
          { question: '무슨 일인가요', answer: '가로등이 꺼졌어요' },
          { question: '원하는 시간', answer: ['오전', '저녁'] },
        ],
      },
    })
  })

  it('keeps everything else about the person in the form', () => {
    // 「연락처」 was added after the list was written.
    const { sent, submit } = form(sending(['무슨 일인가요']), [...questions, { title: '연락처' }])
    submit('the-response-id', NOON, [...answers, { question: '연락처', answer: '010-0000-0000' }])
    for (const held of ['홍길동', '010-0000-0000', RESPONDENT, 'the-response-id', FORM_ID]) {
      expect(sent[0]?.payload).not.toContain(held)
    }
  })

  it('sends the same bytes for the same answer, and a new id for a later submission of it', () => {
    const { sent, bodies, submit } = form(sending(['이름']), questions)
    submit('r1', NOON, answers)
    submit('r1', NOON, answers)
    expect(sent[1]?.payload).toBe(sent[0]?.payload)
    submit('r1', '2026-12-26T04:00:00.000Z', [{ question: '이름', answer: '임꺽정' }])
    submit('r2', NOON, answers)
    const [first, , later, another] = bodies()
    expect(new Set([first?.id, later?.id, another?.id]).size).toBe(3)
    expect(later?.detail.response_key).toBe(first?.detail.response_key)
    expect(another?.detail.response_key).not.toBe(first?.detail.response_key)
  })

  it('names each row of a grid beside its answer', () => {
    const { bodies, submit } = form(sending(['가능한 시간', '필요한 것']), [
      { title: '가능한 시간', type: ItemType.GRID, rows: ['월', '화', '수'] },
      { title: '필요한 것', type: ItemType.CHECKBOX_GRID, rows: ['거실', '부엌'] },
    ])
    submit('r1', NOON, [
      { question: '가능한 시간', answer: ['오전', '', '오후'] },
      { question: '필요한 것', answer: [['전등', '벽지'], ''] },
    ])
    expect(bodies()[0]?.detail.answers).toEqual([
      { question: '가능한 시간', answer: [{ row: '월', answer: '오전' }, { row: '화', answer: '' }, { row: '수', answer: '오후' }] },
      { question: '필요한 것', answer: [{ row: '거실', answer: ['전등', '벽지'] }, { row: '부엌', answer: '' }] },
    ])
  })

  it('sends nothing while a listed question is not on the form', () => {
    const renamed = [{ title: '이름', type: ItemType.SECTION_HEADER }, { title: '성함' }, { title: '무슨 일인가요' }]
    const { script, sent, submit, triggers } = form(sending(['이름', '무슨 일인가요']), renamed)
    expect(() => submit('r1', NOON, answers)).toThrow('이름')
    expect(() => script.installTriggers()).toThrow('이름')
    expect(sent).toHaveLength(0)
    expect(triggers).toHaveLength(0)
  })

  it('tells the questions of the form to a person who has listed none yet', () => {
    const { script, sent, submit, triggers } = form(sending([]), [{ title: '1부', type: ItemType.PAGE_BREAK }, ...questions])
    expect(() => script.installTriggers()).toThrow(JSON.stringify(questions.map(question => question.title)))
    expect(() => submit('r1', NOON, answers)).toThrow()
    expect(sent).toHaveLength(0)
    expect(triggers).toHaveLength(0)
  })

  it('leaves one trigger however often installTriggers runs, and keeps the project\'s other triggers', () => {
    const { script, triggers, trigger } = form(sending(['이름']), questions)
    triggers.push(trigger('somethingElse'))
    script.installTriggers()
    script.installTriggers()
    expect(triggers.map(t => t.handler).sort()).toEqual(['onFormAnswered', 'somethingElse'])
  })
})
