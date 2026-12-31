import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { PatchbayWalk, PatchbayWalkVocabulary } from '../../patchbay/patchbay-model'
import { WalkForm, newWalk, type WalkChange } from './patchbay-walk-form'

const vocabulary: PatchbayWalkVocabulary = {
  tools: ['search', 'look'], siteTools: ['look'], memories: ['none'], hostKeepers: ['imp'],
}

function form(walk: PatchbayWalk) {
  const onChange = vi.fn<(change: WalkChange) => void>()
  const view = render(html`<${WalkForm} walk=${walk} walks=${[walk]} vocabulary=${vocabulary} onChange=${onChange} />`)
  return { ...view, onChange }
}

afterEach(cleanup)

describe('the form of a walk', () => {
  it('asks for sites only when the walk has a tool that opens them', () => {
    const walk = { ...newWalk('find', 'imp'), tools: ['search'] }
    expect(form(walk).queryByTestId('pb-walk-form-find-sites')).toBeNull()
    cleanup()
    expect(form({ ...walk, tools: ['look'] }).queryByTestId('pb-walk-form-find-sites')).not.toBeNull()
  })

  it('writes the sites that were typed when the field is left', () => {
    const { getByTestId, onChange } = form({ ...newWalk('find', 'imp'), tools: ['look'], sites: ['docs.example.com'] })
    const field = getByTestId('pb-walk-form-find-sites')
    fireEvent.blur(field)
    expect(onChange).not.toHaveBeenCalled()
    fireEvent.input(field, { target: { value: 'docs.example.com,  news.example.com ' } })
    fireEvent.blur(field)
    expect(onChange).toHaveBeenCalledExactlyOnceWith({ sites: ['docs.example.com', 'news.example.com'] })
  })

  it('says that what one site shows can go out by another way, when there is one', () => {
    const walk = { ...newWalk('find', 'imp'), tools: ['look'], sites: ['docs.example.com'] }
    expect(form(walk).queryByTestId('pb-walk-card-sites-warning-find')).toBeNull()
    for (const wider of [{ ...walk, sites: [...walk.sites, 'news.example.com'] }, { ...walk, tools: ['look', 'search'] }]) {
      cleanup()
      expect(form(wider).queryByTestId('pb-walk-card-sites-warning-find')).not.toBeNull()
    }
  })

  it('goes back to the models of its Keeper', () => {
    const { getByTestId, onChange } = form({ ...newWalk('find', 'imp'), runtime: 'quick' })
    fireEvent.change(getByTestId('pb-walk-form-find-runtime'), { target: { value: '' } })
    expect(onChange).toHaveBeenCalledExactlyOnceWith({ runtime: null })
  })
})
