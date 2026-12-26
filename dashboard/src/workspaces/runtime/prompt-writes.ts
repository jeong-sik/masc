/**
 * Saving a text over a shared prompt, and dropping a saved text.
 *
 * - A write names the revision of what it replaces, as the screen has it. Once that is another text the server writes
 *   nothing and answers with the prompt as it is now (`PromptOverrideMoved`).
 * - An answer holds the prompt a write changed, and every view of it follows the Relay store, so the list is not read
 *   again. A list read that is out may have sampled the prompts before the write, and is replaced.
 * - Without an answer, or with one that cannot be read, nobody knows whether the text was written: the list is read
 *   again, and the prompt stays read-only until that read ends.
 * - A write is not part of a component: another prompt can be picked, or the page left, while it is out.
 */

import { commitMutation, graphql, type GraphQLTaggedNode, type MutationParameters } from 'relay-runtime'
import type { PromptWritesAnswer_prompt$key } from '../../__generated__/PromptWritesAnswer_prompt.graphql'
import type {
  PromptWritesDeleteMutation,
  PromptWritesDeleteMutation$data,
} from '../../__generated__/PromptWritesDeleteMutation.graphql'
import type {
  PromptWritesSaveMutation,
  PromptWritesSaveMutation$data,
} from '../../__generated__/PromptWritesSaveMutation.graphql'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiErrorOf, getRelayEnvironment } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { pushShellToast } from '../../shell/shell-state'
import { beginPromptWrite, finishPromptWrite, writeEndText, type PromptWriteAct, type PromptWriteEnd } from './prompt-edits'
import { promptName } from './prompt-names'
import { promptsRead, rereadPrompts } from './prompts-read'
import { failureOutcome } from './write-outcome'

/** What every view of a prompt reads. */
void graphql`
  fragment PromptWritesAnswer_prompt on PromptItem {
    ...PromptsTabPrompt_prompt
    ...PromptDetail_prompt
    ...PresetDetailPrompt_prompt
    override {
      ...PromptsHeldBackText_override
    }
  }
`

const saveMutation = graphql`
  mutation PromptWritesSaveMutation($input: SavePromptOverrideInput!) {
    savePromptOverride(input: $input) {
      __typename
      ... on PromptOverrideSaved {
        prompt {
          ...PromptWritesAnswer_prompt
        }
        curatorRefresh {
          state
          detail
        }
      }
      ... on PromptOverrideMoved {
        prompt {
          ...PromptWritesAnswer_prompt
        }
      }
      ... on PromptOverrideRefused {
        reason
      }
    }
  }
`

const deleteMutation = graphql`
  mutation PromptWritesDeleteMutation($input: DeletePromptOverrideInput!) {
    deletePromptOverride(input: $input) {
      __typename
      ... on PromptOverrideDeleted {
        deletedId @deleteRecord
        prompt {
          source
          ...PromptWritesAnswer_prompt
        }
        curatorRefresh {
          state
          detail
        }
      }
      ... on PromptOverrideMoved {
        prompt {
          ...PromptWritesAnswer_prompt
        }
      }
      ... on PromptOverrideRefused {
        reason
      }
    }
  }
`

type Saved = Extract<PromptWritesSaveMutation$data['savePromptOverride'], { readonly __typename: 'PromptOverrideSaved' }>
type Deleted = Extract<PromptWritesDeleteMutation$data['deletePromptOverride'], { readonly __typename: 'PromptOverrideDeleted' }>

/** What the answer says became of a write. */
type Outcome =
  | { readonly kind: 'written'; readonly said: string }
  /** Nothing was written: the text is not the one on the screen. `isGone`: no prompt has the key any more. */
  | { readonly kind: 'moved'; readonly isGone: boolean }
  | PromptWriteEnd

function withCuratorNote(said: string, refresh: Saved['curatorRefresh']): string {
  if (refresh == null) return said
  switch (refresh.state) {
    case 'QUEUED':
      return `${said}. 공유 기억을 새 글로 다시 정리하도록 대기열에 넣었습니다.`
    case 'NO_OWNER':
      return `${said}. 공유 기억을 정리하는 Keeper가 없어서 다시 정리하지 않습니다.`
    case 'UNAVAILABLE':
      return `${said}. 공유 기억을 다시 정리하도록 넣지 못했습니다: ${refresh.detail ?? ''}`
    default:
      return `${said}. 공유 기억을 다시 정리하는지는 알 수 없습니다 (${refresh.state}).`
  }
}

function deletedText(key: string, prompt: Deleted['prompt']): string {
  if (prompt == null) return `저장한 글을 지웠습니다: ${promptName(key)}`
  return prompt.source === 'MISSING'
    ? `저장한 글을 지웠습니다. 파일에도 글이 없습니다: ${promptName(key)}`
    : `이제 기본 글을 씁니다: ${promptName(key)}`
}

/** `prompt` is the one that has the key now. */
const moved = (prompt: PromptWritesAnswer_prompt$key | null | undefined): Outcome => ({ kind: 'moved', isGone: prompt == null })

