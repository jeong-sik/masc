import { persistentSignal } from '../../lib/persisted-ui-signal'

/** The buttons of the Studio that a person took out (`true`) or put away (`false`), by id. A button they never chose is not in it. */
export type MusicButtons = Readonly<Record<string, boolean>>

/** How this person looks at the Studio, not part of a song, so the browser keeps it. */
export const musicButtons = persistentSignal<MusicButtons>({
  key: 'masc:music:buttons:v1',
  defaultValue: {},
  deserialize: (raw) => {
    const parsed: unknown = JSON.parse(raw)
    if (typeof parsed !== 'object' || parsed === null) return {}
    return Object.fromEntries(
      Object.entries(parsed).filter((entry): entry is [string, boolean] => typeof entry[1] === 'boolean'),
    )
  },
})
