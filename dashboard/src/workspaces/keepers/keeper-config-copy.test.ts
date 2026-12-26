import { describe, expect, it } from 'vitest'
import { SETTINGS_PAGES } from '../settings/settings-catalog'
import { SETTING_FOR_ALL } from './keeper-config-copy'

describe('the way from a Keeper setting to the one for every Keeper', () => {
  // A section that has moved would stop the whole Keeper screen from being drawn.
  it.each(Object.entries(SETTING_FOR_ALL))('%s leads to a page and a section that exist', (_field, { page, section }) => {
    const spec = SETTINGS_PAGES.find(({ id }) => id === page)
    expect(spec).toBeDefined()
    if (section !== undefined) expect(spec!.sections.map(({ id }) => id)).toContain(section)
  })
})
