/** Writes a new post. What was typed stays while the form is closed. */

import { useRef, useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { graphql, useMutation } from 'react-relay'
import type { BoardPostComposerCreateMutation } from '../../../__generated__/BoardPostComposerCreateMutation.graphql'
import { AttachmentComposer } from '../../../components/attachments'
import { authSession, canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { tellWriteResult } from '../write-feedback'
import { useBoardDraft } from './board-draft'
import { DirectRecovery, firstSend, PreviousDirectPosts, type Recovery, useDirectPost } from './board-direct'
import { addressedBody, BoardPersonalReaders, readerLabel, type PersonalReader } from './board-personal-readers'

const createMutation = graphql`
  mutation BoardPostComposerCreateMutation($input: CreateBoardPostInput!) {
    createBoardPost(input: $input) {
      __typename
      ... on BoardPostCreated {
        post {
          id
        }
      }
      ... on BoardPostCreationUnconfirmed {
        detail
      }
      ... on BoardWriteFailed {
        detail
      }
    }
  }
`

type Readers =
  | { readonly kind: 'workspace' }
  | { readonly kind: 'direct', readonly chosen: readonly PersonalReader[], readonly confirmed: readonly string[] | null }

const workspace: Readers = { kind: 'workspace' }
const unchecked = (chosen: readonly PersonalReader[]): Readers => ({ kind: 'direct', chosen, confirmed: null })

interface Draft {
  readonly readers: Readers
  readonly title: string
  readonly destination: { readonly source: 'filter' | 'author', readonly hearth: string }
  readonly body: string
}

export function BoardPostComposer(props: {
  readonly openedAt: string | null
  readonly picked: string
  readonly destinations: string
  readonly onOpen: () => void
  readonly onClose: () => void
  /** The Board has the post, or may have it. */
  readonly onPosted: () => void
}) {
  const [commit, posting] = useMutation<BoardPostComposerCreateMutation>(createMutation)
  const direct = useDirectPost()
  const sending = posting || direct.sending || direct.checking
  const { draft, setDraft, files, revision } = useBoardDraft<Draft | null>(null, { open: props.openedAt !== null })
  const [failure, setFailure] = useState<string | null>(null)
  const pending = useRef(false)
  const form = useRef<HTMLFormElement>(null)
  if (props.openedAt === null) {
    if (direct.sending) return html`<div className="kn-notice" role="status">게시 결과를 기다리고 있습니다.</div>`
    if (!direct.recoveries.length) return null
    return html`
      <button type="button" className="btn-ghost" onClick=${props.onOpen}>
        이전 글 전송 결과 확인 (${direct.recoveries.length}건)
      </button>
    `
  }
  const initial: Draft = { readers: workspace, title: '', destination: { source: 'filter', hearth: props.openedAt }, body: '' }
  // Erasing everything releases only an inherited destination. Choosing a
  // destination (even an empty one) is an edit in its own right.
  const resume = (now: Draft | null): Draft => {
    if (now === null) return initial
    if (now.destination.source === 'author' || now.title || now.body || files.items.length) return now
    return { ...initial, readers: now.readers }
  }
  const { title, destination: { hearth }, body, readers } = resume(draft)
  const restricted = readers.kind === 'direct'
  const chosen = restricted ? readers.chosen : []
  const targets = restricted ? readers.confirmed : null
  const text = { title: title.trim(), body: addressedBody(chosen, body.trim()) }
  const fields = { ...text, hearth: hearth.trim() || null }
  const recovery = restricted ? direct.recoveryFor(fields) : null
  const epoch = currentSessionEpoch()
  const change = (part: Partial<Draft>) => {
    setDraft(now => {
      const before = resume(now)
      return { ...before, readers: before.readers.kind === 'direct' ? unchecked(before.readers.chosen) : workspace, ...part }
    })
    setFailure(null)
  }
  const choose = (value: string) => change({ destination: { source: 'author', hearth: value } })
  const empty = title.trim() === '' || body.trim() === ''

  const send = (action: 'submit' | 'confirm' | Recovery) => {
    if (!isEpochCurrent(epoch) || !canWriteWorkspaceContent(authSession.peek())) return
    const submittedForm = form.current
    if (sending || pending.current || !submittedForm) return
    const check = typeof action === 'object' ? action : null
    // Checking another send owns only that receipt, never the open draft.
    const previous = check && check !== recovery ? check.input : null
    if (!check) {
      if (files.blocked || (restricted && files.items.length > 0)) return
      if (recovery || action !== (targets ? 'confirm' : 'submit')) return
      setFailure(empty ? '제목과 본문을 입력하세요.' : null)
      if (empty) return
    } else if (!previous) setFailure(null)
    pending.current = true
    const submitted = revision.current
    const current = () => isEpochCurrent(epoch) && revision.current === submitted && form.current === submittedForm
    if (restricted && targets === null && !check) {
      void direct.preview(text).then(answer => {
        pending.current = false
        if (!current()) return
        if (answer?.__typename === 'BoardAudienceTargets' && answer.targets.length > 0) {
          if (!chosen.every(k => answer.targets.includes(k.engine_name))) {
            setFailure('선택한 Keeper와 확인된 수신자가 다릅니다. 내 Keeper 목록을 다시 읽고 확인하세요.')
            return
          }
          change({ readers: { kind: 'direct', chosen, confirmed: answer.targets } })
        } else {
          setFailure(answer?.__typename === 'BoardDirectRecipientsUnavailable'
            ? answer.detail : '수신자를 확인하지 못했습니다.')
        }
      }, () => {
        pending.current = false
        if (current()) setFailure('수신자를 확인하지 못했습니다. 다시 확인하세요.')
      })
      return
    }
    const attempt = check ? check.input : targets ? firstSend(fields, targets) : null
    const tell = (what: string) => {
      if (!isEpochCurrent(epoch)) return
      if (previous) {
        tellWriteResult(epoch, `「${previous.title}」 ${what}`, 'error')
        return
      }
      if (restricted && revision.current === submitted) change({ readers: unchecked(chosen) })
      const told = revision.current === submitted ? what : `「${title.trim()}」 ${what}`
      if (form.current === submittedForm) setFailure(told)
      else tellWriteResult(epoch, told, 'error')
    }
    const uncertain = (detail: string) => {
      pending.current = false
      if (!isEpochCurrent(epoch)) return
      if (attempt) direct.remember(attempt, false)
      tell(attempt ? `게시 여부를 확인하지 못했습니다. ${detail}`
        : `게시글이 올라갔는지 확인하지 못했습니다. 다시 보내기 전에 목록을 보세요. ${detail}`)
      props.onPosted()
    }
    const finish = (answer: BoardPostComposerCreateMutation['response']['createBoardPost'], error?: string) => {
      pending.current = false
      if (!isEpochCurrent(epoch)) return
      if (error !== undefined) return uncertain(error)
      switch (answer.__typename) {
        case 'BoardPostCreated':
          if (check) direct.forget(check.input.submission.id)
          tellWriteResult(epoch, check ? '게시판에서 보낸 글을 확인했습니다.' : '게시글을 작성했습니다.', 'success')
          if (!previous && revision.current === submitted) {
            setDraft(null)
            files.clear()
            props.onClose()
          }
          props.onPosted()
          return
        case 'BoardPostCreationUnconfirmed': return uncertain(answer.detail)
        case 'BoardWriteFailed':
          if (check) {
            direct.remember(check.input, true)
            return tell(`전송 결과를 확인할 수 없습니다. ${answer.detail}`)
          }
          return tell(`게시글 작성 실패: ${answer.detail}`)
        default: {
          const unnamed: '%other' = answer.__typename
          void unnamed
          return uncertain(attempt ? '이 탭을 닫기 전에 전송 결과를 확인하세요.' : '화면을 새로고침하세요.')
        }
      }
    }
    if (attempt) {
      direct.send(attempt, finish, uncertain)
    } else {
      commit({
        variables: { input: { ...fields, attachmentIds: files.ids } },
        onError: error => uncertain(error.message),
        onCompleted: (data, errors) => finish(data.createBoardPost, errors?.[0]?.message),
      })
    }
  }
  const submit = (event: FormEvent | KeyboardEvent) => {
    event.preventDefault()
    send('submit')
  }

  return html`
    <form ref=${form} aria-label="새 게시글 작성" className="kn-section kn-inset" onSubmit=${submit}>
      <h2 className="kn-section-title">새 게시글 작성</h2>
      <${PreviousDirectPosts} entries=${direct.recoveries} current=${recovery} busy=${sending} check=${send} />
      <input
        type="text"
        className="kn-input"
        aria-label="게시글 제목"
        required
        placeholder="제목"
        value=${title}
        onInput=${(event: ChangeEvent<HTMLInputElement>) => change({ title: event.currentTarget.value })}
      />
      <label className="kn-field">
        <span className="kn-field-label">게시 위치</span>
        <input
          type="text"
          className="kn-input"
          list=${props.destinations}
          placeholder="Hearth / Sub-board (선택, 예: engineering)"
          value=${hearth}
          onInput=${(event: ChangeEvent<HTMLInputElement>) => choose(event.currentTarget.value)}
        />
      </label>
      ${props.picked !== '' && props.picked !== hearth.trim() && html`
        <div className="kn-actions">
          <span className="kn-body-sm">지금 보고 있는 게시판은 ${props.picked}입니다.</span>
          <button type="button" className="btn-ghost" onClick=${() => choose(props.picked)}>
            ${props.picked}에 게시하도록 변경
          </button>
        </div>
      `}
      <div className="kn-field kn-board-scope" role="radiogroup" aria-label="글과 댓글을 읽을 사람">
        <span className="kn-field-label">글과 댓글을 읽을 사람</span>
        <label className="kn-body-sm">
          <input type="radio" name="readers" checked=${!restricted} disabled=${sending}
            onChange=${() => change({ readers: workspace })} />
          작업공간 구성원 모두
        </label>
        <label className="kn-body-sm">
          <input type="radio" name="readers" checked=${restricted} disabled=${sending || files.items.length > 0}
            onChange=${() => change({ readers: unchecked([]) })} />
          지정한 수신자
        </label>
      </div>
      ${restricted ? html`
        <p className="kn-body-sm">제목이나 본문에 @와 Keeper 이름을 직접 적어도 됩니다. 작성자, 수신자와 해당 Keeper의 소유자가 글과 댓글을 읽습니다. 파일은 첨부할 수 없습니다.</p>
        <${BoardPersonalReaders} chosen=${chosen} disabled=${sending}
          onChange=${(next: readonly PersonalReader[]) => change({ readers: unchecked(next) })} />
      ` : html`
        <p className="kn-body-sm">이 작업공간의 구성원 모두가 읽을 수 있습니다. @로 지목해도 읽는 사람은 제한되지 않습니다.</p>
        ${files.items.length > 0 && html`<p className="kn-body-sm">수신자를 지정하려면 첨부 파일을 먼저 빼세요.</p>`}
      `}
      <${AttachmentComposer}
        items=${files.items}
        onFilesAdded=${() => setDraft(resume)}
        onChange=${files.setItems}
        disabled=${sending || restricted}
        showTrigger=${!restricted}
        triggerLabel="이미지 · 파일 첨부"
        onError=${setFailure}
      >
        <textarea
          className="kn-textarea"
          aria-label="게시글 본문"
          required
          placeholder=${restricted ? 'Markdown 본문 (필수 · ⌘↵ 수신자 확인)' : 'Markdown 본문 (필수 · 이미지 붙여넣기/드롭 지원 · ⌘↵ 게시)'}
          value=${body}
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => change({ body: event.currentTarget.value })}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !isImeComposing(event) && !event.repeat) submit(event)
          }}
        />
      <//>
      ${failure && html`<div className="kn-notice kn-notice--err" role="alert">${failure}</div>`}
      ${recovery && html`
        <${DirectRecovery} recovery=${recovery} busy=${sending} check=${() => send(recovery)}
          startOver=${() => {
            direct.forget(recovery.input.submission.id)
            change({ readers: unchecked(chosen) })
          }} />
      `}
      ${!recovery && targets !== null && html`
        <div className="kn-notice kn-inset kn-board-confirm-readers" role="status">
          <span>수신자 ${targets.map(name => readerLabel(name, chosen.find(k => k.engine_name === name))).join(', ')}</span>
          <button type="button" className="btn-primary" disabled=${sending}
            onClick=${() => send('confirm')}>이 수신자에게 게시</button>
        </div>
      `}
      <div className="kn-actions">
        ${!recovery && targets === null && html`
          <button type="submit" className="btn-primary" disabled=${sending || empty || files.blocked}>
            ${restricted ? (direct.checking ? '확인 중…' : '수신자 확인') : '게시'}
          </button>
        `}
        <button type="button" className="btn-ghost" onClick=${() => {
          files.clear()
          if (title === '' && body === '') setDraft(null)
          else if (restricted) change({ readers: unchecked(chosen) })
          setFailure(null)
          props.onClose()
        }}>취소</button>
      </div>
    </form>
  `
}
