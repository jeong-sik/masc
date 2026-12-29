/**
 * The saved texts the server does not use, above the list of prompts: which prompt each was written for, why it is
 * held back, and for an admin the button that drops it. The question before that is about one text, and goes away when
 * another one comes.
 *
 * A text that was dropped, or saved anew, is still among those that were read. It is left out here, so the list needs
 * no new read.
 */

import { graphql, useFragment } from 'react-relay'
import type { PromptsHeldBackText_override$key } from '../../__generated__/PromptsHeldBackText_override.graphql'
import type { PromptsHeldBack_catalog$key } from '../../__generated__/PromptsHeldBack_catalog.graphql'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { html } from '../../lib/html'
import type { PromptEdits } from './prompt-edits'
import { dropSavedPrompt } from './prompt-writes'

const catalogFragment = graphql`
  fragment PromptsHeldBack_catalog on PromptCatalog {
    heldBack {
      id
      heldBackReason
      ...PromptsHeldBackText_override
    }
  }
`

const textFragment = graphql`
  fragment PromptsHeldBackText_override on PromptOverride {
    id
    key
    value
    heldBackReason
    revision
  }
`

const utf8 = new TextEncoder()

function HeldBackText(props: {
  readonly text: PromptsHeldBackText_override$key
  readonly canEdit: boolean
  readonly writes: PromptEdits['writes']
}) {
  const text = useFragment(textFragment, props.text)
  return html`
    <div style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center', flexWrap: 'wrap' }}>
      <span className="mono" style=${{ fontSize: 'var(--fs-11)', overflowWrap: 'anywhere' }}>${text.key} (${utf8.encode(text.value).length} bytes): ${text.heldBackReason}</span>
      ${props.canEdit && html`
        <${ConfirmButton}
          key=${text.revision}
          label=${`${text.key} 지우기`}
          question="지운 글은 되찾을 수 없습니다."
          className="btn-ghost btn-compact"
          testId="prompts-held-back-clear"
          isWaiting=${props.writes.get(text.key)?.kind === 'sending'}
          onConfirm=${() => void dropSavedPrompt(text)}
        >지우기<//>
      `}
    </div>
  `
}

export function HeldBackTexts(props: {
  readonly catalog: PromptsHeldBack_catalog$key
  readonly canEdit: boolean
  readonly writes: PromptEdits['writes']
}) {
  const { heldBack } = useFragment(catalogFragment, props.catalog)
  const texts = heldBack.flatMap((text) => (text?.heldBackReason == null ? [] : [text]))
  if (texts.length === 0) return null
  return html`
    <div className="ap-error" data-testid="prompts-held-back">
      <div role="alert">저장했지만 서버가 쓰지 않는 글 ${texts.length}개</div>
      ${texts.map((text) => html`
        <${HeldBackText} key=${text.id} text=${text} canEdit=${props.canEdit} writes=${props.writes} />
      `)}
    </div>
  `
}
