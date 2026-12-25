import { afterEach, describe, expect, it, vi } from 'vitest'
import rosterQuery from '../__generated__/KeeperRosterRelayQuery.graphql'
import { err, ok, type Result } from '../lib/result'
import { bumpSessionEpoch, resetAuthStateForTests } from './auth'
import { documentIdOf, sendDocument, type GraphqlDocument } from './graphql-document'
import type { ApiError } from './transport'

const bundleHash = 'b'.repeat(64)

// Hive's persistedDocumentHash (usage report JSON schema, quoted in RFC
// the-registry-knows-who-reads-each-field §3.5 「보내기」).
const HIVE_DOCUMENT_ID = /^[a-zA-Z0-9_-]{1,64}~[a-zA-Z0-9._-]{1,64}~([A-Za-z]|[0-9]|_){1,128}$/

const ID: GraphqlDocument = { kind: 'id', documentId: 'app~v~h' }
const TEXT: GraphqlDocument = { kind: 'text', text: 'query Q { a }' }

type Answer = Result<string, ApiError>

function failed(status: number | null): Answer {
  return err({ kind: 'server', status, code: null, message: 'm', retryable: false })
}

/** Answers the calls in order and keeps what each was asked to send. */
function answering(...answers: readonly Answer[]) {
  const sent: GraphqlDocument[] = []
  const send = vi.fn((document: GraphqlDocument): Promise<Answer> => {
    const answer = answers[sent.length]
    sent.push(document)
    if (answer === undefined) throw new Error('one request more than the test answers')
    return Promise.resolve(answer)
  })
  return { sent, send }
}

afterEach(() => {
  resetAuthStateForTests()
})

describe('documentIdOf', () => {
  it('names the operation inside its bundle, in the form Hive takes', () => {
    const id = documentIdOf(rosterQuery.params, bundleHash)
    expect(id).toBe(`masc-dashboard~${bundleHash}~${rosterQuery.params.id}`)
    expect(id).toMatch(HIVE_DOCUMENT_ID)
  })

  it('has no id without a bundle', () => {
    expect(documentIdOf(rosterQuery.params, null)).toBeNull()
  })
})

describe('sendDocument', () => {
  it('sends the id alone when the server knows it', async () => {
    const { sent, send } = answering(ok('data'))
    expect(await sendDocument('app~v~h', TEXT.text, send)).toEqual(ok('data'))
    expect(sent).toEqual([ID])
  })

  // Relay preloads a query while it renders; a later send would miss that.
  it('sends the id before it returns', async () => {
    const { sent, send } = answering(ok('data'))
    const answer = sendDocument('app~v~h', TEXT.text, send)
    expect(sent).toEqual([ID])
    await answer
  })

  it('sends the text after a 400, and its answer is the answer', async () => {
    const { sent, send } = answering(failed(400), ok('data'))
    expect(await sendDocument('app~v~h', TEXT.text, send)).toEqual(ok('data'))
    expect(sent).toEqual([ID, TEXT])
  })

  // Any of these may come after the server ran the request.
  it.each([null, 200, 403, 500, 503])('sends nothing after a failure with status %s', async (status) => {
    const { sent, send } = answering(failed(status))
    expect(await sendDocument('app~v~h', TEXT.text, send)).toEqual(failed(status))
    expect(sent).toEqual([ID])
  })

  it('sends nothing more once the session has changed', async () => {
    const { sent, send } = answering(failed(400))
    const answer = sendDocument('app~v~h', TEXT.text, send)
    bumpSessionEpoch()
    expect(await answer).toEqual(failed(400))
    expect(sent).toEqual([ID])
  })

  it('sends the text once when there is no id', async () => {
    const { sent, send } = answering(failed(400))
    expect(await sendDocument(null, TEXT.text, send)).toEqual(failed(400))
    expect(sent).toEqual([TEXT])
  })
})
