import { crc32 } from 'node:zlib'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { DraftFrames, readFrame, verifiedPng, type ReadFrame } from './addon-workshop-frames'
import type { QuestionTarget } from './addon-workshop-request'
import type { Scan } from './addon-workshop-evidence'

const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
const key = '431ced6916a2a21a156e38701afe55bbd7f88969fbbfc56d7fe099d47f265460'
const source = { viewport: '1x1', side: 'previous', key } as const
const checks = { schema: 'masc.lane.workshop-checks.v1', draft: true, models: false, revision: 'a'.repeat(64) } as const
const receipt = { ...source, run: 'case', revision: checks.revision, schema: checks.schema, media_type: 'image/png', data: png }
const scan: Scan = { source: 'b'.repeat(64), steps: 1, ok: true, faults: 0, spread: null, frames: { '1x1': key } }
const report = { previous: scan, current: { ...scan, source: 'c'.repeat(64) }, changes: [] }
beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('verifies both the viewport and content before displaying data from a private source', async () => {
  expect(await verifiedPng(png, source)).toBe('data:image/png;base64,' + png)
  expect(await verifiedPng(png, { ...source, key: 'a'.repeat(64) })).toBeNull()
  expect(await verifiedPng(png, { ...source, viewport: '10x10' })).toBeNull()
  expect(await verifiedPng('https://example.invalid/a.png', source)).toBeNull()
  expect(await verifiedPng(png + 'error', source)).toBeNull()
})

it('bounds the encoded frame before decoding and checks the PNG before hashing', async () => {
  const decode = vi.spyOn(globalThis, 'atob')
  const digest = vi.spyOn(crypto.subtle, 'digest')
  expect(await verifiedPng(png.padEnd(4 * 1024 * 1024 + 4, 'A'), source)).toBeNull()
  expect(decode.mock.calls.length).toBe(0)

  for (const [width, height] of [[4097, 1], [1, 4097], [4096, 1025], [0, 1]] as const) {
    const raw = Buffer.from(png, 'base64')
    raw.writeUInt32BE(width, 16)
    raw.writeUInt32BE(height, 20)
    raw.writeUInt32BE(crc32(raw.subarray(12, 29)), 29)
    expect(await verifiedPng(raw.toString('base64'), { ...source, viewport: width + 'x' + height })).toBeNull()
  }
  const raw = Buffer.from(png, 'base64')
  const header = raw.subarray(0, 33), end = raw.subarray(-12)
  const corrupt = Buffer.from(raw)
  corrupt.writeUInt32BE(0, 8) // Missing IHDR payload despite plausible dimensions at the usual offsets.
  const animation = Buffer.alloc(20)
  animation.writeUInt32BE(8, 0)
  animation.write('acTL', 4)
  animation.writeUInt32BE(2, 8)
  animation.writeUInt32BE(crc32(animation.subarray(4, 16)), 16)
  for (const invalid of [corrupt, Buffer.concat([header, animation, raw.subarray(33)]),
    raw.subarray(0, -1), Buffer.concat([header, end]),
    Buffer.concat([header, raw.subarray(8)]), Buffer.concat([raw, end])]) {
    expect(await verifiedPng(invalid.toString('base64'), source)).toBeNull()
  }
  expect(digest).not.toHaveBeenCalled()
})

it('keeps the valid side available to enlarge when the other frame is unusable', async () => {
  const read: ReadFrame = item => verifiedPng(item.side === 'previous' ? png.slice(0, -4) : png, item)
  render(html`<${DraftFrames} viewport="1x1" report=${report} read=${read} />`)
  fireEvent.click(screen.getByRole('button', { name: '검사 화면 비교' }))
  expect(await screen.findByText(/이전 · 1 × 1 화면을 확인하지 못했습니다/)).toBeTruthy()
  expect(screen.getByRole('button', { name: '최근 · 1 × 1 확대' })).toBeTruthy()
  expect(screen.getAllByRole('img')).toHaveLength(1)
})

it('compares the same viewport locally, preserves the selected side and falls back on image error', async () => {
  const read = vi.fn<ReadFrame>(async () => 'data:image/png;base64,' + png)
  const { container } = render(html`<${DraftFrames} viewport="1x1" report=${report} read=${read} />`)
  fireEvent.click(screen.getByRole('button', { name: '검사 화면 비교' }))
  const open = await screen.findByRole('button', { name: '이전 · 1 × 1 확대' })
  const dialog = container.querySelector('dialog')!
  dialog.showModal = () => { dialog.open = true }
  dialog.close = () => { dialog.open = false }
  fireEvent.click(open)
  const click = (name: string) => fireEvent.click(screen.getByRole('button', { name }))
  click('원본 크기')
  click('최근')
  expect(screen.getByRole('group', { name: '정지 화면' }).tabIndex).toBe(0)
  click('겹쳐 보기')
  const slider = screen.getByRole('slider', { name: '이전과 최근 화면의 경계' })
  const older = dialog.querySelector<HTMLImageElement>('img.wc-earlier')!
  const recent = dialog.querySelector<HTMLImageElement>('.wc-photo img:not(.wc-earlier)')!
  for (const boundary of [0, 100, 23]) {
    fireEvent.change(slider, { target: { value: String(boundary) } })
    expect(slider.getAttribute('aria-valuetext')).toBe(`이전 ${boundary}%, 최근 ${100 - boundary}%`)
    expect(older.style.clipPath).toBe(`inset(0 ${100 - boundary}% 0 0)`)
    expect(recent.style.clipPath).toBe(`inset(0 0 0 ${boundary}%)`)
  }
  fireEvent.error(older)
  expect(recent.style.clipPath).toBe('')
  expect(screen.queryByRole('slider')).toBeNull()
  expect(screen.queryByRole('button', { name: '겹쳐 보기' })).toBeNull()
  expect(screen.getByRole('button', { name: '최근' }).getAttribute('aria-pressed')).toBe('true')
  expect(read).toHaveBeenCalledTimes(2)
  click('닫기')
  expect(dialog.open).toBe(false)
})

