import { describe, expect, it } from 'vitest'
import { resolveRoute } from '../../routes/router'
import { settingsPageOf } from '../settings/settings-catalog'
import { jobPlaces } from './job-places'

describe('where an internal job is looked after', () => {
  it('leads to the runs of the job itself, and never for a job the server keeps no run of', () => {
    const ran = (id: string) => {
      const { did } = jobPlaces(id)
      const route = did === null ? null : resolveRoute(did)
      return route && [route.subroute, route.query.job]
    }
    expect(ran('hitl_auto_judge')).toEqual(['job-runs', 'hitl_auto_judge'])
    expect(ran('verifier_exact')).toEqual(['job-runs', 'verifier_exact'])
    expect(ran('workspace_memory_curator')).toEqual(['memory', undefined])
    expect(ran('librarian_memory')).toBeNull()
    expect(ran('workspace_memory_reader')).toBeNull()
    expect(jobPlaces('quiz/author')).toEqual({ did: null, settings: null })
  })

  it('opens the section of the settings that holds when the job works', () => {
    const opened = (id: string) => {
      const route = resolveRoute(jobPlaces(id).settings!.path)
      const section = settingsPageOf(route)?.sections.find(({ id: of }) => of === route.query.open)
      return section?.holds
    }
    expect(opened('hitl_auto_judge')).toContain('approval')
    expect(opened('librarian_memory')).toContain('memory_os.librarian')
    expect(opened('board_attention_exact')).toContain('system_one.board_attention')
  })
})
