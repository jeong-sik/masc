// @vitest-environment happy-dom
import { describe, it, expect, afterEach } from 'vitest'
import { computed } from '@preact/signals-react'
import {
  COMMON_COPY,
  DIFF_STATUS_COPY,
  PROMPT_BLOCK_COPY,
  SETTINGS_CATEGORY_COPY,
  WORKSPACE_COPY,
  currentUiLang,
  parseUiLang,
  resolveCopy,
  setUiLang,
  tCommon,
  tDiffStatus,
  tPromptBlock,
  tSettingsCategory,
  tWorkspace,
} from './copy'
import { PROMPT_BLOCK_IDS } from '../workspaces/keepers/prompt-capture-wire'

describe('dashboard copy SSOT (lib/copy.ts)', () => {
  afterEach(() => {
    setUiLang(null)
    delete document.documentElement.dataset.lang
    document.documentElement.lang = ''
  })

  it('strictly parses valid language codes and rejects unknown values with null', () => {
    expect(parseUiLang('ko')).toBe('ko')
    expect(parseUiLang('KO-KR')).toBe('ko')
    expect(parseUiLang(' en ')).toBe('en')
    expect(parseUiLang('en-US')).toBe('en')
    expect(parseUiLang('')).toBeNull()
    expect(parseUiLang('ja')).toBeNull()
    expect(parseUiLang('korean')).toBeNull()
  })

  it('reads document lang attribute with ko default on unset/unknown values and reacts to setUiLang', () => {
    expect(currentUiLang()).toBe('ko')
    const label = computed(() => tCommon('apply'))
    expect(label.value).toBe('적용')
    setUiLang('en')
    expect(label.value).toBe('Apply')
    setUiLang('ko')
    expect(label.value).toBe('적용')
    document.documentElement.dataset.lang = 'en'
    expect(currentUiLang()).toBe('en')
    document.documentElement.dataset.lang = 'invalid'
    expect(currentUiLang()).toBe('ko')
  })

  it('covers all 16 closed Prompt_block_id entries with non-empty KO and EN labels', () => {
    expect(Object.keys(PROMPT_BLOCK_COPY).sort()).toEqual([...PROMPT_BLOCK_IDS].sort())
    for (const id of PROMPT_BLOCK_IDS) {
      expect(tPromptBlock(id, 'ko').length).toBeGreaterThan(0)
      expect(tPromptBlock(id, 'en').length).toBeGreaterThan(0)
    }
  })

  it('resolves workspace, settings, diff, and common copy cleanly in both languages', () => {
    expect(tWorkspace('pulse', 'ko')).toBe('펄스')
    expect(tWorkspace('pulse', 'en')).toBe('Pulse')
    expect(tSettingsCategory('general', 'ko')).toBe(SETTINGS_CATEGORY_COPY.general.ko)
    expect(tSettingsCategory('general', 'en')).toBe(SETTINGS_CATEGORY_COPY.general.en)
    expect(tDiffStatus('added', 'ko')).toBe('추가됨')
    expect(tDiffStatus('added', 'en')).toBe('Added')
    expect(tCommon('retry', 'ko')).toBe('다시 시도')
    expect(tCommon('retry', 'en')).toBe('Retry')
    expect(resolveCopy(COMMON_COPY.close, 'en')).toBe('Close')
    expect(Object.keys(WORKSPACE_COPY)).toHaveLength(8)
    expect(Object.keys(SETTINGS_CATEGORY_COPY)).toHaveLength(7)
    expect(Object.keys(DIFF_STATUS_COPY)).toHaveLength(4)

    // Wave 4 capability & host-scope bilingual copy (zero single-user jargon)
    const capabilityKeys = [
      'tokenAuthRequired',
      'adminTokenRequired',
      'adminRoleRequired',
      'hostRuntimeOnlyTitle',
      'hostRuntimeOnlyDetail',
      'hostMetricsUnbridged',
      'readOnlyInAccountServer',
      'localOperatorAuthDesc',
    ] as const
    for (const key of capabilityKeys) {
      const ko = tCommon(key, 'ko')
      const en = tCommon(key, 'en')
      expect(ko.length).toBeGreaterThan(0)
      expect(en.length).toBeGreaterThan(0)
      expect(ko).not.toMatch(/싱글유저|단일 사용자|SINGLE-USER/i)
      expect(en).not.toMatch(/single-user/i)
    }
    expect(tCommon('hostMetricsUnbridged', 'ko')).toBe('○ 호스트 지표 미제공')
  })
})
