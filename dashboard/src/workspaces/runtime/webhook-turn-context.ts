import { err, ok, type Result } from '../../lib/result'
import { pointerText, readPointer, type WebhookCondition } from './webhook-condition'
import type { WebhookProtocol } from './webhook-protocols'

type PullContext = 'github_public_pull_request_receipt' | 'github_public_pull_request'
export type TurnContext = PullContext | readonly string[]
export type ContextDraft =
  | { kind: 'none'; paths?: string }
  | { kind: 'fields'; paths: string }
  | { kind: PullContext; paths?: string }

export function isPullContext(value: unknown): value is PullContext {
  return value === 'github_public_pull_request_receipt' || value === 'github_public_pull_request'
}

export function decodeTurnContext(value: unknown, source: string): TurnContext | null {
  if (value === null || value === undefined) return null
  if (isPullContext(value)) return value
  if (Array.isArray(value) && value.length > 0
    && value.every((p): p is string => typeof p === 'string' && readPointer(pointerText(p)) === p)
    && new Set(value).size === value.length) return value
  throw new Error(`${source}의 turn_context를 읽을 수 없습니다.`)
}

export function contextDraft(value: TurnContext | null | undefined): ContextDraft {
  if (!value) return { kind: 'none' }
  if (isPullContext(value)) return { kind: value }
  return { kind: 'fields', paths: value.map(pointerText).join('\n') }
}

export function contextLabel(value: TurnContext): string {
  switch (value) {
    case 'github_public_pull_request_receipt': return '공개 GitHub PR · 수신 정보만'
    case 'github_public_pull_request': return '공개 GitHub PR · 수신 커밋과 최신 상태'
    default: return value.map(pointerText).join(' · ')
  }
}

export function readTurnContext(
  draft: ContextDraft,
  protocol: WebhookProtocol,
  identity: 'installation' | 'keeper',
  condition: WebhookCondition,
): Result<TurnContext | null, string> {
  switch (draft.kind) {
    case 'none': return ok(null)
    case 'fields': {
      const paths: string[] = []
      for (const field of draft.paths.split('\n')) {
        if (field === '') continue
        const path = readPointer(field)
        if (path === null) return err('경로는 /로 시작해야 합니다. 끝에 공백이 있으면 경로 전체를 JSON 문자열로 적어 주세요.')
        if (paths.includes(path)) return err(`Keeper에게 보낼 경로가 겹칩니다. ${field}`)
        paths.push(path)
      }
      return paths.length ? ok(paths) : err('Keeper에게 보낼 경로를 하나 이상 적어 주세요.')
    }
    case 'github_public_pull_request_receipt':
    case 'github_public_pull_request': {
      if (protocol !== 'github_v1' || identity !== 'installation') {
        return err('공개 PR 정보는 GitHub 설치 공용 연결에서만 쓸 수 있습니다.')
      }
      const slug = condition['/repository/full_name']
      const action = condition['/action']
      if (typeof slug !== 'string' && !(typeof slug === 'object' && 'oneOf' in slug && slug.oneOf.length === 1)) {
        return err('전달 조건에 /repository/full_name 경로와 저장소 한 곳을 지정하세요.')
      }
      if (typeof action !== 'string' && !(typeof action === 'object' && 'oneOf' in action)) {
        return err('전달 조건에 /action 경로와 받을 동작을 지정하세요.')
      }
      return ok(draft.kind)
    }
  }
}
