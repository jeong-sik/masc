import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
// @ts-expect-error The separately installed browser ES module has no TypeScript declarations.
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (error: Error) => void
  const promise = new Promise<T>((ok, fail) => { resolve = ok; reject = fail })
  return { promise, resolve, reject }
}

const createPlayer = () => ({ play() {}, change() {}, move() {}, stop() {}, close() {} })

const clip = (id: string) => ({
  id, title: id, kind: 'audio', revision: 'r1', source: { name: id + '.wav' },
  audio: { sampleRate: 8000, channels: 1, frames: 2, peaks: [[0, 0], [0, 0]],
    edit: { startFrame: 0, endFrame: 2, gainDb: 0, fadeInFrames: 0, fadeOutFrames: 0 } },
})

describe('Music Studio workspace', () => {
  let unmount: (() => void) | undefined
  beforeEach(() => {
    // happy-dom provides HTMLOptionElement but does not expose the Option constructor.
    if (typeof Option === 'undefined') vi.stubGlobal('Option', function (text: string, value: string) {
      const option = document.createElement('option')
      option.text = text
      option.value = value
      return option
    })
  })
  afterEach(() => { unmount?.(); unmount = undefined; vi.unstubAllGlobals(); document.body.replaceChildren() })

  it('slides and trims a sample precisely, restoring the range when pointer capture is lost', async () => {
    const song = clip('sample')
    const remember = vi.fn()
    song.audio.frames = song.audio.edit.endFrame = 80000
    const command = vi.fn(async (request: { op: string; audioEdit?: typeof song.audio.edit }) => {
      switch (request.op) {
        case 'list': return { projects: [song] }
        case 'open': return song
        case 'waveform': return { ...request, peaks: song.audio.peaks }
        case 'save': return { ...song, revision: 'r2', audio: { ...song.audio, edit: request.audioEdit } }
        default: throw new Error('Unexpected command ' + request.op)
      }
    })
    const host = document.createElement('div')
    document.body.append(host)
    unmount = mountStudio(host, { command, createPlayer, project: song.id, signal: new AbortController().signal,
      recordDiagnostic: async () => {}, recall: () => undefined, remember })
    const field = (name: string) => host.querySelector<HTMLInputElement>('[data-a=' + name + ']')!
    await vi.waitFor(() => expect(field('from')?.valueAsNumber).toBe(0))
    const canvas = host.querySelector<HTMLCanvasElement>('[data-a=canvas]')!
    vi.spyOn(canvas, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 800, 220))
    Object.defineProperty(canvas, 'setPointerCapture', { value() {} })
    const pointer = (type: string, clientX: number, shiftKey = false, pointerId = 1) =>
      canvas.dispatchEvent(new PointerEvent(type, { clientX, shiftKey, pointerId, button: 0 }))
    const key = (key: string, shiftKey = false) =>
      canvas.dispatchEvent(new KeyboardEvent('keydown', { key, shiftKey, bubbles: true, cancelable: true }))
    const selection = () => [field('from').valueAsNumber, field('to').valueAsNumber]
    pointer('pointerdown', 100)
    pointer('pointermove', 300)
    pointer('pointerup', 400)
    expect(selection()).toEqual([10000, 40000])
    pointer('pointerdown', 200)
    pointer('pointerup', 200)
    pointer('pointerdown', 398)
    pointer('pointerup', 399)
    expect(selection()).toEqual([10000, 40000])
    pointer('pointerdown', 200, true)
    pointer('pointermove', 650)
    await vi.waitFor(() => expect(selection()).toEqual([50000, 80000]))
    pointer('lostpointercapture', 650, false, 2)
    expect(selection()).toEqual([50000, 80000])
    pointer('lostpointercapture', 650)
    expect(selection()).toEqual([10000, 40000])
    pointer('pointerdown', 400)
    pointer('pointermove', 550)
    key('Escape')
    pointer('pointerup', 550)
    expect(selection()).toEqual([10000, 40000])
    pointer('pointerdown', 200, true)
    pointer('pointerup', 650)
    key('ArrowLeft')
    key('ArrowLeft', true)
    expect(selection()).toEqual([49999, 79998])
    key('z')
    await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
      op: 'waveform', startFrame: 49999, endFrame: 79998,
    }), expect.anything()))
    expect(field('undo').disabled).toBe(true)
    field('trim').click()
    field('undo').click()
    expect(field('reset').disabled).toBe(true)
    field('redo').click()
    host.querySelector<HTMLButtonElement>('[data-el=save]')!.click()
    await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
      op: 'save', audioEdit: { ...song.audio.edit, startFrame: 49999, endFrame: 79998 },
    })))
    await vi.waitFor(() => expect(field('reset').disabled).toBe(false))
    key('z')
    pointer('pointerdown', 100)
    pointer('pointermove', 300)
    await vi.waitFor(() => expect(selection()).toEqual([10000, 30000]))
    unmount!()
    unmount = undefined
    expect(remember.mock.calls.at(-1)?.[1]?.viewport.selection).toEqual({ startFrame: 49999, endFrame: 79998 })
  })

  it('grants and revokes access on the selected song and discards a late list from another song', async () => {
    const a = clip('take-a'), b = clip('take-b')
    const stale = deferred<{ items: string[]; next_offset: null }>()
    const names = new Set(['existing-keeper'])
    const set = vi.fn(async (_id: string, name: string, enabled: boolean) => {
      if (enabled) names.add(name)
      else names.delete(name)
    })
    const list = vi.fn(async (id: string, _offset: number, _signal: AbortSignal) =>
      id === a.id ? stale.promise : { items: [...names], next_offset: null })
    const command = async (req: { op: string; id?: string }) =>
      req.op === 'list' ? { projects: [a, b] } : req.id === a.id ? a : b
    const host = document.createElement('div')
    document.body.append(host)
    unmount = mountStudio(host, { command, createPlayer, project: a.id, signal: new AbortController().signal,
      keeperAccess: { list, set }, recall: () => undefined, remember: vi.fn() })
    const menu = host.querySelector<HTMLDetailsElement>('[data-el=keeperMenu]')!
    const openMenu = () => {
      menu.open = true
      menu.dispatchEvent(new Event('toggle'))
    }
    // The first recording also loads the module that edits it.
    await vi.waitFor(() => expect(menu.hidden).toBe(false), { timeout: 10_000 })
    openMenu()
    await vi.waitFor(() => expect(list).toHaveBeenCalledWith(a.id, 0, expect.anything()))
    const library = host.querySelector<HTMLSelectElement>('[data-el=library]')!
    library.value = b.id
    library.dispatchEvent(new Event('change'))
    await vi.waitFor(() => expect(host.querySelector('[data-el=name]')?.textContent).toBe(b.title))
    expect(list.mock.calls[0]?.[2].aborted).toBe(true)
    openMenu()
    await vi.waitFor(() => expect(menu.querySelector('li')?.dataset.keeper).toBe('existing-keeper'))
    stale.resolve({ items: ['private-to-a'], next_offset: null })
    await Promise.resolve()
    const input = menu.querySelector('input')!
    input.value = 'music-sensei'
    menu.querySelector('form')!.dispatchEvent(new Event('submit', { cancelable: true }))
    await vi.waitFor(() => expect(menu.querySelector('[aria-label="music-sensei 권한 회수"]')).toBeTruthy())
    expect(set).toHaveBeenCalledWith(b.id, 'music-sensei', true)
    menu.querySelector<HTMLButtonElement>('[aria-label="music-sensei 권한 회수"]')!.click()
    await vi.waitFor(() => expect(menu.querySelector('[aria-label="music-sensei 권한 회수"]')).toBeNull())
    expect(set).toHaveBeenCalledWith(b.id, 'music-sensei', false)
    expect(menu.querySelector('li')?.dataset.keeper).toBe('existing-keeper')
    expect(menu.textContent).not.toContain('private-to-a')
  })

  it('projects a paused WAV playhead onto the visible source frame range', async () => {
    let currentTime = 0
    vi.stubGlobal('AudioContext', class {
      state = 'suspended'
      get currentTime() { return currentTime }
      async resume() { this.state = 'running' }
      async suspend() { this.state = 'suspended' }
      async close() { this.state = 'closed' }
      async decodeAudioData() { return {} }
      createBufferSource() { return { connect() {}, start() {}, stop() {}, disconnect() {} } }
    })
    const song = clip('paused')
    song.audio.frames = song.audio.edit.endFrame = 80000
    const command = async (request: { op: string; startFrame?: number; endFrame?: number }) => {
      switch (request.op) {
        case 'list': return { projects: [song] }
        case 'open': return song
        case 'export': return { data: 'AA==' }
        case 'waveform': return { ...request, peaks: song.audio.peaks }
        default: throw new Error('Unexpected command')
      }
    }
    const host = document.createElement('div')
    document.body.append(host)
    unmount = mountStudio(host, { command, createPlayer, project: song.id, signal: new AbortController().signal,
      recall: () => undefined, remember: vi.fn() })
    const field = <T extends HTMLElement>(key: string) => host.querySelector<T>('[data-a=' + key + ']')!
    await vi.waitFor(() => expect(field('play')).toBeTruthy())
    field('play').click()
    await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
    currentTime = 3
    field('play').click()
    await vi.waitFor(() => expect(field('play').textContent).toBe('계속 재생'))
    const selectFrom = (frame: number) => {
      field<HTMLInputElement>('from').value = String(frame)
      field('from').dispatchEvent(new Event('change'))
      field('zoom').click()
    }
    selectFrom(40000)
    expect(field('head').hidden).toBe(true)
    expect(field('position').textContent).toBe('0:03.000')
    field('fit').click()
    expect(field('head').hidden).toBe(false)
    expect(field('head').style.left).toBe('30%')
    selectFrom(10000)
    expect(field('head').style.left).toBe('20%')
  })

  it('lets a local file supersede the initial open and a newer list supersede a pending list', async () => {
    const firstList = deferred<{ projects: { id: string; title: string }[] }>()
    const updatedList = deferred<{ projects: { id: string; title: string }[] }>()
    const firstOpen = deferred<ReturnType<typeof clip>>()
    const lists = [firstList, updatedList]
    const command = vi.fn((request: { op: string }, _signal?: AbortSignal) => {
      if (request.op === 'list') return lists.shift()!.promise
      if (request.op === 'open') return firstOpen.promise
      if (request.op === 'import') return Promise.resolve(clip('scratch'))
      throw new Error('Unexpected command')
    })
    const host = document.createElement('div')
    document.body.append(host)
    const wav = 'UklGRigAAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YQQAAAAAAAAA'
    unmount = mountStudio(host, { command, createPlayer, signal: new AbortController().signal, project: 'linked',
      recall: () => undefined, remember: vi.fn(), encode: (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes)) })
    const field = <T extends HTMLElement>(key: string) => host.querySelector<T>('[data-el=' + key + ']')!
    expect(command.mock.calls.map(([request]) => request.op)).toEqual(['list', 'open'])
    expect(field<HTMLButtonElement>('import').disabled).toBe(false)
    expect(field('recentStatus').hidden).toBe(false)
    const input = field<HTMLInputElement>('file')
    const chooser = vi.spyOn(input, 'click').mockImplementation(() => {})
    field('import').click()
    expect(chooser).toHaveBeenCalledOnce()
    expect(command.mock.calls[1]![1]?.aborted).toBe(false)
    const file = new File([Uint8Array.from(atob(wav), c => c.charCodeAt(0))], 'scratch.wav')
    Object.defineProperty(input, 'files', { value: [file], configurable: true })
    input.dispatchEvent(new Event('change'))
    expect(command.mock.calls[1]![1]?.aborted).toBe(true)
    await vi.waitFor(() => expect(field('name').textContent).toBe('scratch'))
    expect(command.mock.calls.map(([request]) => request)).toContainEqual({ op: 'import', name: 'scratch.wav', data: wav })
    expect(field('audio').hidden).toBe(false)
    expect(field<HTMLButtonElement>('import').disabled).toBe(false)
    expect(command.mock.calls[0]![1]?.aborted).toBe(true)
    updatedList.resolve({ projects: [{id: 'scratch', title: 'New reading'}] })
    await vi.waitFor(() => expect(field('recent').textContent).toBe('New reading'))
    firstList.resolve({ projects: [{id: 'old', title: 'Stale reading'}] })
    firstOpen.resolve(clip('linked'))
    await Promise.resolve()
    expect(field('name').textContent).toBe('scratch')
    expect(field('recent').textContent).toBe('New reading')
  })

  it('preserves a remembered open when the native picker is cancelled, and isolates list errors and teardown', async () => {
    const firstList = deferred<{ projects: never[] }>(), retry = deferred<{ projects: never[] }>()
    const remembered = deferred<ReturnType<typeof clip>>()
    const lists = [firstList, retry]
    const command = vi.fn((request: { op: string }, _signal?: AbortSignal) =>
      request.op === 'list' ? lists.shift()!.promise : remembered.promise)
    const host = document.createElement('div')
    document.body.append(host)
    unmount = mountStudio(host, { command, createPlayer, lastProject: 'remembered', signal: new AbortController().signal,
      recall: () => undefined, remember: vi.fn() })
    const input = host.querySelector<HTMLInputElement>('[data-el=file]')!
    const chooser = vi.spyOn(input, 'click').mockImplementation(() => {})
    host.querySelector<HTMLButtonElement>('[data-el=import]')!.click()
    expect(chooser).toHaveBeenCalledOnce()
    input.dispatchEvent(new Event('cancel', { bubbles: true }))
    expect(command.mock.calls[1]![1]?.aborted).toBe(false)
    remembered.resolve(clip('remembered'))
    await vi.waitFor(() => expect(host.querySelector('[data-el=name]')?.textContent).toBe('remembered'))
    firstList.reject(new Error('Offline'))
    await vi.waitFor(() => expect(host.querySelector('[data-el=libraryStatus]')?.textContent).toContain('Offline'))
    expect(host.querySelector<HTMLButtonElement>('[data-el=import]')?.disabled).toBe(false)
    expect(host.querySelector('[data-el=message]')?.textContent).toBe('')
    host.querySelector<HTMLButtonElement>('[data-el=refreshLibrary]')!.click()
    unmount!()
    unmount = undefined
    expect(command.mock.calls.at(-1)?.[1]?.aborted).toBe(true)
    retry.resolve({ projects: [] })
    await Promise.resolve()
    expect(host.childElementCount).toBe(0)
  })
})
