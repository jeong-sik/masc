/** Answers the question that a ConfirmButton asks before it acts (components/primitives/confirm-button.ts). */

import { fireEvent, within } from '@testing-library/react'

/** Presses the yes, which has the words of the button that asked. */
export async function sayYes(root: HTMLElement, words: string): Promise<void> {
  const question = await within(root).findByRole('dialog')
  fireEvent.click(within(question).getByRole('button', { name: words }))
}
