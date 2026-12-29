import { describe, expect, it } from 'vitest'
import { enhanceMascChartFigures } from './artifact-masc-charts'

type Row = readonly (string | number)[]

function draw(kind: string, rows: readonly Row[]): SVGElement | null {
  const cells = rows.map((row) => `<tr>${row.map((cell) => `<td>${cell}</td>`).join('')}</tr>`).join('')
  const doc = new DOMParser().parseFromString(
    `<figure data-masc-chart="${kind}"><figcaption>제목</figcaption><table>${cells}</table></figure>`,
    'text/html',
  )
  enhanceMascChartFigures(doc)
  return doc.querySelector<SVGElement>(`svg[data-masc-chart-preview="${kind}"]`)
}

/** The drawn shape of one table cell, found by what it says when pointed at. */
function shape(svg: SVGElement, title: string) {
  const el = Array.from(svg.querySelectorAll('rect')).find((rect) => rect.querySelector('title')?.textContent === title)
  if (!el) return null
  const top = Number(el.getAttribute('y'))
  return {
    top,
    bottom: top + Number(el.getAttribute('height')),
    opacity: Number(el.getAttribute('fill-opacity') ?? 1),
    fill: el.getAttribute('fill'),
  }
}

describe('stacked columns', () => {
  it('puts each value on top of the ones before it, as high as their sum', () => {
    const svg = draw('stacked', [
      ['주', '앱', '웹', '전화'],
      ['1주', 40, 20, 20],
      ['2주', 80, 0, 0],
    ])!
    const app = shape(svg, '1주 · 앱: 40')!
    const web = shape(svg, '1주 · 웹: 20')!
    const phone = shape(svg, '1주 · 전화: 20')!
    expect(web.bottom).toBeLessThan(app.top)
    expect(phone.bottom).toBeLessThan(web.top)

    const whole = shape(svg, '2주 · 앱: 80')!
    expect(phone.top).toBeCloseTo(whole.top, 0)
    expect(app.bottom).toBeCloseTo(whole.bottom, 0)
    expect(shape(svg, '2주 · 전화: 0')).toBeNull()
  })

  it('leaves the table alone when a part is missing, so a partial sum never looks like the total', () => {
    expect(draw('stacked', [['주', '앱', '웹'], ['1주', 40, 20], ['2주', 40, '']])).toBeNull()
  })

  it('leaves the table alone when a value is negative', () => {
    expect(draw('stacked', [['주', '앱', '웹'], ['1주', 40, -5]])).toBeNull()
  })
})

describe('area', () => {
  it('fills down to zero and stops at a missing value', () => {
    const svg = draw('area', [['주', '분'], ['1주', 100], ['2주', 90], ['3주', ''], ['4주', 95], ['5주', 97]])!
    const fills = Array.from(svg.querySelectorAll('path[fill-opacity]')).map((path) => path.getAttribute('d')!)
    expect(fills).toHaveLength(2)

    // A line chart of the same values would start its axis near 90.
    const zero = Array.from(svg.querySelectorAll('text')).find((el) => el.textContent === '0')!
    const zeroGridLine = Number(zero.previousElementSibling!.getAttribute('y1'))
    for (const d of fills) {
      const lowest = Math.max(...Array.from(d.matchAll(/[ML] [\d.]+ ([\d.]+)/g), (point) => Number(point[1])))
      expect(lowest).toBeCloseTo(zeroGridLine, 0)
    }
  })

  it('leaves the table alone for a second series, which would hide the first', () => {
    expect(draw('area', [['주', '앱', '웹'], ['1주', 4, 5], ['2주', 6, 7]])).toBeNull()
  })
})

describe('heatmap', () => {
  it('makes higher values stronger and keeps a missing value apart from the lowest', () => {
    const svg = draw('heatmap', [
      ['시간', '월', '화', '수'],
      ['7시', 0, 50, 100],
      ['8시', '', 25, 70],
    ])!
    const lowToHigh = ['7시 · 월: 0', '8시 · 화: 25', '7시 · 화: 50', '8시 · 수: 70', '7시 · 수: 100']
    const strength = lowToHigh.map((title) => shape(svg, title)!.opacity)
    for (let i = 1; i < strength.length; i += 1) {
      expect(strength[i]!).toBeGreaterThan(strength[i - 1]!)
    }
    expect(shape(svg, '8시 · 월: 값 없음')!.fill).toBe('none')
  })

  it('draws one strength when every value is the same', () => {
    const svg = draw('heatmap', [['시간', '월', '화'], ['7시', 5, 5]])!
    expect(shape(svg, '7시 · 월: 5')!.opacity).toBe(shape(svg, '7시 · 화: 5')!.opacity)
  })

  it('leaves the table alone when a value is negative', () => {
    expect(draw('heatmap', [['시간', '월'], ['7시', -1]])).toBeNull()
  })
})
