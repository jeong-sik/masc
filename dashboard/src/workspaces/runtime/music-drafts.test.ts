import { beforeEach, describe, expect, it } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { lastMusicProject, recallMusicDraft, rememberMusicDraft } from './music-drafts'

function leavePage(): boolean {
  const event = new Event('beforeunload', { cancelable: true })
  window.dispatchEvent(event)
  return event.defaultPrevented
}

describe('music drafts', () => {
  beforeEach(() => {
    bumpSessionEpoch()
  })

  it('warns on leaving while a project switched away from holds unsaved edits', () => {
    rememberMusicDraft('a', { draft: 'edited' }, true)
    rememberMusicDraft('b', { viewport: {} }, false)

    expect(lastMusicProject()).toBe('b')
    expect(leavePage()).toBe(true)
  })

  it('stops warning once the remembered project is saved', () => {
    rememberMusicDraft('a', { draft: 'edited' }, true)
    rememberMusicDraft('a', { viewport: {} }, false)

    expect(recallMusicDraft('a')).toEqual({ viewport: {} })
    expect(leavePage()).toBe(false)
  })

  it('forgets drafts and stops warning when the session changes', () => {
    rememberMusicDraft('a', { draft: 'edited' }, true)
    bumpSessionEpoch()

    expect(recallMusicDraft('a')).toBeUndefined()
    expect(lastMusicProject()).toBeUndefined()
    expect(leavePage()).toBe(false)
  })
})
