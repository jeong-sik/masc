import { useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { graphql, useMutation } from 'react-relay'
import type {
  BoardSubBoardAccess, BoardSubBoardCreateMutation,
} from '../../../__generated__/BoardSubBoardCreateMutation.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'

const mutation = graphql`
  mutation BoardSubBoardCreateMutation($input: CreateBoardSubBoardInput!) {
    createBoardSubBoard(input: $input) {
      __typename
      ... on BoardSubBoard {
        id
        slug
        name
      }
      ... on BoardSubBoardCreationUnconfirmed {
        detail
      }
      ... on BoardWriteFailed {
        detail
      }
    }
  }
`

type Access = Exclude<BoardSubBoardAccess, '%future added value'>
interface Draft {
  readonly slug: string
  readonly name: string
  readonly description: string
  readonly access: Access
  readonly members: string
}
const initial: Draft = { slug: '', name: '', description: '', access: 'OPEN', members: '' }

type Result =
  | { readonly kind: 'created', readonly name: string, readonly slug: string }
  | { readonly kind: 'refused' | 'unconfirmed', readonly detail: string }

export function BoardSubBoard(props: {
  readonly open: boolean
  readonly onClose: () => void
  readonly onRefresh: (reason: 'press' | 'uncertain-write') => void
  readonly onPick: (slug: string) => void
}) {
  const [commit, sending] = useMutation<BoardSubBoardCreateMutation>(mutation)
  const [draft, setDraft] = useState(initial)
  const [result, setResult] = useState<Result | null>(null)
  const inFlight = useRef(false)
  const change = (patch: Partial<Draft>) => {
    setDraft(now => ({ ...now, ...patch }))
    setResult(null)
  }
  const { access } = draft
  const name = draft.name.trim()
  const slug = draft.slug.trim()
  const members = access === 'MEMBERS_ONLY'
    ? Array.from(new Set(draft.members.split('\n').map(line => line.trim()).filter(Boolean)))
    : []
  const empty = name === '' || slug === '' || (access === 'MEMBERS_ONLY' && members.length === 0)

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (empty || sending || inFlight.current) return
    inFlight.current = true
    setResult(null)
    const epoch = currentSessionEpoch()
    const uncertain = (detail: string) => {
      if (!isEpochCurrent(epoch)) return
      setResult({ kind: 'unconfirmed', detail })
      props.onRefresh('uncertain-write')
    }
    commit({
      variables: { input: { name, slug, description: draft.description.trim(), access, members } },
      onError: error => {
        inFlight.current = false
        uncertain(error.message)
      },
      onCompleted: ({ createBoardSubBoard: answer }, errors) => {
        inFlight.current = false
        if (!isEpochCurrent(epoch)) return
        const error = errors?.[0]
        if (error) return uncertain(error.message)
        switch (answer.__typename) {
          case 'BoardSubBoard':
            // A late response must not send a post draft to another destination.
            setResult({ kind: 'created', name: answer.name, slug: answer.slug })
            setDraft(initial)
            props.onClose()
            props.onRefresh('press')
            return
          case 'BoardWriteFailed':
            setResult({ kind: 'refused', detail: answer.detail })
            return
          case 'BoardSubBoardCreationUnconfirmed':
            return uncertain(answer.detail)
          default: {
            const unknown: '%other' = answer.__typename
            void unknown
            return uncertain('서버 응답을 읽지 못했습니다.')
          }
        }
      },
    })
  }

  const feedback = result === null ? null : result.kind === 'created' ? html`
    <div className="kn-notice kn-inset" role="status">
      <span>${result.name} 게시판을 만들었습니다.</span>
      <button type="button" className="btn-ghost btn-sm" onClick=${() => {
        setResult(null)
        props.onPick(result.slug)
      }}>/${result.slug} 열기</button>
    </div>
  ` : html`
    <div className="kn-notice kn-notice--err kn-inset" role="alert">
      ${result.kind === 'unconfirmed'
        ? '게시판이 만들어졌는지 확인하지 못했습니다. 다시 보내기 전에 목록을 확인하세요.'
        : '하위 게시판을 만들 수 없습니다.'} ${result.detail}
    </div>
  `
  if (!props.open) return feedback
  const choice = (value: Access, label: string) => html`
    <label className="kn-body-sm">
      <input type="radio" name="writers" value=${value} checked=${access === value}
        disabled=${sending} onChange=${() => change({ access: value })} />
      ${label}
    </label>
  `
  return html`
    <form aria-label="하위 게시판 만들기" className="kn-section kn-inset" onSubmit=${submit}>
      <h2 className="kn-section-title">하위 게시판 만들기</h2>
      <label className="kn-field">
        <span className="kn-field-label">게시판 제목</span>
        <input className="kn-input" required disabled=${sending} value=${draft.name}
          onInput=${(e: ChangeEvent<HTMLInputElement>) => change({ name: e.currentTarget.value })} />
      </label>
      <label className="kn-field">
        <span className="kn-field-label">짧은 이름 (주소)</span>
        <input className="kn-input" required disabled=${sending} value=${draft.slug} placeholder="team-notes"
          autoCapitalize="none" spellCheck=${false}
          onInput=${(e: ChangeEvent<HTMLInputElement>) => change({ slug: e.currentTarget.value })} />
      </label>
      <p className="kn-body-sm">제목은 같아도 됩니다. 짧은 이름은 한 게시판만 쓸 수 있습니다. 영문이나 숫자로 시작해 64자까지 씁니다. -와 _도 쓸 수 있습니다. 영문은 소문자로 저장합니다.</p>
      <label className="kn-field">
        <span className="kn-field-label">설명 (선택)</span>
        <input className="kn-input" disabled=${sending} value=${draft.description}
          onInput=${(e: ChangeEvent<HTMLInputElement>) => change({ description: e.currentTarget.value })} />
      </label>
      <div className="kn-field kn-board-scope" role="radiogroup" aria-label="글과 댓글을 쓸 사람">
        <span className="kn-field-label">글과 댓글을 쓸 사람</span>
        ${choice('OPEN', '모든 구성원')}
        ${choice('MEMBERS_ONLY', '나와 지정한 구성원')}
        ${choice('OWNER_ONLY', '나만')}
      </div>
      ${access === 'MEMBERS_ONLY' && html`
        <label className="kn-field">
          <span className="kn-field-label">작성할 구성원 또는 Keeper의 ID</span>
          <textarea className="kn-textarea kn-textarea--reply" required rows=${2}
            placeholder="한 줄에 하나씩 입력하세요" disabled=${sending} value=${draft.members}
            onInput=${(e: ChangeEvent<HTMLTextAreaElement>) => change({ members: e.currentTarget.value })} />
        </label>
      `}
      <p className="kn-body-sm">이 설정은 읽는 사람을 제한하지 않습니다. 같은 주소에 이미 올라온 글의 새 댓글에도 적용됩니다.</p>
      ${feedback}
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${sending || empty}>${sending ? '만드는 중…' : '만들기'}</button>
        <button type="button" className="btn-ghost" onClick=${props.onClose}>접기</button>
      </div>
    </form>
  `
}
