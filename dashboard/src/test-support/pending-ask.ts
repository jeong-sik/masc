import type { PendingAskItem } from '../shell/shell-state'

/** A Keeper's open question as the shell keeps it: one question that takes one of two choices. */
export function makePendingAsk(over: Partial<PendingAskItem> = {}): PendingAskItem {
  const prompt = over.prompt ?? '지금 배포할까요?'
  return {
    askId: 'ask-1',
    keeper: 'sangsu',
    askedAt: 1_797_000_000,
    context: null,
    prompt,
    questionCount: 1,
    questions: [{
      questionId: 'q1',
      header: '배포',
      prompt,
      mode: 'single',
      freeTextHint: null,
      choices: [
        { choiceId: 'c1', label: '배포', description: null },
        { choiceId: 'c2', label: '보류', description: null },
      ],
    }],
    revision: 'ask-1:1',
    returnsTo: 'KEEPER',
    pushedToOperator: null,
    viewerCanAnswer: true,
    workspaceId: 'default',
    ...over,
  }
}
