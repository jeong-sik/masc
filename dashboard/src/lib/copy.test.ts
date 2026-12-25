// @vitest-environment happy-dom
import { describe, it, expect, afterEach } from 'vitest'
import { computed } from '@preact/signals-react'
import {
  currentUiLang,
  parseUiLang,
  setUiLang,
  tCommon,
} from './copy'

describe('dashboard copy (lib/copy.ts)', () => {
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
})
