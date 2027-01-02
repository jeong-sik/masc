import { useSignal } from '@preact/signals-react'
import { html } from '../../lib/html'
import {
  useCallback, useEffect, useRef, useState,
  type KeyboardEvent as ReactKeyboardEvent, type MouseEvent as ReactMouseEvent, type PointerEvent as ReactPointerEvent,
} from 'react'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { getObserverSseInstanceId, observerSseInstanceId, subscribeObserverFrames } from '../../core/observer'
import { apiGet, apiMutate, apiReadOnce } from '../../core/transport'
import { formatTimeHms } from '../../lib/format-time'
import { isObserverInstance, OBSERVER_INSTANCE_HEADER, readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import {
  decodeActionFeed, decodeMachineSound, decodeSeat, isSeatChange, readWav, screenFit, seatLine, SHOWN_ACTIONS,
  wavChannel, type ActionFeed, type MachineSound, type Seat, type WavClip,
} from './machine-spectator-facts'
import { buttonsDown, decodePadLayout, type PadButton, type PadLayout, type PadPress } from './machine-gamepad'
import type { Hand, KeyMove } from './machine-held-keys'
import { controllerReleased, holdReleaseResult, pressResult, newKeyboard, type Modifier, type TypedMove } from './machine-keyboard'
import { isRecord } from '../../lib/type-guards'
import { randomUuid } from '../../lib/uuid'

export const machineStreamSources = [
  { id: 'dos', label: 'DOS', addonId: 'dos-machine', captureKind: 'dos_capture' },
  { id: 'msx', label: 'MSX', addonId: 'msx-machine', captureKind: 'msx_capture' },
] as const

export type MachineStreamSource = typeof machineStreamSources[number]

type DisplayedFrame = 'empty' | 'live' | 'retained'

// The change count and incarnation a frame was published under.
type Mark = { readonly count: number; readonly incarnation: string }

type Frame =
  | { readonly kind: 'no_machine'; readonly feed: ActionFeed }
  | {
    readonly kind: 'changed'; readonly feed: ActionFeed; readonly mark: Mark; readonly sound: MachineSound
    // Whether the program watches keys go down and up; null when the machine does not say.
    readonly watchesKeys: boolean | null
  }

// A frame event names the screen's PNG blob and size; it carries no pixels.
function decodeFrame(value: unknown, source: MachineStreamSource): Frame {
  if (isRecord(value) && value.source_kind === source.captureKind) {
    // The feed outlives an eject, so the watcher still sees who ejected.
    if (value.state === 'no_machine') return { kind: value.state, feed: decodeActionFeed(value.activity) }
    const { state, change_count: count, incarnation, screen, watches_keys: watches } = value
    if (state === 'changed' && typeof count === 'number' && Number.isSafeInteger(count) && count >= 0
      && typeof incarnation === 'string' && incarnation.length > 0 && isRecord(screen)
      && screen.format === 'png' && isRecord(screen.png)) {
      return {
        kind: state, feed: decodeActionFeed(value.activity), mark: { count, incarnation },
        sound: decodeMachineSound(value.sound), watchesKeys: typeof watches === 'boolean' ? watches : null,
      }
    }
  }
  throw new Error('머신 화면 응답을 읽을 수 없습니다.')
}

const machineScreenPath = '/api/v1/lane-addons/live/screen.png?source_kind='

// The screen route answers the machine's current screen as image/png (#49804).
// It can be newer than the frame event that prompted the read; that picture
// is drawn as it is, and its own event follows.
async function readPicture(source: MachineStreamSource, signal: AbortSignal): Promise<ImageBitmap> {
  const response = await fetch(resolveWorkspaceUrl(machineScreenPath + source.captureKind), {
    signal, credentials: 'same-origin', cache: 'no-store',
  })
  if (!response.ok) throw new Error('머신 화면 그림을 받지 못했습니다.')
  const picture = await response.blob()
  if (picture.type !== 'image/png') throw new Error('머신 화면 그림이 PNG가 아닙니다.')
  return createImageBitmap(picture)
}

const machineSoundPath = '/api/v1/lane-addons/live/sound.wav?'

type ClipRead =
  | { readonly kind: 'clip'; readonly clip: WavClip }
  | { readonly kind: 'none' }
  | { readonly kind: 'failed' }

// The clip one mark's moves made (RFC "The DOS and MSX viewers play the
// sound each move made", 5.4). The route answers only the mark asked for.
// Two answers leave nothing to play and nothing to report: 409 means the
// machine has moved on and the newer frame's event follows, and 404 means
// the mark's latest observation kept no sound (a re-observed tail can be
// silent).
async function readClip(source: MachineStreamSource, mark: Mark, signal: AbortSignal): Promise<ClipRead> {
  const query = new URLSearchParams({
    source_kind: source.captureKind, incarnation: mark.incarnation, change_count: String(mark.count),
  })
  const response = await fetch(resolveWorkspaceUrl(machineSoundPath + query.toString()), {
    signal, credentials: 'same-origin', cache: 'no-store',
  })
  if (response.status === 409 || response.status === 404) return { kind: 'none' }
  if (!response.ok || response.headers.get('content-type') !== 'audio/wav') return { kind: 'failed' }
  const clip = readWav(await response.arrayBuffer())
  return clip.ok ? { kind: 'clip', clip: clip.value } : { kind: 'failed' }
}

// The layout the loaded DOS program has for a gamepad, from masc or the
// workspace. Most have none.
type ProgramPad =
  | { readonly kind: 'layout'; readonly layout: PadLayout }
  | { readonly kind: 'none' }
  | { readonly kind: 'unreadable'; readonly why: string }

// Each read is its own request. A shared one could still be answering for the
// program before, or with the layout as it was before somebody changed it.
async function readProgramPad(): Promise<ProgramPad> {
  const result = await apiReadOnce<unknown>({ method: 'GET', path: '/api/v1/play/pad', cache: 'no-store' })
  if (!result.ok) {
    return result.error.kind === 'not_found' ? { kind: 'none' } : { kind: 'unreadable', why: result.error.message }
  }
  const layout = decodePadLayout(result.value)
  return layout === null ? { kind: 'unreadable', why: '모르는 모양의 응답' } : { kind: 'layout', layout }
}

type SoundSwitch = 'off' | 'on' | 'stalled'

// One input to the machine: keys or letting the controller go. [ready] is
// asked again when its turn comes; [settle] runs once it was answered or dropped.
type Input = {
  readonly path: string
  readonly sent: string
  // The key is still down when this input ends; more of it follows.
  readonly held: boolean
  readonly ready: () => boolean
  readonly settle: () => void
} & (
  | { readonly kind: 'press'; readonly body: KeyMove | TypedMove }
  | { readonly kind: 'pass'; readonly body: object }
)

const isPass = (input: Input) => input.kind === 'pass'

const sendingLine = (input: Input) => input.sent + (input.held ? ' 누르는 중' : ' 보내는 중…')

const SOUND_UNREADABLE = '소리 정보를 읽지 못했습니다.'
const SOUND_FAILED = '소리를 받지 못했습니다.'
const SOUND_UNSUPPORTED = '이 브라우저에서는 소리를 낼 수 없습니다.'

function drawFrame(canvas: HTMLCanvasElement, bitmap: ImageBitmap) {
  const { width, height } = bitmap
  const context = canvas.getContext('2d')
  if (!context) throw new Error('화면을 그릴 수 없습니다.')
  if (canvas.width !== width) canvas.width = width
  if (canvas.height !== height) canvas.height = height
  context.drawImage(bitmap, 0, 0)
}

// Key names the shared machines accept. `return` is the one both take.
const namedKeys: Record<string, string> = {
  ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right',
  Enter: 'return', Escape: 'esc', ' ': 'space', Backspace: 'backspace',
  F1: 'f1', F2: 'f2', F3: 'f3', F4: 'f4', F5: 'f5',
}
const padKeys = [['↑', 'up'], ['↓', 'down'], ['←', 'left'], ['→', 'right'],
  ['Enter', 'return'], ['Esc', 'esc'], ['Space', 'space']] as const
// Menus and prompts ask for a number or a yes/no: 삼국지3's 「누구에게
// 명령하겠습니까(1-4)?」 takes no arrow, Enter or Esc. Both machines take one
// character as a key name, so the label is the key it sends.
const choiceKeys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 'y', 'n'] as const

