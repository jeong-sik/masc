import { useCallback, useRef, useState, type RefObject } from 'react'
import type { AttachmentRef } from '../../api/attachments'
import {
  hasFailedAttachments,
  hasUploadingAttachments,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../components/attachments'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { randomUuid } from '../../lib/uuid'
import { createAssistantStream, type AssistantStreamHost } from './chat-assistant-stream'
import type { ChatOperations } from './chat-operations'
import {
  dropSubmission,
  notifySubmission,
  pendingSubmission,
  releaseSubmission,
  trackSubmission,
} from './chat-pending-submissions'
import type { ChatRead } from './chat-reads'
import { acceptedReplyState } from './chat-stream-notices'
import { canAccessKeeperPrivateContent } from './keeper-access'
import { parseApprovalCommand, type KeeperChatApprovalsHandle } from './keeper-chat-approvals'
import type { BtwQuery } from './keeper-chat-btw'
import { keeperChatDraftScope, returnedOperationId, returnMessage, type KeeperChatDraft } from './keeper-chat-draft'
import type { ChatMessages } from './keeper-chat-messages'
import type { ChatScope } from './keeper-chat-scope'
import { recoverCutReplyFromJournal } from './chat-reply-journal'
import { streamKeeperChat } from './chat-stream'
import { type ChatSubmitMode, enqueueKeeperChat, type SteerTarget } from './chat-submit'
import { fetchKeeperChatControl } from './keeper-roster-read'
import type { ChatDeliveryState, ChatTranscriptEntry, KeeperRosterItem } from './types'

const STEERED_STREAM = Symbol('steered chat stream')

/** A hidden tab opens no stream, so a message that waits for the control read to end cannot go out. */
const HIDDEN_BEFORE_SENT = '보내기 전에 채팅 화면이 비활성화되었습니다.'

/** `queue` waits for the running turn to end. `steer` interrupts it. */
export type SendIntent = 'queue' | 'steer'

/** One message on its way out, with the two rows that show it. */
interface OutgoingMessage {
  readonly operationId: string
  readonly epoch: number
  readonly text: string
  readonly attachments: readonly AttachmentRef[]
  readonly user: ChatTranscriptEntry
  readonly assistant: ChatTranscriptEntry
  /** Takes the message back to where it was written. */
  readonly giveBack: (reason: string) => void
}

/** What a steer may interrupt. Without a token it goes out as an ordinary message. */
interface SteerControl {
  readonly token: string | null
  readonly autonomousTurn: string | null
}

export interface ChatSend {
  /** This tab streams a reply. */
  readonly isStreaming: boolean
  /** A message is being handed to the server's queue behind the running turn. */
  readonly isQueueing: boolean
  readonly submit: (intent: SendIntent) => Promise<void>
  /** Asks the server what became of a reply whose stream was cut. */
  readonly recoverCut: (assistantId: string, operationId: string) => Promise<void>
  readonly abortStream: (reason?: string) => void
  /** Gives up the stream and everything held for it: the chat leaves this Keeper. */
  readonly abandon: () => void
}

function outgoingMessage(
  operationId: string,
  text: string,
  attachments: readonly AttachmentRef[],
  giveBack: OutgoingMessage['giveBack'],
): OutgoingMessage {
  const epoch = currentSessionEpoch()
  const ts = Date.now() / 1000
  return {
    operationId,
    epoch,
    text,
    attachments,
    giveBack,
    user: {
      id: `user-${operationId}`,
      role: 'user',
      speakerLabel: 'Operator',
      content: text,
      attachments: attachments.length > 0 ? attachments : undefined,
      ts,
      operationId,
      deliveryState: 'Sending',
    },
    assistant: {
      id: `asst-${operationId}`,
      role: 'assistant',
      content: '',
      ts,
      operationId,
      deliveryState: 'Sending',
    },
  }
}

export function useChatSend(keeper: KeeperRosterItem, chat: {
  readonly scope: ChatScope
  readonly messages: ChatMessages
  readonly operations: ChatOperations
  readonly streamHost: AssistantStreamHost
  readonly draft: KeeperChatDraft
  /** The account and Keeper the draft was written for; `null` when this account cannot chat. */
  readonly draftScope: string | null
  readonly controlToken: string | null
  readonly btw: BtwQuery
  readonly approvalsRef: RefObject<KeeperChatApprovalsHandle | null>
  readonly composerRef: RefObject<HTMLTextAreaElement | null>
  readonly forceBottom: () => void
  readonly refresh: (...reads: ChatRead[]) => void
  readonly onMutated: () => void
}): ChatSend {
  const { scope, messages, operations, streamHost, draft, draftScope, refresh } = chat
  const { updateEntry } = messages
  const { setControlToken } = streamHost
  const [isStreaming, setIsStreaming] = useState(false)
  const [isQueueing, setIsQueueing] = useState(false)
  const queueing = useRef(false)
  const stream = useRef<AbortController | null>(null)
  const streamRun = useRef(0)
  // The draft a Steer holds while it reads the turn row. The draft stays in the
  // composer during that read, so the same draft is not sent a second time.
  const steerReadDraft = useRef<{
    readonly text: string
    readonly items: readonly ComposerAttachmentItem[]
  } | null>(null)

  const isDraftOwned = () => draftScope !== null
    && draftScope === keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())

  const track = ({ operationId, user, assistant, giveBack }: OutgoingMessage) => {
    trackSubmission(operationId, {
      keeperName: keeper.name,
      user: { ...user, deliveryState: 'Confirming_delivery' },
      assistant: { ...assistant, deliveryState: 'Confirming_delivery', cutStream: true },
      inFlight: true,
      giveBack,
    })
  }

  /** The message is not on the server: its rows leave the conversation, and it goes back to where it was written. */
  const takeBack = ({ operationId, giveBack }: OutgoingMessage, reason: string) => {
    dropSubmission(operationId)
    messages.edit(keeper.name, (entries) => entries.filter((entry) => entry.operationId !== operationId))
    giveBack(reason)
  }

  const focusComposer = () => queueMicrotask(() => chat.composerRef.current?.focus())

  /** This tab draws the execution's reply, so the observer's copy of it leaves the transcript. */
  const takeOverExecution = (executionId: string) => {
    operations.claim(executionId)
    const rows = new Set(operations.shadowExecution(executionId))
    if (rows.size === 0) return
    messages.edit(keeper.name, (entries) => entries.some((entry) => rows.has(entry.id))
      ? entries.filter((entry) => !rows.has(entry.id))
      : entries)
  }

  const recoverCut = async (assistantId: string, operationId: string) => {
    const submission = pendingSubmission(operationId)
    if (submission) {
      if (!submission.inFlight) refresh('delivery')
      return
    }
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) {
      updateEntry(assistantId, (m) => ({
        ...m,
        cutStream: false,
        deliveryState: m.content ? 'Delivered' : 'Failed',
        errorDetail: m.content ? undefined : '스트림이 중단되었습니다. 대화 이력을 새로고침했습니다.',
      }))
      refresh('history', 'queue', 'waiting')
      return
    }
    const stillShown = scope.hold(keeper.name)
    updateEntry(assistantId, (m) => ({ ...m, deliveryState: 'Confirming_delivery' }))
    const recovered = await recoverCutReplyFromJournal(keeper.name, operationId, { ownership: keeper.ownership })
    if (!stillShown()) return
    if (recovered.ok) {
      const { state, text, executionId, turnRef, failureDetail } = recovered.value
      const observed = acceptedReplyState(state)
      updateEntry(assistantId, (m) => ({
        ...m,
        content: text || m.content,
        replyOperationId: executionId ?? m.replyOperationId,
        turnRef: turnRef ?? m.turnRef,
        deliveryState: state === 'Succeeded' ? 'Cut_recovered' : observed.delivery,
        cutStream: state === 'Queued' || state === 'Running',
        errorDetail: failureDetail ?? observed.detail ?? undefined,
      }))
      refresh('history')
      return
    }
    if (recovered.error.kind === 'epoch_stale' || recovered.error.kind === 'aborted') return
    updateEntry(assistantId, (m) => ({
      ...m,
      deliveryState: 'Failed',
      errorDetail: `저널 복구 실패: ${recovered.error.message}`,
    }))
  }

  /**
   * Resolves the Steer control token BEFORE touching the stream slot. Without
   * a token a Steer is only a queued message, and it must not abort the
   * running turn's live stream or take over its slot bookkeeping. Only a
   * confirmed workspace, or one the failed read did not show to change, can
   * fall back to an ordinary send when idle.
   * Every Steer reads the turn row again. An autonomous turn there is the
   * one to cut, also while this tab's own request waits queued behind it,
   * and an older turn's token cuts nothing. When the read fails without a
   * workspace change, a cached control token keeps the Steer working as it
   * did before it read the row: it names this tab's own request, if any.
   * `null` when the message must not go out.
   */
  const readSteerControl = async (
    text: string,
    items: readonly ComposerAttachmentItem[],
    stillShown: () => boolean,
  ): Promise<SteerControl | null> => {
    const held = { text, items }
    steerReadDraft.current = held
    const control = await fetchKeeperChatControl(keeper.name).finally(() => {
      if (steerReadDraft.current === held) steerReadDraft.current = null
    })
    if (!stillShown() || !isDraftOwned()) return null
    if (!control.ok && (control.error === 'workspace_unconfirmed' || chat.controlToken === null)) {
      draft.problem.value = 'Keeper 워크스페이스를 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.'
      return null
    }
    const token = (control.ok ? control.value.controlToken : null) ?? chat.controlToken
    const autonomousTurn = control.ok ? control.value.autonomousTurnToken : null
    if (token) {
      setControlToken(token)
    } else if (operations.isStreaming() || autonomousTurn !== null) {
      draft.problem.value = '실행 중인 턴에 끼어들려면 control token 이 필요합니다. 잠시 뒤 다시 시도하거나 Enter 로 보내세요.'
      return null
    }
    return { token, autonomousTurn }
  }

  /** Hands the message to the server's queue. The live stream goes on undisturbed. */
  const queueBehindTurn = async (message: OutgoingMessage, stillShown: () => boolean, clearDraft: () => void) => {
    const { operationId, user, assistant } = message
    const release = () => releaseSubmission(operationId, message.epoch, ['delivery', 'queue', 'waiting'])
    const settleRows = (deliveryState: ChatDeliveryState, errorDetail: string | undefined) => {
      messages.edit(keeper.name, (entries) => entries
        .filter((entry) => entry.id !== assistant.id)
        .map((entry) => (entry.id === user.id ? { ...entry, deliveryState, errorDetail } : entry)))
    }
    queueing.current = true
    setIsQueueing(true)
    chat.forceBottom()
    messages.write(keeper.name, (entries) => [...entries, user])
    clearDraft()
    focusComposer()
    let isAnswered = false
    try {
      track(message)
      const res = await enqueueKeeperChat({
        keeper: keeper.name,
        message: message.text,
        operationId,
        mode: { kind: 'queue' },
        attachments: message.attachments,
      })
      isAnswered = true
      if (res.rejected) {
        takeBack(message, `전송 실패: ${res.error}`)
        return
      }
      const gaveUp = res.error === 'session_epoch_changed' || res.error === 'aborted'
      if (res.accepted || gaveUp) {
        dropSubmission(operationId)
        if (res.accepted && isEpochCurrent(message.epoch)) notifySubmission(keeper.name, ['queue', 'waiting'])
      } else {
        release()
      }
      if (!stillShown()) return
      if (res.controlToken) setControlToken(res.controlToken)
      if (res.accepted) {
        const accepted = acceptedReplyState(res.state)
        settleRows(accepted.delivery, accepted.detail ?? undefined)
        refresh('queue', 'waiting')
        chat.onMutated()
      } else if (gaveUp) {
        return
      } else {
        // A transport break cannot establish whether the server recorded
        // the request. Observe the same ID without interrupting the live turn.
        updateEntry(user.id, (m) => ({ ...m, deliveryState: 'Confirming_delivery', errorDetail: undefined }))
        refresh('delivery', 'queue', 'waiting')
        chat.onMutated()
      }
    } finally {
      if (!isAnswered) release()
      queueing.current = false
      if (scope.isMounted()) setIsQueueing(false)
    }
  }

  /** Sends the message on this tab's live stream. A steer takes the stream over from the turn it interrupts. */
  const streamReply = async (
    message: OutgoingMessage,
    steer: SteerControl | null,
    stillShown: () => boolean,
    clearDraft: () => void,
  ) => {
    const { operationId, user, assistant } = message
    const run = ++streamRun.current
    // Steer (⌘↵) must interrupt the currently running turn. An autonomous turn the
    // turn row shows is named by its interrupt token; while it holds the Keeper,
    // this tab's own request cannot be running. Otherwise this tab's own request is
    // named by the batch execution id once bound (the request id before binding).
    // Read it BEFORE the new message takes the stream — the new message's own id
    // never matches a running turn, so with neither the target is `null`.
    const ownExecution = steer ? operations.streaming()?.executionId ?? null : null
    const target: SteerTarget | null = steer && steer.autonomousTurn !== null
      ? { kind: 'autonomous_turn', interruptToken: steer.autonomousTurn }
      : ownExecution !== null
        ? { kind: 'operation', operationId: ownExecution }
        : null
    const mode: ChatSubmitMode = steer?.token
      ? { kind: 'steer', controlToken: steer.token, target }
      : { kind: 'queue' }
    operations.beginStreaming(operationId)
    takeOverExecution(operationId)
    chat.forceBottom()
    messages.write(keeper.name, (entries) => [...entries, user, assistant])
    clearDraft()
    setIsStreaming(true)
    focusComposer()

    stream.current?.abort(STEERED_STREAM)
    const controller = new AbortController()
    stream.current = controller
    let isAccepted = false
    let isStarted = false
    let outcome: { readonly terminal: boolean; readonly error: string | null } = { terminal: false, error: null }
    const reply = createAssistantStream(streamHost, {
      assistantId: assistant.id,
      userId: user.id,
      initialAcceptedByServer: false,
      onServerAccepted: () => {
        isAccepted = true
        dropSubmission(operationId)
      },
      updateAssistant: (update) => updateEntry(assistant.id, update),
      updateExistingAssistant: (update) => updateEntry(assistant.id, update),
      onBatchBound: (memberId, executionId) => {
        if (memberId !== operationId) return
        operations.bindStreaming({ operationId, executionId })
        takeOverExecution(executionId)
        updateEntry(assistant.id, (entry) => ({ ...entry, replyOperationId: executionId }))
      },
      // The history can have been read before this row knew its turn, and the row stands beside the stored one then.
      onWaiting: () => refresh('history'),
    })
    try {
      outcome = await streamKeeperChat({
        keeper: keeper.name,
        message: message.text,
        operationId,
        mode,
        attachments: message.attachments,
        signal: controller.signal,
        onRequestStarted: () => {
          isStarted = true
          track(message)
        },
        callbacks: {
          ...reply.callbacks,
          onRefused: (reason) => takeBack(message, `전송 실패: ${reason}`),
        },
      })
    } finally {
      if (outcome.terminal) {
        dropSubmission(operationId)
      } else if (!isAccepted && isStarted) {
        releaseSubmission(operationId, message.epoch)
      }
      const holdsStream = streamRun.current === run
      const wasSteered = controller.signal.reason === STEERED_STREAM
      // A steer leaves the prior reply in this view, including text already read.
      if (stillShown() && ((holdsStream && !controller.signal.aborted) || wasSteered)) {
        reply.flushAndCancel()
      } else {
        reply.cancelPending()
      }
      if (holdsStream) {
        operations.endStreaming()
        if (scope.isMounted()) setIsStreaming(false)
      }
    }
    if (
      !stillShown()
      || streamRun.current !== run
      || outcome.error === 'session_epoch_changed'
      || outcome.error === 'aborted'
    ) {
      return
    }

    // Mid-stream cut without RUN_FINISHED -> explicit HTTP rejection already
    // returned terminal=true via onError. Any non-terminal cut here either had
    // acceptance confirmed or dropped mid-transport with uncertain server receipt;
    // reconcile against journal + queue by operationId before concluding Failed.
    if (!outcome.terminal && !controller.signal.aborted) {
      if (isAccepted) {
        updateEntry(user.id, (m) => (m.deliveryState === 'Sending' ? { ...m, deliveryState: 'Delivered' } : m))
        updateEntry(assistant.id, (m) => ({ ...m, cutStream: true, deliveryState: 'Confirming_delivery' }))
        await recoverCut(assistant.id, operationId)
      } else if (isStarted) {
        updateEntry(user.id, (m) => ({ ...m, deliveryState: 'Confirming_delivery' }))
        updateEntry(assistant.id, (m) => ({ ...m, cutStream: true, deliveryState: 'Confirming_delivery' }))
        refresh('delivery')
      } else {
        takeBack(message, HIDDEN_BEFORE_SENT)
      }
    }
    if (!stillShown()) return
    refresh('history', 'queue', 'waiting')
    chat.onMutated()
  }

  /** What `/btw`, `/승인` and `/거절` do. They never reach the Keeper as a message. `null` when the text is a message. */
  const commandOf = (text: string, submittedText: string): (() => Promise<unknown>) | null => {
    if (/^\/btw(?:\s|$)/.test(text)) {
      const question = text.slice('/btw'.length).trim()
      return async () => {
        draft.text.value = ''
        if (question) await chat.btw.ask(question)
        else chat.btw.open()
      }
    }
    const approval = parseApprovalCommand(text)
    if (approval === null) return null
    return async () => {
      const used = await chat.approvalsRef.current?.run(approval)
      if (used && draft.text.peek() === submittedText) draft.text.value = ''
    }
  }

  const submit = async (intent: SendIntent) => {
    if (queueing.current || !isDraftOwned()) return
    const submittedText = draft.text.peek()
    const submittedItems = draft.attachments.peek()
    const held = steerReadDraft.current
    if (held !== null && held.text === submittedText && held.items === submittedItems) return
    draft.problem.value = null
    if (hasUploadingAttachments(submittedItems)) {
      draft.problem.value = '첨부 파일 업로드가 완료된 뒤 전송하세요.'
      return
    }
    // The box itself says what to do with a file that failed.
    if (hasFailedAttachments(submittedItems)) return
    const text = submittedText.trim()
    const attachments = readyAttachmentsOf(submittedItems)
    if (!text && attachments.length === 0) return
    const command = commandOf(text, submittedText)
    if (command !== null) {
      await command()
      return
    }

    const stillShown = scope.hold(keeper.name)
    const operationId = returnedOperationId(draft) ?? `op-${randomUuid()}`
    const message = outgoingMessage(operationId, text, attachments, (reason) =>
      returnMessage(draft, { operationId, text: submittedText, attachments: submittedItems, reason }))
    const clearDraft = () => {
      draft.returned = null
      if (draft.text.peek() !== submittedText || draft.attachments.peek() !== submittedItems) return
      revokeComposerPreviews(submittedItems)
      draft.attachments.value = []
      draft.text.value = ''
    }
    // Only a steer waits here. A queued message takes the stream in the same
    // tick as the key press, so a second press finds it taken.
    let steer: SteerControl | null = null
    if (intent === 'steer') {
      steer = await readSteerControl(submittedText, submittedItems, stillShown)
      if (steer === null || !stillShown()) return
      if (document.hidden) {
        // The running answer keeps its stream and goes on once the tab is shown.
        draft.problem.value = HIDDEN_BEFORE_SENT
        return
      }
    }
    if (intent === 'queue' && operations.isStreaming()) {
      await queueBehindTurn(message, stillShown, clearDraft)
    } else {
      await streamReply(message, steer, stillShown, clearDraft)
    }
  }

  return {
    isStreaming,
    isQueueing,
    submit,
    recoverCut,
    abortStream: useCallback((reason?: string) => stream.current?.abort(reason), []),
    abandon: useCallback(() => {
      streamRun.current += 1
      operations.endStreaming()
      queueing.current = false
      steerReadDraft.current = null
      stream.current?.abort()
    }, [operations]),
  }
}