it('keeps approval shortcuts inside the open viewer and leaves native range and escape defaults enabled', async () => {
  const read: ReadFrame = async () => 'data:image/png;base64,' + png
  const { container } = render(html`<${DraftFrames} viewport="1x1" report=${report} read=${read} />`)
  fireEvent.click(screen.getByRole('button', { name: '검사 화면 비교' }))
  const open = await screen.findByRole('button', { name: '최근 · 1 × 1 확대' })
  const dialog = container.querySelector('dialog')!
  dialog.showModal = () => { dialog.open = true }
  dialog.close = () => { dialog.open = false }
  fireEvent.click(open)
  const overlay = screen.getByRole('button', { name: '겹쳐 보기' })
  const heard = vi.fn()
  window.addEventListener('keydown', heard)
  try {
    for (const key of ['y', 'n']) fireEvent.keyDown(overlay, { key })
    fireEvent.click(overlay)
    const slider = screen.getByRole('slider')
    for (const code of ['KeyY', 'KeyN', 'KeyJ']) fireEvent.keyDown(slider, { altKey: true, code })
    for (const key of ['ArrowLeft', 'ArrowRight', 'Escape']) expect(fireEvent.keyDown(slider, { key })).toBe(true)
    expect(heard).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: '닫기' }))
    fireEvent.keyDown(open, { key: 'y' })
    expect(heard).toHaveBeenCalledTimes(1)
  } finally {
    window.removeEventListener('keydown', heard)
  }
})

it('loads only when requested and aborts each private read on collapse', async () => {
  const read = vi.fn<ReadFrame>(async () => 'data:image/png;base64,' + png)
  render(html`<${DraftFrames} viewport="1x1" report=${report} read=${read} />`)
  expect(read).not.toHaveBeenCalled()
  fireEvent.click(screen.getByRole('button', { name: '검사 화면 비교' }))
  expect(await screen.findAllByRole('img')).toHaveLength(2)
  expect(read.mock.calls.map(([request]) => request.side)).toEqual(['previous', 'current'])
  fireEvent.error(screen.getByRole('img', { name: '최근 · 1 × 1 정지 화면' }))
  expect(screen.getByRole('button', { name: '이전 · 1 × 1 확대' })).toBeTruthy()
  expect(screen.getAllByRole('img')).toHaveLength(1)
  fireEvent.click(screen.getByRole('button', { name: '검사 화면 접기' }))
  expect(read.mock.calls.every(([,signal]) => signal.aborted)).toBe(true)
  expect(screen.queryAllByRole('img')).toHaveLength(0)
})

it('binds frame requests to the run, installation and report, with no caller-provided paths', async () => {
  const target = { epoch: sessionEpoch.peek(), instance: { instance_id: 'worker', incarnation: 'here' } } as QuestionTarget
  let fields: Record<string, unknown> = {}
  const fetch = vi.fn(async (_url: string, _req: RequestInit) =>
    Response.json({ status: 'confirmed', result: { ...receipt, ...fields } }))
  vi.stubGlobal('fetch', fetch)
  const get = readFrame(target, 'case', checks)
  const session = new AbortController()
  expect(await get(source, session.signal)).toBe('data:image/png;base64,' + png)
  expect(JSON.parse(String(fetch.mock.calls[0]![1].body))).toEqual({
    instance_id: 'worker', expected_incarnation: 'here', mode: 'invoke', arguments: {
      tool: 'workshop_checks_v1', arguments: { operation: 'frame', side: 'previous', viewport: '1x1',
        run: 'case', expected_revision: checks.revision },
    },
  })
  for (fields of [{ run: 'other' }, { schema: 'other' }, { side: 'current' }, { viewport: '2x1' },
    { revision: 'b'.repeat(64) }, { key: '0'.repeat(64) }, { media_type: 'image/svg+xml' }]) {
    expect(await get(source, session.signal)).toBeNull()
  }
  const calls = fetch.mock.calls.length
  session.abort()
  expect(await get(source, session.signal)).toBeNull()
  expect(fetch.mock.calls.length).toBe(calls)
})