const UNAVAILABLE_STATUS = '현재 화면을 받아올 수 없습니다.'

// The server says why a screen cannot be shown. A stream it retired sends no
// reason, and that gets the plain sentence.
function unavailableStatus(data: string): string {
  let reason: unknown
  try {
    reason = JSON.parse(data)
  } catch {
    return UNAVAILABLE_STATUS
  }
  if (typeof reason === 'object' && reason !== null && 'detail' in reason
    && typeof reason.detail === 'string' && reason.detail !== '') {
    return UNAVAILABLE_STATUS + ' ' + reason.detail
  }
  return UNAVAILABLE_STATUS
}

type KeyDown = Pick<KeyboardEvent, 'key' | 'code' | 'shiftKey' | 'ctrlKey' | 'metaKey' | 'altKey'>

// An input method hands keydown what it would type, not the key cap: with
// the Korean 2-set on, the Y key arrives as 「ㅛ」 or "Process". The machines
// read a US keyboard, so such a key is named by where it sits, as a scan code
// is: KeyY is y, and Y with Shift. A shifted digit depends on the layout and
// is left alone.
function keyAtPosition(event: KeyDown): string | null {
  // Enter, Space and the arrows have a code named like their key; Space's key is ' '.
  const named = namedKeys[event.code === 'Space' ? ' ' : event.code]
  if (named !== undefined) return named
  const letter = /^Key([A-Z])$/.exec(event.code)?.[1]
  if (letter !== undefined) return event.shiftKey ? letter : letter.toLowerCase()
  const digit = /^Digit([0-9])$/.exec(event.code)?.[1]
  return digit !== undefined && !event.shiftKey ? digit : null
}

// The 2-set hands one Hangul compatibility jamo (ㄱ U+3131 .. ㆎ U+318E) per
// key. A key outside that and outside ASCII is a layout's own character
// (AZERTY's 「é」 on the 2 key, a dead key) and has no US key to stand for.
const hangulJamo = /^[\u3131-\u318e]$/

export function machineKey(event: KeyDown, modifiers: readonly Modifier[] = []): string | null {
  if (event.metaKey) return null
  const modifier = modifiers.find(({ name }) => name === event.key)
  if (modifier !== undefined) return modifier.key
  // Ctrl and Alt are shortcuts of the browser, or keys of the program's own.
  // Together with one of them a key can arrive as another character.
  if (event.ctrlKey || event.altKey) return modifiers.length === 0 ? null : keyAtPosition(event)
  const named = namedKeys[event.key]
  if (named !== undefined) return named
  if (/^[!-~]$/.test(event.key)) return event.key
  return event.key === 'Process' || hangulJamo.test(event.key) ? keyAtPosition(event) : null
}

