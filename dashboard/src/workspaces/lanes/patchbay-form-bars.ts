/** The second bar of the rack while the reader names something: a patch, a new patch or a new group. */

import type { KeyboardEvent as ReactKeyboardEvent, Ref, SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import type { GroupForm } from './patchbay-rack-helpers'
import type { RackForms, RenameForm } from './patchbay-rack-forms'

interface FormBarProps {
  /** The field the reader is sent back to when they leave the form with typed text in it. */
  readonly inputRef: Ref<HTMLInputElement>
  readonly onSubmit: () => void
  readonly onCancel: () => void
}

const submitting = (onSubmit: () => void) => (event: SyntheticEvent) => {
  event.preventDefault()
  onSubmit()
}

const typed = (onValue: (value: string) => void) => (event: SyntheticEvent<HTMLInputElement>) =>
  onValue(event.currentTarget.value)

const handleFormKeyDown = (onCancel: () => void) => (event: ReactKeyboardEvent<HTMLFormElement>) => {
  if (isDismissEscape(event)) {
    event.preventDefault()
    event.stopPropagation()
    onCancel()
    return
  }
  preventRepeatedEnter(event)
}

function RenameBar(props: FormBarProps & {
  readonly form: RenameForm
  readonly locked: boolean
  readonly onName: (name: string) => void
  readonly onDescription: (description: string) => void
}) {
  const { form } = props
  return html`
    <form className="pb-bar2 pb-bar2--active" data-testid="patchbay-rename-form" onKeyDown=${handleFormKeyDown(props.onCancel)} onSubmit=${submitting(props.onSubmit)}>
      <span className="pb-bar-label">패치 이름</span>
      <input
        type="text"
        className="pb-quiet-input"
        ref=${props.inputRef}
        data-testid="patchbay-rename-name"
        readOnly=${props.locked}
        aria-label="패치 이름"
        value=${form.name}
        onInput=${typed(props.onName)}
      />
      <input
        type="text"
        className="pb-quiet-input"
        data-testid="patchbay-rename-description"
        readOnly=${props.locked}
        aria-label="패치 설명"
        placeholder="설명 (선택)"
        value=${form.description}
        onInput=${typed(props.onDescription)}
      />
      <span className="pb-route-text mono" title="패치 ID는 저장한 뒤 바꿀 수 없습니다">ID ${form.patchId}</span>
      <button type="submit" className="pb-btn pb-btn--primary" disabled=${props.locked}>적용</button>
      <button type="button" className="pb-btn" onClick=${props.onCancel}>취소</button>
    </form>
  `
}

function NewPatchBar(props: FormBarProps & {
  readonly slug: string
  readonly onSlug: (slug: string) => void
}) {
  return html`
    <form className="pb-bar2 pb-bar2--active" onKeyDown=${handleFormKeyDown(props.onCancel)} onSubmit=${submitting(props.onSubmit)}>
      <span className="pb-bar-label">새 패치</span>
      <input
        type="text"
        className="pb-quiet-input mono"
        ref=${props.inputRef}
        data-testid="patchbay-new-patch-input"
        aria-label="패치 ID"
        value=${props.slug}
        placeholder="build-loop"
        spellCheck=${false}
        autoCapitalize="off"
        autoComplete="off"
        onInput=${typed(props.onSlug)}
      />
      <button type="submit" className="pb-btn pb-btn--primary">만들기</button>
      <button type="button" className="pb-btn" onClick=${props.onCancel}>취소</button>
    </form>
  `
}

function NewGroupBar(props: FormBarProps & {
  readonly fields: GroupForm['fields']
  readonly saving: boolean
  readonly onFields: (fields: GroupForm['fields']) => void
}) {
  const { fields, onFields } = props
  return html`
    <form className="pb-bar2 pb-bar2--active" data-testid="pb-group-form" onKeyDown=${handleFormKeyDown(props.onCancel)} onSubmit=${submitting(props.onSubmit)}>
      <span className="pb-bar-label">새 그룹</span>
      <input
        type="text"
        className="pb-quiet-input mono"
        ref=${props.inputRef}
        aria-label="그룹 ID"
        placeholder="reviewers"
        spellCheck=${false}
        autoCapitalize="off"
        value=${fields.id}
        onInput=${typed((id) => onFields({ ...fields, id }))}
      />
      <input
        type="text"
        className="pb-quiet-input"
        aria-label="그룹 이름"
        placeholder="코드 리뷰 그룹"
        value=${fields.name}
        onInput=${typed((name) => onFields({ ...fields, name }))}
      />
      <input
        type="text"
        className="pb-quiet-input mono"
        aria-label="연결 목표 ID"
        placeholder="g-1, g-2"
        spellCheck=${false}
        autoCapitalize="off"
        value=${fields.goals}
        onInput=${typed((goals) => onFields({ ...fields, goals }))}
      />
      <button type="submit" className="pb-btn pb-btn--primary" aria-busy=${props.saving} disabled=${props.saving}>그룹 저장</button>
      <button type="button" className="pb-btn" onClick=${props.onCancel}>취소</button>
    </form>
  `
}

/** The form that is open. */
export function FormBar({ forms, saving, onRename, onCreatePatch, onCreateGroup }: {
  readonly forms: RackForms
  readonly saving: boolean
  readonly onRename: (() => void) | null
  readonly onCreatePatch: () => void
  readonly onCreateGroup: () => void
}) {
  const { inputRef, rename, newPatch, newGroup } = forms
  if (rename !== null) {
    return html`
      <${RenameBar}
        inputRef=${inputRef}
        form=${rename}
        onName=${(name: string) => forms.typeRename({ name })}
        onDescription=${(description: string) => forms.typeRename({ description })}
        locked=${onRename === null}
        onSubmit=${() => onRename?.()}
        onCancel=${forms.closeRename}
      />
    `
  }
  if (newPatch !== null) {
    return html`
      <${NewPatchBar}
        inputRef=${inputRef}
        slug=${newPatch.slug}
        onSlug=${(slug: string) => forms.setNewPatch({ ...newPatch, slug })}
        onSubmit=${onCreatePatch}
        onCancel=${() => forms.setNewPatch(null)}
      />
    `
  }
  return newGroup !== null && html`
    <${NewGroupBar}
      inputRef=${inputRef}
      fields=${newGroup}
      saving=${saving}
      onFields=${forms.typeNewGroup}
      onSubmit=${onCreateGroup}
      onCancel=${forms.closeNewGroup}
    />
  `
}
