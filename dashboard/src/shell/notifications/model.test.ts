import { expect, it, vi } from 'vitest'

it('keeps a whole supplementary character on browsers without the segmenter', async () => {
  vi.stubGlobal('Intl', { Segmenter: undefined })
  try {
    const { clipNotificationText } = await import('./model')
    expect(clipNotificationText('앞😊뒤끝', 3)).toBe('앞…')
    expect(clipNotificationText('앞😊뒤끝', 4)).toBe('앞😊…')
  } finally {
    vi.unstubAllGlobals()
  }
})