export function MachineSpectator({ source, epoch }: { source: MachineStreamSource; epoch: number }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [status, setStatus] = useState('화면 연결 중…')
  const displayedFrame = useSignal<DisplayedFrame>('empty')
  const [inputStatus, setInputStatus] = useState('')
  const [feed, setFeed] = useState<ActionFeed>({ kind: 'none' })
  const [seat, setSeat] = useState<Seat>({ kind: 'unread' })
  const [frameWidth, setFrameWidth] = useState<number | null>(null)
  const [available, setAvailable] = useState<number | null>(null)
  const [fullscreen, setFullscreen] = useState(false)
  const stage = useRef<HTMLDivElement>(null)
  const seatReads = useRef(0)
  const seatReading = useRef(false)
  const seatAgain = useRef(false)
  const mounted = useRef(true)
  // The width the frame is drawn at now; see [screenFit].
  const shownWidth = useRef(0)
  // Sound starts off and stays off until its button is pressed: with it off
  // there is no AudioContext and no clip is read.
  const [soundSwitch, setSoundSwitch] = useState<SoundSwitch>('off')
  const [soundNote, setSoundNote] = useState('')
  const audio = useRef<AudioContext | null>(null)
  const clipNode = useRef<AudioBufferSourceNode | null>(null)
  const clipTurn = useRef(0)
  const clipRead = useRef<AbortController | null>(null)
  const clipMark = useRef<string | null>(null)
  // Inputs made and not yet sent, oldest first. The one on its way is out of
  // the list; [sendingInput] names it.
  const waiting = useRef<Input[]>([])
  const inputGeneration = useRef(0)
  const sendingInput = useRef<Input | null>(null)
  const lastInput = useRef(0)
  const dosHold = useRef<string | null>(null)
  const releaseAfterInput = useRef<string | null>(null)
  // Counts the times waiting inputs were dropped: a call on its way then may
  // not put its untaken keys back in line.
  const drops = useRef(0)
  // From asking to let the controller go until that was answered. A key made
  // meanwhile would take the controller right back.
  const passing = useRef(false)
  const [keyboard] = useState(() => newKeyboard(source.id))
  const [modifiers, setModifiers] = useState(keyboard.modifiers)
  // The program on the screen, by the incarnation of its frames, and the one
  // whose gamepad layout was asked for with what came back.
  const program = useRef<string | null>(null)
  const programPad = useRef<{ readonly program: string; readonly pad: ProgramPad | null } | null>(null)
  const nextPiece = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  const [waitingCount, setWaitingCount] = useState(0)
  // If the focused button disappears, the next digit would otherwise
  // reach the dashboard's navigation shortcut instead of the machine.
  const clearButton = useCallback((button: HTMLButtonElement | null) => {
    if (!button) return
    return () => {
      if (button.ownerDocument.activeElement === button && displayedFrame.peek() === 'live') {
        canvas.current?.focus({ preventScroll: true })
      }
    }
  }, [displayedFrame])
  const nextInLine = () => [...waiting.current.map(input => input.sent), ...keyboard.waiting()]
  const reportInput = (line: string) => {
    const behind = nextInLine()
    setWaitingCount(behind.length)
    setInputStatus(behind.length === 0 ? line : line + ' · 다음 차례: ' + behind.join(' '))
  }
  // Release only this viewer's last timed press. No game step, replay or
  // controller handoff. A later press gets a new id even on the same machine.
  const finishHold = async (id: string) => {
    if (!isEpochCurrent(epoch)) return
    const attempt = ++lastInput.current
    const generation = inputGeneration.current
    const released = await apiMutate<unknown>('POST', '/api/v1/dos/press',
      { keys: [], hold_id: id }, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: (raw, status) => status === 200 ? raw : null,
      }).catch(() => null)
    if (!mounted.current || !isEpochCurrent(epoch) || lastInput.current !== attempt
        || inputGeneration.current !== generation || dosHold.current !== null) return
    const receipt = released?.ok ? holdReleaseResult(id, released.value) : null
    if (!receipt) setInputStatus(line => line + ' · 키 해제 결과 미확인')
    else if (receipt.saveIssue) {
      const warning = receipt.saveIssue === 'failed' ? '저장 실패' : '저장 결과 미확인'
      setInputStatus(line => line + ' · 키 해제 후 ' + warning)
    }
  }
  const forgetKeys = () => {
    clearTimeout(nextPiece.current)
    keyboard.clear()
    const id = dosHold.current
    dosHold.current = null
    if (id !== null) {
      // An unmount can arrive before the worker has received the down event.
      if (sendingInput.current !== null) releaseAfterInput.current = id
      else void finishHold(id)
    }
  }
  // The inputs behind one that did not go through are not sent: they were
  // made for the screen that input was meant to leave. They are named.
  const dropWaiting = (line: string, keep: (input: Input) => boolean = () => false): string => {
    const kept = waiting.current.filter(keep)
    const dropped = waiting.current.filter(input => !keep(input))
    const behind = [...dropped.map(input => input.sent), ...keyboard.waiting()].join(' ')
    for (const input of dropped) input.settle()
    waiting.current = kept
    drops.current += 1
    forgetKeys()
    setWaitingCount(kept.length)
    const said = behind === '' ? line : line + ' · 보내지 않음: ' + behind
    setInputStatus(said)
    return said
  }
  // After keys that failed the controller is still let go when that was asked.
  const dropKeys = (line: string) => dropWaiting(line, isPass)
  // A cleared, disconnected or replaced machine cannot inherit keys made
  // for the old screen. A late answer must not drop the new screen's keys.
  const stopInputs = () => {
    inputGeneration.current += 1
    if (sendingInput.current !== null || !keyboard.idle) dropWaiting('화면이 바뀌어 이전 입력을 멈췄습니다.')
  }
  // A key pressed while the screen seemed stuck is one the person may not
  // want once the screen moves; this takes back every key not yet sent.
  const clearWaiting = () => dropWaiting(sendingInput.current === null
    ? '기다리던 입력을 지웠습니다.'
    : sendingLine(sendingInput.current))

  // A key is sent only while the screen it answers is live, also when its
  // turn comes after a wait.
  const live = () => displayedFrame.peek() === 'live'
  const pressOf = (move: KeyMove | TypedMove): Input => {
    const timed = 'hold_frames' in move
    return {
      kind: 'press', path: '/api/v1/' + source.id + '/press', body: move,
      sent: move.keys.join(timed && !move.sequence ? '+' : ' '), held: timed && !move.sequence && move.hold_frames === move.frames,
      ready: live, settle: () => {},
    }
  }
  // The input whose turn it is. A key that is down has its next piece later,
  // when it was held for long enough to send one.
  const takeInput = (): Input | undefined => {
    clearTimeout(nextPiece.current)
    const input = waiting.current.shift()
    if (input !== undefined) return input
    const turn = keyboard.next(performance.now())
    if (turn.kind === 'wait') nextPiece.current = setTimeout(() => { void drain() }, turn.ms)
    return turn.kind === 'move' ? pressOf(turn.move) : undefined
  }

  // Inputs go out one at a time, in the order they were made. A machine call
  // runs until the guest waits for its next key, so a key sent before the
  // call ahead of it answered would reach the guest first. A key made
  // meanwhile waits its turn: 「1」 and then Enter pressed quickly both arrive,
  // in that order, and no button is locked while a call runs. The keys that
  // waited go out in one call.
  const drain = async () => {
    if (sendingInput.current !== null) return
    // What the last input of this run came to, kept on the line when a
    // later one stops the run.
    let outcome = ''
    // Keys of this run that failed, said again beside what came after them.
    let failed = ''
    const afterFailed = (line: string) => failed === '' ? line : failed + ' · ' + line
    for (let input = takeInput(); input !== undefined; input = takeInput()) {
      if (!mounted.current || !isEpochCurrent(epoch)) {
        for (const left of [input, ...waiting.current]) left.settle()
        waiting.current = []
        forgetKeys()
        return
      }
      if (!input.ready()) {
        waiting.current.unshift(input)
        const line = afterFailed((outcome === '' ? '' : outcome + ' · ') + '화면이 끊겨 입력을 멈췄습니다.')
        failed = isPass(input) ? dropWaiting(line) : dropKeys(line)
        continue
      }
      const generation = inputGeneration.current
      const dropsBefore = drops.current
      lastInput.current++
      sendingInput.current = input
      reportInput(sendingLine(input))
      let failure: string | null = null
      let answer: unknown
      const timedDos = source.id === 'dos' && input.kind === 'press' && 'hold_frames' in input.body
      if (timedDos && input.held) dosHold.current ??= randomUuid()
      const holdId = timedDos ? dosHold.current ?? undefined : undefined
      const body = holdId === undefined ? input.body : { ...input.body, hold_id: holdId }
      try {
        const result = await apiMutate<unknown>('POST', input.path, body, {
          timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: (raw, status) => status === 200 ? raw : null,
        })
        if (result.ok) answer = result.value
        else {
          const { body, status, message } = result.error
          const refused = isRecord(body) && 'effect_disposition' in body
            ? body.ok === false && body.effect_disposition === 'proven_pre_effect'
            : status === 401 || status === 403 || status === 413 || status === 429
          failure = refused ? ' 실패: ' + message : ' 결과 미확인. 게임 화면을 확인하세요. ' + message
        }
      } catch (error) {
        failure = ' 결과 미확인. 게임 화면을 확인하세요. ' + (error instanceof Error ? error.message : String(error))
      } finally {
        sendingInput.current = null
        input.settle()
        const id = releaseAfterInput.current
        releaseAfterInput.current = null
        if (id !== null) void finishHold(id)
      }
      if (!mounted.current || !isEpochCurrent(epoch) || generation !== inputGeneration.current) continue
      const stop = (reason: string) => dropKeys(failed === '' ? reason : failed + ' · ' + reason)
      if (failure !== null) {
        failed = stop(input.sent + failure)
        continue
      }
      if (input.kind === 'pass' && !controllerReleased(answer)) {
        failed = stop(input.sent + ' 결과를 확인하지 못했습니다')
        continue
      }
      // Taken back while this piece was on its way, the key is not held any more.
      let line = input.held && !keyboard.idle ? sendingLine(input) : input.sent + ' 전달됨'
      if (input.kind === 'press') {
        const { keys } = input.body
        const receipt = pressResult(source.id, input.body, answer, holdId)
        if (receipt === null) {
          failed = stop(input.sent + ' 보냄 · 몇 개가 들어갔는지 확인하지 못했습니다')
          continue
        }
        const { taken, saveIssue } = receipt
        if (!input.held) dosHold.current = null
        if (saveIssue !== null) {
          // A ledger write can stop a batch even when there is time left.
          // Name the unsent keys alongside the ones that already landed.
          const warning = saveIssue === 'failed' ? '저장 실패' : '저장 결과 미확인'
          if (taken < keys.length) waiting.current.unshift(pressOf({ keys: keys.slice(taken) }))
          failed = stop(keys.slice(0, taken).join(' ') + ' 전달됨 · ' + warning)
          continue
        }
        if (taken < keys.length) {
          // The call ran long and stopped here; the rest goes first in the
          // next one, unless it was taken back meanwhile.
          const rest = pressOf({ keys: keys.slice(taken) })
          line = keys.slice(0, taken).join(' ') + ' 전달됨'
          if (drops.current === dropsBefore) waiting.current.unshift(rest)
          else line += ' · 보내지 않음: ' + rest.sent
        }
      }
      if (isPass(input)) dosHold.current = null
      outcome = afterFailed(line)
      failed = ''
      reportInput(outcome)
    }
  }
  const drainSoon = () => {
    if (sendingInput.current !== null) reportInput(sendingLine(sendingInput.current))
    void drain()
  }
  // Lets the controller go, after the keys made before it. Resolves once that
  // was answered or dropped.
  const sendPass = (ready: () => boolean) => {
    if (!isEpochCurrent(epoch) || passing.current) return Promise.resolve()
    passing.current = true
    const now = performance.now()
    keyboard.letGo(now)
    for (let turn = keyboard.next(now); turn.kind === 'move'; turn = keyboard.next(now)) {
      waiting.current.push(pressOf(turn.move))
    }
    return new Promise<void>((resolve) => {
      const settle = () => {
        passing.current = false
        resolve()
      }
      waiting.current.push({ kind: 'pass', path: '/api/v1/dos/pass', body: {}, sent: '컨트롤러 놓기', held: false, ready, settle })
      drainSoon()
    })
  }
  // Whether the machine takes [key] now. One it does not take while the
  // controller is being let go is named, or it would vanish without a word.
  const takes = (key: string) => {
    if (!live()) return false
    if (passing.current) reportInput('컨트롤러를 놓는 중이라 보내지 않음: ' + key)
    return !passing.current
  }
  // A button pressed without a pointer: its length says nothing.
  const tap = (key: string) => {
    if (!takes(key)) return
    const now = performance.now()
    keyboard.down('button', key, key, now)
    keyboard.up('button', key, now)
    drainSoon()
  }
  const keyDown = (hand: Hand, id: string, key: string) => {
    if (!takes(key)) return
    keyboard.down(hand, id, key, performance.now())
    drainSoon()
  }
  const keyUp = (hand: Hand, id: string) => {
    if (keyboard.up(hand, id, performance.now())) drainSoon()
  }
  const letGo = (hand?: Hand) => {
    if (keyboard.letGo(performance.now(), hand)) drainSoon()
  }
  const followProgramPad = () => {
    const asked = program.current
    if (source.id !== 'dos' || asked === null || programPad.current?.program === asked) return
    const reading = { program: asked, pad: null }
    programPad.current = reading
    void readProgramPad().then((pad) => {
      if (programPad.current === reading) programPad.current = { program: asked, pad }
    })
  }
  // Somebody may have changed the layout since the screen was last turned to.
  const forgetProgramPad = () => { programPad.current = null }
  const pressOfButton = (button: PadButton): PadPress | undefined => {
    if (source.id !== 'dos') return keyboard.pad[button]
    const pad = programPad.current?.pad ?? null
    switch (pad?.kind) {
      case 'layout':
        return pad.layout[button]
      case 'none':
        return keyboard.pad[button]
      case 'unreadable':
        // Asked for again before the next press.
        programPad.current = null
        reportInput('게임패드 배치를 읽지 못해 보내지 않았습니다: ' + pad.why)
        return undefined
      case undefined:
        reportInput('게임패드 배치를 읽는 중이라 보내지 않았습니다.')
        return undefined
    }
  }
  const keyButton = (label: string, key: string) => html`
    <button key=${key} type="button" className="btn-ghost" disabled=${!live()}
      style=${/* A thumb that moves a little must not scroll the page and end the hold. */
        { touchAction: 'none', userSelect: 'none' }}
      onPointerDown=${(event: ReactPointerEvent) => {
        if (event.button === 0) keyDown('button', key, key)
      }}
      onPointerUp=${() => keyUp('button', key)}
      onPointerLeave=${() => keyUp('button', key)}
      onPointerCancel=${() => keyUp('button', key)}
      onClick=${(event: ReactMouseEvent) => {
        // A pointer's press was already sent while it was down. A click that
        // counts no presses came from the keyboard or a screen reader.
        if (event.detail === 0) tap(key)
      }}>${label}</button>
  `

  // Only DOS has a controller. Its holder is read again whenever the screen
  // moves, when the server says the controller may have changed hands, and
  // after this page lets the controller go. One read runs at a time: a GET
  // in flight answers any other GET of the same path, so a read asked for
  // meanwhile starts when it ends. A frame cleared since drops the answer.
  const readSeat = async (): Promise<void> => {
    if (source.id !== 'dos' || !mounted.current) return
    if (seatReading.current) {
      seatAgain.current = true
      return
    }
    seatReading.current = true
    const read = ++seatReads.current
    const result = await apiGet<unknown>('/api/v1/play/seat')
    seatReading.current = false
    if (!mounted.current || !isEpochCurrent(epoch)) return
    if (read === seatReads.current) setSeat(result.ok ? decodeSeat(result.value) : { kind: 'unreadable' })
    if (seatAgain.current) {
      seatAgain.current = false
      void readSeat()
    }
  }

  const followAudio = (context: AudioContext) => {
    if (audio.current === context) setSoundSwitch(context.state === 'running' ? 'on' : 'stalled')
  }
  const stopClip = () => {
    clipTurn.current += 1
    clipRead.current?.abort()
    clipRead.current = null
    clipNode.current?.stop()
    clipNode.current = null
  }
  const closeAudio = () => {
    stopClip()
    const context = audio.current
    audio.current = null
    clipMark.current = null
    if (context !== null) {
      context.onstatechange = null
      void context.close().catch(() => {})
    }
  }
  // Only this button's click makes and resumes the AudioContext: a browser
  // starts audio only inside a user gesture, and a click on the screen or a
  // key is a move, not a request for sound.
  const toggleSound = () => {
    if (audio.current !== null) {
      closeAudio()
      setSoundSwitch('off')
      setSoundNote('')
      return
    }
    let context: AudioContext
    try {
      context = new AudioContext()
    } catch {
      setSoundNote(SOUND_UNSUPPORTED)
      return
    }
    audio.current = context
    context.onstatechange = () => followAudio(context)
    setSoundSwitch('on')
    setSoundNote('')
    void context.resume().then(() => followAudio(context), () => followAudio(context))
  }
  // A context the browser stopped is resumed only from this click, never by itself.
  const resumeSound = () => {
    const context = audio.current
    if (context !== null) void context.resume().then(() => followAudio(context), () => followAudio(context))
  }
  // The newest clip plays and stops the one before; an older read that ends
  // later is dropped. A mark already asked for is not asked again, so a
  // reconnect that resends the current frame does not play it twice.
  const playClip = (from: MachineStreamSource, mark: Mark, signal: AbortSignal) => {
    const context = audio.current
    const key = mark.incarnation + '#' + mark.count
    if (context === null || context.state !== 'running' || clipMark.current === key) return
    clipMark.current = key
    clipRead.current?.abort()
    const turn = ++clipTurn.current
    const reading = new AbortController()
    clipRead.current = reading
    const stop = () => reading.abort()
    signal.addEventListener('abort', stop, { once: true })
    const newest = () => turn === clipTurn.current && audio.current === context
    void readClip(from, mark, reading.signal).then((read) => {
      if (!newest()) return
      clipRead.current = null
      switch (read.kind) {
        case 'none':
          return
        case 'failed':
          setSoundNote(SOUND_FAILED)
          return
        case 'clip': {
          if (read.clip.samples === 0) return
          const buffer = context.createBuffer(1, read.clip.samples, read.clip.rate)
          buffer.getChannelData(0).set(wavChannel(read.clip))
          const node = context.createBufferSource()
          node.buffer = buffer
          node.connect(context.destination)
          clipNode.current?.stop()
          clipNode.current = node
          node.onended = () => { if (clipNode.current === node) clipNode.current = null }
          node.start()
        }
      }
    }).catch(() => {
      if (newest() && !reading.signal.aborted) setSoundNote(SOUND_FAILED)
    }).finally(() => signal.removeEventListener('abort', stop))
  }

  const releaseController = () => {
    const shown = () => displayedFrame.peek() !== 'empty'
    const generation = inputGeneration.current
    if (shown()) void sendPass(shown).then(() => {
      if (generation === inputGeneration.current && isEpochCurrent(epoch)) void readSeat()
    })
  }

  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
      forgetKeys()
      closeAudio()
    }
  }, [])

  // A window that loses the keyboard is not told when a key goes up.
  useEffect(() => {
    const view = canvas.current?.ownerDocument.defaultView
    if (!view) return
    const release = () => letGo()
    view.addEventListener('blur', release)
    return () => view.removeEventListener('blur', release)
  }, [source, epoch])

  // A gamepad is read, not heard: its buttons are looked at once a drawn
  // frame while one is connected. Like the keyboard it plays the screen that
  // has the focus, so two machines side by side do not both take it. A window
  // somebody has left keeps its focused element, and a browser may still read
  // the gamepad for it, so the window is asked for as well.
  useEffect(() => {
    const view = canvas.current?.ownerDocument.defaultView
    if (!view || typeof navigator.getGamepads !== 'function') return
    let look: number | null = null
    let down: ReadonlySet<PadButton> = new Set()
    // The keys each button holds down, which its layout may not name any more
    // when it goes up.
    const pressed = new Map<PadButton, readonly string[]>()
    const read = () => {
      const pads = navigator.getGamepads()
      const now = buttonsDown(pads)
      // What changed since the last look changed in one moment.
      const at = performance.now()
      let changed = false
      for (const [button, keys] of pressed) {
        if (now.has(button)) continue
        pressed.delete(button)
        for (const key of keys) changed = keyboard.up('gamepad', button + ' ' + key, at) || changed
      }
      const page = canvas.current?.ownerDocument
      if (page?.hasFocus() && page.activeElement === canvas.current) {
        followProgramPad()
        for (const button of now) {
          if (down.has(button)) continue
          const press = pressOfButton(button)
          if (press === undefined || !takes(press.keys.join(' '))) continue
          changed = true
          if (press.kind === 'type') {
            keyboard.inTurn(press.keys, at)
            continue
          }
          pressed.set(button, press.keys)
          for (const key of press.keys) keyboard.down('gamepad', button + ' ' + key, key, at)
        }
      }
      down = now
      if (changed) drainSoon()
      look = pads.some(pad => pad !== null) ? requestAnimationFrame(read) : null
    }
    const connected = () => { if (look === null) look = requestAnimationFrame(read) }
    connected()
    view.addEventListener('gamepadconnected', connected)
    return () => {
      view.removeEventListener('gamepadconnected', connected)
      if (look !== null) cancelAnimationFrame(look)
    }
  }, [source, epoch])

  useEffect(() => {
    if (source.id !== 'dos') return
    return subscribeObserverFrames((frame) => {
      if (isSeatChange(frame.data) && displayedFrame.peek() !== 'empty') void readSeat()
    })
  }, [source, epoch])

  useEffect(() => {
    const element = stage.current
    if (!element || typeof ResizeObserver !== 'function') return
    const observer = new ResizeObserver(([entry]) => {
      if (entry) setAvailable(Math.floor(entry.contentRect.width))
    })
    observer.observe(element)
    return () => observer.disconnect()
  }, [])

  useEffect(() => {
    const document = canvas.current?.ownerDocument
    if (!document) return
    const follow = () => setFullscreen(document.fullscreenElement === canvas.current)
    document.addEventListener('fullscreenchange', follow)
    return () => document.removeEventListener('fullscreenchange', follow)
  }, [])

  useEffect(() => {
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setStatus('실시간 화면을 보려면 작업 공간 구성원으로 로그인하세요.')
      return
    }
    const controller = new AbortController()
    const { signal } = controller
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    const sharedInstance = getObserverSseInstanceId()
    let instance = isObserverInstance(sharedInstance) ? sharedInstance : null
    let retry: (() => void) | undefined
    // Reading and decoding the picture are asynchronous: only the newest
    // publication may draw.
    let publication = 0
    let incarnation: string | null = null
    const clearFrame = () => {
      stopInputs()
      incarnation = null
      program.current = null
      publication += 1
      const screen = canvas.current
      if (screen) {
        screen.width = 0
        const { ownerDocument } = screen
        if (ownerDocument.fullscreenElement === screen) void ownerDocument.exitFullscreen?.().catch(() => {})
      }
      displayedFrame.value = 'empty'
      stopClip()
      setFeed({ kind: 'none' })
      seatReads.current += 1
      setSeat({ kind: 'unread' })
    }
    const stopForScopeChange = () => {
      clearFrame()
      setStatus('작업 공간 연결을 확인할 수 없습니다. 관전을 다시 여세요.')
      controller.abort()
      retry?.()
    }
    const unsubscribe = observerSseInstanceId.subscribe((observed) => {
      // A transport gap clears the shared signal temporarily. It does not
      // release this viewer's pin or authorize a replacement workspace.
      if (!current() || !isObserverInstance(observed)) return
      if (instance !== null && instance !== observed) stopForScopeChange()
      else instance = observed
    })

    const connect = async (attempt: number) => {
      if (!current()) return
      let retryAttempt = attempt + 1
      const headers: Record<string, string> = { Accept: 'text/event-stream' }
      if (instance !== null) headers[OBSERVER_INSTANCE_HEADER] = instance
      try {
        const response = await fetch(resolveWorkspaceUrl('/api/v1/machines/stream?machine=' + source.id), {
          signal, credentials: 'same-origin', cache: 'no-store', headers,
        })
        const isStream = isSseResponse(response)
        if (!current()) {
          if (isStream) void response.body.cancel().catch(() => {})
          return
        }
        if (response.status === 401 || response.status === 403) {
          clearFrame()
          setStatus('머신 관전 권한을 확인하세요.')
          return
        }
        if (response.status === 409) {
          stopForScopeChange()
          return
        }
        if (!isStream) throw new Error('Machine stream unavailable')
        const responseInstance = response.headers.get(OBSERVER_INSTANCE_HEADER)
        if (!isObserverInstance(responseInstance) || (instance !== null && responseInstance !== instance)) {
          void response.body.cancel().catch(() => {})
          stopForScopeChange()
          return
        }
        instance = responseInstance
        await readSse(response.body, (event, data) => {
          if (!current()) return
          if (event === 'unavailable') {
            clearFrame()
            setStatus(unavailableStatus(data))
            return
          }
          if (event !== 'machine_frame') return
          const frame = decodeFrame(JSON.parse(data), source)
          retryAttempt = 0
          if (frame.kind === 'no_machine') {
            clearFrame()
            setFeed(frame.feed)
            setStatus('현재 실행 중인 머신이 없습니다.')
          } else {
            if (incarnation !== null && incarnation !== frame.mark.incarnation) clearFrame()
            incarnation = frame.mark.incarnation
            program.current = incarnation
            if (frame.watchesKeys !== null) {
              keyboard.follow(frame.watchesKeys, performance.now())
              setModifiers(keyboard.modifiers)
            }
            const turn = ++publication
            const newest = () => current() && turn === publication
            void readPicture(source, signal).then((bitmap) => {
              try {
                if (!newest() || !canvas.current) return
                drawFrame(canvas.current, bitmap)
                displayedFrame.value = 'live'
                setStatus('실시간 관전')
                setFrameWidth(bitmap.width)
                setFeed(frame.feed)
                void readSeat()
              } finally {
                bitmap.close()
              }
            }).catch(() => {
              if (!newest()) return
              clearFrame()
              setStatus('화면을 읽지 못했습니다.')
            })
            // The clip follows the picture with its own read and never holds
            // the picture back. A newer frame without a clip cuts the clip
            // before it, so only the newest move sounds. A note about one
            // frame's sound gives way to the next frame's.
            setSoundNote((note) => frame.sound.kind === 'unreadable' ? SOUND_UNREADABLE
              : note === SOUND_UNSUPPORTED ? note : '')
            if (frame.sound.kind === 'clip') playClip(source, frame.mark, signal)
            else stopClip()
          }
        }, { signal, idleTimeoutMs: readObserverIdleTimeout(response.headers) })
      } catch {
        if (!current()) return
      }
      if (!current()) return
      publication += 1
      if (displayedFrame.peek() === 'live') {
        stopInputs()
        displayedFrame.value = 'retained'
      }
      setStatus('관전 연결이 끊겼습니다. 다시 연결하는 중…')
      retry = scheduleSseRetry(retryAttempt, null, () => { void connect(retryAttempt) })
    }

    void connect(0)
    return () => { unsubscribe(); controller.abort(); retry?.() }
  }, [source, epoch])

  const hasFrame = displayedFrame.value !== 'empty'
  const canPress = displayedFrame.value === 'live'
  const fit = available !== null && available > 0 && frameWidth !== null && frameWidth > 0
    ? screenFit(available, frameWidth, shownWidth.current) : null
  const fitWidth = fit !== null && fit.crisp ? fit.width : 0
  useEffect(() => { shownWidth.current = fitWidth }, [fitWidth])
  const holder = seatLine(seat)
  const shownFeed = feed.kind === 'unreadable' || (feed.kind === 'entries' && feed.entries.length > 0)
  // The label names what the next click does. A fixed 「소리 켜기」 still read
  // as "turn on" while the sound was on, with only a pressed tint to say
  // otherwise, so a second click turned the sound off again.
  const soundLabel = soundSwitch === 'off' ? '소리 켜기' : '소리 끄기'
  return html`
    <div style=${{ display: 'grid', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          <span aria-hidden="true" style=${{
            width: '8px', height: '8px', flex: 'none', borderRadius: 'var(--radius-circle)',
            background: canPress ? 'var(--ok)' : hasFrame ? 'var(--warn)' : 'var(--fg-3)',
          }} />
          <span role="status" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>${status}</span>
        </span>
        <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          <button type="button" className="btn-ghost" onClick=${toggleSound}>${soundLabel}</button>
          ${soundSwitch === 'stalled' && html`
            <button type="button" className="btn-ghost" onClick=${resumeSound}>소리가 멈췄습니다 · 다시 켜기</button>
          `}
          ${soundNote !== '' && html`<span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>${soundNote}</span>`}
        </span>
        ${hasFrame && typeof canvas.current?.requestFullscreen === 'function' && html`
          <button type="button" className="btn-ghost" onClick=${() => {
            void canvas.current?.requestFullscreen().catch(() => {
              setStatus('전체 화면을 열지 못했습니다.')
            })
          }}>전체 화면</button>
        `}
      </div>
      <div ref=${stage} hidden=${!hasFrame}
        style=${{ background: 'black', borderRadius: 'var(--radius-sm)', overflow: 'hidden' }}>
        <canvas ref=${canvas} hidden=${!hasFrame} tabIndex=${0}
          aria-label=${source.label + ' 실시간 화면'}
          onKeyDown=${(event: ReactKeyboardEvent) => {
            if (!live()) return
            // macOS reports no key that goes up while Command is down.
            if (event.metaKey) letGo('keyboard')
            const key = machineKey(event, keyboard.modifiers)
            if (key === null) return
            event.preventDefault()
            if (!event.repeat) keyDown('keyboard', event.code || event.key, key)
          }}
          onKeyUp=${(event: ReactKeyboardEvent) => keyUp('keyboard', event.code || event.key)}
          onFocus=${forgetProgramPad}
          onPointerDown=${/* A click on the screen that has the focus already. */ forgetProgramPad}
          onBlur=${() => {
            letGo('keyboard')
            letGo('gamepad')
          }}
          style=${{
            display: 'block', margin: '0 auto', height: 'auto', background: 'black',
            width: fit === null || !fit.crisp ? '100%' : fit.width + 'px',
            imageRendering: fit !== null && !fit.crisp && !fullscreen ? 'auto' : 'pixelated',
          }} />
      </div>
      ${hasFrame && holder !== null && html`
        <div style=${{ fontSize: 'var(--fs-12)' }}>${holder}</div>
      `}
      ${hasFrame && html`
        <div role="group" aria-label=${source.label + ' 키 입력'} style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
          ${padKeys.map(([label, key]) => keyButton(label, key))}
          ${modifiers.map(({ label, key }) => keyButton(label, key))}
          ${source.id === 'dos' && html`<button type="button" className="btn-ghost"
            onClick=${releaseController}>컨트롤러 놓기</button>`}
        </div>
        <div role="group" aria-label=${source.label + ' 숫자·선택 키'} style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
          ${choiceKeys.map(key => keyButton(key, key))}
        </div>
        ${canPress && html`
          <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
            화면을 클릭하면 키보드와 게임패드로도 입력합니다.${source.id === 'dos' ? ' 누르면 DOS 컨트롤러를 쥐게 됩니다.' : ''}
          </div>
        `}
      `}
      <div aria-live="polite" style=${{ fontSize: 'var(--fs-12)' }}>${inputStatus}</div>
      ${waitingCount > 0 && html`
        <div><button ref=${clearButton} type="button" className="btn-ghost" onClick=${clearWaiting}>기다리는 입력 지우기</button></div>
      `}
      ${shownFeed && html`
        <section aria-label=${source.label + ' 최근 기록'} style=${{ display: 'grid', gap: 'var(--sp-1)' }}>
          <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>최근 기록</div>
          ${feed.kind === 'entries'
            ? html`
              <ol style=${{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 'var(--sp-0)', fontSize: 'var(--fs-12)' }}>
                ${feed.entries.slice(0, SHOWN_ACTIONS).map((entry, index) => html`
                  <li key=${index}>
                    <time dateTime=${new Date(entry.at * 1000).toISOString()}
                      style=${{ color: 'var(--fg-3)', fontVariantNumeric: 'tabular-nums' }}>${formatTimeHms(entry.at)}</time>
                    ${' ' + entry.who + ' · ' + entry.action}
                  </li>
                `)}
              </ol>
            `
            : html`<div style=${{ fontSize: 'var(--fs-12)' }}>최근 기록을 읽지 못했습니다.</div>`}
        </section>
      `}
    </div>
  `
}