const unknownAnswer = (typename: string): Outcome => ({ kind: 'unknown', why: `알 수 없는 응답: ${typename}` })

/** Only a refusal says that nothing was written. GraphQL answers 200 whatever became of the write, so an answer that cannot be read says nothing. */
function outcomeOfFailure(act: PromptWriteAct, error: ApiError): Outcome {
  return failureOutcome(error.kind) === 'refused'
    ? { kind: 'refused', act, why: error.message }
    : { kind: 'unknown', why: error.message }
}

function commit<M extends MutationParameters>(
  mutation: GraphQLTaggedNode,
  variables: M['variables'],
): Promise<Result<M['response'], ApiError>> {
  return new Promise((resolve) => {
    commitMutation<M>(getRelayEnvironment(), {
      mutation,
      variables,
      onCompleted: (answer) => resolve(ok(answer)),
      onError: (error) => resolve(err(apiErrorOf(error))),
    })
  })
}

/** Sends one write for `key`, unless one is out, and tells the operator how it ended. */
async function write<M extends MutationParameters>(
  key: string,
  act: PromptWriteAct,
  mutation: GraphQLTaggedNode,
  variables: M['variables'],
  outcomeOf: (answer: M['response']) => Outcome,
): Promise<void> {
  const epoch = currentSessionEpoch()
  if (!canAccessAdmin(authSession.peek()) || !beginPromptWrite(epoch, key)) return
  const res = await commit<M>(mutation, variables)
  if (!isEpochCurrent(epoch)) return
  const outcome = res.ok ? outcomeOf(res.value) : outcomeOfFailure(act, res.error)
  const name = promptName(key)
  switch (outcome.kind) {
    case 'written':
      if (resourceCache.isFetching(promptsRead.key)) void promptsRead.refresh('manual')
      finishPromptWrite(epoch, key, undefined, act === 'save')
      pushShellToast(outcome.said, 'success')
      return
    case 'moved':
      void promptsRead.refresh('manual')
      if (act === 'delete') {
        const end: PromptWriteEnd = { kind: 'refused', act, why: '그사이 글이 바뀌었습니다. 지금 글을 확인해 주세요.' }
        finishPromptWrite(epoch, key, end, false)
        pushShellToast(`${name}: ${writeEndText(end)}`, 'warning')
        return
      }
      // The editor shows the new text beside the draft (`prompt-detail.ts`).
      finishPromptWrite(epoch, key, undefined, false)
      pushShellToast(
        outcome.isGone
          ? `${name}: 이제 없는 프롬프트라 저장하지 않았습니다.`
          : `${name}: 그사이 글이 바뀌어 저장하지 않았습니다. 지금 글과 비교한 뒤 다시 저장해 주세요.`,
        'warning',
      )
      return
    case 'refused':
      finishPromptWrite(epoch, key, outcome, false)
      pushShellToast(`${name}: ${writeEndText(outcome)}`, 'error')
      return
    case 'unknown': {
      const isListRead = await rereadPrompts()
      if (!isEpochCurrent(epoch)) return
      finishPromptWrite(epoch, key, outcome, false)
      pushShellToast(`${name}: ${writeEndText(outcome)} ${isListRead ? '목록을 다시 읽었습니다.' : '목록도 다시 읽지 못했습니다.'}`, 'warning')
    }
  }
}

/** Saves `value` over the prompt as the screen has it. */
export function savePrompt(
  prompt: { readonly id: string; readonly key: string; readonly revision: string },
  value: string,
): Promise<void> {
  return write<PromptWritesSaveMutation>(
    prompt.key,
    'save',
    saveMutation,
    { input: { expectedRevision: prompt.revision, promptId: prompt.id, value } },
    ({ savePromptOverride: answer }) => {
      switch (answer.__typename) {
        case 'PromptOverrideSaved':
          return { kind: 'written', said: withCuratorNote(`저장했습니다: ${promptName(prompt.key)}`, answer.curatorRefresh) }
        case 'PromptOverrideMoved':
          return moved(answer.prompt)
        case 'PromptOverrideRefused':
          return { kind: 'refused', act: 'save', why: answer.reason }
        default:
          return unknownAnswer(answer.__typename)
      }
    },
  )
}

/** Drops a saved text, in force or not, as the screen has it. */
export function dropSavedPrompt(saved: { readonly id: string; readonly key: string; readonly revision: string }): Promise<void> {
  return write<PromptWritesDeleteMutation>(
    saved.key,
    'delete',
    deleteMutation,
    { input: { expectedRevision: saved.revision, overrideId: saved.id } },
    ({ deletePromptOverride: answer }) => {
      switch (answer.__typename) {
        case 'PromptOverrideDeleted':
          return { kind: 'written', said: withCuratorNote(deletedText(saved.key, answer.prompt), answer.curatorRefresh) }
        case 'PromptOverrideMoved':
          return moved(answer.prompt)
        case 'PromptOverrideRefused':
          return { kind: 'refused', act: 'delete', why: answer.reason }
        default:
          return unknownAnswer(answer.__typename)
      }
    },
  )
}
