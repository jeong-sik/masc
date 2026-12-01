// @vitest-environment happy-dom

import { describe, expect, it } from 'vitest'
import { renderTexToMathMl } from './math-renderer'

describe('math-renderer', () => {
  it('renders inline and display TeX into safe MathML DOM nodes', () => {
    const inline = renderTexToMathMl(document, 'E = m c^2', false)
    expect(inline.ok).toBe(true)
    if (!inline.ok) return
    expect(inline.value.tagName.toLowerCase()).toBe('math')
    expect(inline.value.getAttribute('display')).toBe('inline')
    expect(inline.value.querySelector('msup')).not.toBeNull()

    const display = renderTexToMathMl(document, '\\frac{\\alpha + \\sqrt{x_i}}{2}', true)
    expect(display.ok).toBe(true)
    if (!display.ok) return
    expect(display.value.getAttribute('display')).toBe('block')
    expect(display.value.querySelector('mfrac')).not.toBeNull()
    expect(display.value.querySelector('msqrt')).not.toBeNull()
    expect(display.value.querySelector('msub')).not.toBeNull()
    expect(display.value.textContent).toContain('α')
  })

  it('renders matrix environments and treats text payloads strictly as text (no XSS)', () => {
    const matrix = renderTexToMathMl(document, '\\begin{pmatrix} 1 & 2 \\\\ 3 & 4 \\end{pmatrix}', true)
    expect(matrix.ok).toBe(true)
    if (matrix.ok) {
      expect(matrix.value.querySelectorAll('mtr')).toHaveLength(2)
      expect(matrix.value.querySelectorAll('mtd')).toHaveLength(4)
    }

    const xss = renderTexToMathMl(document, '\\text{<img src=x onerror=alert(1)>}', false)
    expect(xss.ok).toBe(true)
    if (xss.ok) {
      expect(xss.value.querySelector('img')).toBeNull()
      expect(xss.value.querySelector('mtext')?.textContent).toBe('<img src=x onerror=alert(1)>')
    }
  })

  it('returns typed error on unknown commands or unclosed groups', () => {
    const validRoot = renderTexToMathMl(document, '\\sqrt[3]{x}', false)
    expect(validRoot.ok).toBe(true)
    if (validRoot.ok) {
      expect(validRoot.value.querySelector('mroot')).not.toBeNull()
    }
    expect(renderTexToMathMl(document, '\\sqrt[3}{x}', false).ok).toBe(false)
    expect(renderTexToMathMl(document, '\\unknowncmd{1}', false).ok).toBe(false)
    expect(renderTexToMathMl(document, '\\frac{1}{2', false).ok).toBe(false)
    expect(renderTexToMathMl(document, '   ', false).ok).toBe(false)
  })
})
