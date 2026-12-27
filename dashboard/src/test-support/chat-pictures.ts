import { fireEvent, screen } from '@testing-library/react'
import type { PictureId } from '../lib/picture-names'

export function openChatPictures() {
  const opener = screen.getByRole('button', { name: /^대화 그림/ })
  fireEvent.click(opener)
  const dialog = screen.getByRole('dialog', { name: '대화 그림' })
  const tile = (id: PictureId | null) => {
    const button = dialog.querySelector<HTMLButtonElement>(`button[data-theme-option="${id ?? ''}"]`)
    if (!button) throw new Error(`Missing chat picture ${id}`)
    return button
  }
  return { opener, dialog, tile }
}

export function chooseChatPicture(id: PictureId | null) {
  fireEvent.click(openChatPictures().tile(id))
}
