import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { makeSettings, makeView } from '../../../test-support/model-settings'
import { ModelsContext } from '../models-view'
import { KeyForm } from './key-forms'
import type { KeyResult } from './row-state'

const KEY = 'sk-made-up-0123456789'

afterEach(cleanup)

it.each([
  ['gives a key back to the field when it was rejected', 'rejected', KEY],
  ['keeps the field empty once the key was taken', 'accepted', ''],
  ['keeps the field empty when the result is unconfirmed', 'unconfirmed', ''],
] as const)('%s', async (_, result, left) => {
  let answer: (result: KeyResult) => void = () => {}
  const onKey = vi.fn((_key: string) => new Promise<KeyResult>((resolve) => { answer = resolve }))
  const { container } = render(html`<${ModelsContext.Provider} value=${makeView(makeSettings())}><${KeyForm}
    outcome=${null} isWaiting=${false} page=${null} press="Replace" waits="Replacing" onKey=${onKey}
  /><//>`)
  const field = container.querySelector('input')
  if (!field) throw new Error('there is no field')
  field.value = KEY
  fireEvent.click(screen.getByRole('button', { name: 'Replace' }))
  expect(field.value).toBe('')
  await act(async () => { answer(result) })

  expect(onKey.mock.calls).toEqual([[KEY]])
  expect(field.value).toBe(left)
})
