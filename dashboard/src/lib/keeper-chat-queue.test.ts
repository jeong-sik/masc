import { describe, expect, it } from 'vitest'
import { decodeQueuedChatOperationPage, readQueuedChatOperations } from './keeper-chat-queue'
import { err, ok, type Result } from './result'

interface Entry {
  readonly operationId: string
  readonly sequence: string
}

const entry = (sequence: string, operationId = `op-${sequence}`): Entry => ({ operationId, sequence })

const page = (operations: readonly Entry[]) => ({
  schema: 'masc.keeper_chat_operations.list.v1',
  state: 'Queued',
  operations,
})

function decodeEntry(row: unknown): Entry {
  if (
    typeof row !== 'object' || row === null
    || !('operationId' in row) || typeof row.operationId !== 'string'
    || !('sequence' in row) || typeof row.sequence !== 'string'
  ) {
    throw new Error('row is not a queue entry')
  }
  return { operationId: row.operationId, sequence: row.sequence }
}

describe('decodeQueuedChatOperationPage', () => {
  it('accepts a sequence one past a cursor that Number cannot tell apart from it', () => {
    // 2^53 and 2^53 + 1 are the same Number, so a numeric comparison would call this page stale.
    expect(decodeQueuedChatOperationPage(page([entry('9007199254740993')]), '9007199254740992', decodeEntry))
      .toEqual([entry('9007199254740993')])
  })

  it('refuses a page that does not advance past the cursor it was asked from', () => {
    expect(() => decodeQueuedChatOperationPage(page([entry('7')]), '7', decodeEntry))
      .toThrow('did not advance')
  })

  it('refuses a page whose rows do not advance among themselves', () => {
    expect(() => decodeQueuedChatOperationPage(page([entry('8'), entry('7')]), undefined, decodeEntry))
      .toThrow('did not advance')
  })

  it('requires a canonical int64 position on the first row and on an empty continuation', () => {
    for (const seq of ['00', ' 1', '1 ', '-0', '+1', '0x10', '9223372036854775808']) {
      expect(() => decodeQueuedChatOperationPage(page([entry(seq)]), undefined, decodeEntry)).toThrow(/sequence/)
      expect(() => decodeQueuedChatOperationPage(page([]), seq, decodeEntry)).toThrow(/cursor/)
    }
    const bounds = [entry('0'), entry('9223372036854775807')]
    expect(decodeQueuedChatOperationPage(page(bounds), undefined, decodeEntry)).toEqual(bounds)
  })

  it('refuses a response that is not the queued operation list', () => {
    const queued = page([entry('1')])
    expect(() => decodeQueuedChatOperationPage({ ...queued, schema: 'masc.keeper_chat_operation.v1' }, undefined, decodeEntry))
      .toThrow('invalid contract')
    expect(() => decodeQueuedChatOperationPage({ ...queued, state: 'Running' }, undefined, decodeEntry))
      .toThrow('invalid contract')
  })
})

describe('readQueuedChatOperations', () => {
  it('keeps a moved operation once, at its new position, and pages on by the last sequence as text', async () => {
    const pages: readonly (readonly Entry[])[] = [
      [entry('9007199254740992', 'moved'), entry('9007199254740993')],
      [entry('9007199254740994', 'moved')],
      [],
    ]
    const cursors: (string | undefined)[] = []
    const readPage = (cursor: string | undefined): Promise<Result<Entry[], string>> => {
      const next = pages[cursors.length]
      cursors.push(cursor)
      return Promise.resolve(next === undefined ? err('read past the last page') : ok([...next]))
    }

    await expect(readQueuedChatOperations(readPage)).resolves.toEqual(
      ok([entry('9007199254740993'), entry('9007199254740994', 'moved')]),
    )
    expect(cursors).toEqual([undefined, '9007199254740993', '9007199254740994'])
  })

  it('returns a failed page as the result, without the rows read before it', async () => {
    const cursors: (string | undefined)[] = []
    const readPage = (cursor: string | undefined): Promise<Result<Entry[], string>> => {
      cursors.push(cursor)
      return Promise.resolve(cursor === undefined ? ok([entry('7')]) : err('queue unavailable'))
    }

    await expect(readQueuedChatOperations(readPage)).resolves.toEqual(err('queue unavailable'))
    expect(cursors).toEqual([undefined, '7'])
  })
})
