import { describe, expect, it } from 'vitest'
import { enhanceMascChartFigures, estimateTextWidthPx } from './artifact-masc-charts'

type Row = readonly (string | number)[]

function draw(kind: string, rows: readonly Row[], width: 'preview' | 'narrow' = 'preview'): SVGElement | null {
  const cells = rows.map((row) => `<tr>${row.map((cell) => `<td>${cell}</td>`).join('')}</tr>`).join('')
  const doc = new DOMParser().parseFromString(
    `<figure data-masc-chart="${kind}"><figcaption>제목</figcaption><table>${cells}</table></figure>`,
    'text/html',
  )
  enhanceMascChartFigures(doc)
  return doc.querySelector<SVGElement>(`svg[data-masc-chart-${width}="${kind}"]`)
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

describe('notes on a line', () => {
  type Noted = readonly [string, readonly number[], string?]
  const WIDTH = { preview: 640, narrow: 320 } as const

  function noted(rows: readonly Noted[], width: 'preview' | 'narrow', names: readonly string[] = ['건수']): SVGElement {
    const head = `<tr>${['날짜', ...names].map((name) => `<th>${name}</th>`).join('')}</tr>`
    const body = rows.map(([name, values, note]) => {
      const said = note === undefined ? '' : ` data-masc-note="${note}"`
      return `<tr${said}>${[name, ...values].map((cell) => `<td>${cell}</td>`).join('')}</tr>`
    })
    const doc = new DOMParser().parseFromString(
      `<figure data-masc-chart="line"><figcaption>제목</figcaption><table>${head}${body.join('')}</table></figure>`,
      'text/html',
    )
    enhanceMascChartFigures(doc)
    return doc.querySelector<SVGElement>(`svg[data-masc-chart-${width}="line"]`)!
  }

  function boxes(svg: SVGElement, name: 'note' | 'noted-value') {
    return Array.from(svg.querySelectorAll(`.masc-chart-${name}`)).map((el) => {
      const text = el.firstChild!.textContent!
      const size = Number(el.getAttribute('font-size'))
      const length = estimateTextWidthPx(text, size)
      const x = Number(el.getAttribute('x')) - (el.getAttribute('text-anchor') === 'middle' ? length / 2 : 0)
      const y = Number(el.getAttribute('y'))
      return { text, left: x, right: x + length, top: y - size, bottom: y }
    })
  }

  const crowded: readonly Noted[] = [
    ['12-18', [31250], '첫날'],
    ...[28, 33, 30, 29, 34, 12, 11, 9, 13].map((value, i): Noted => [`12-${19 + i}`, [value * 1000]]),
    ['12-28', [10250], '서버를 두 대로 늘림'],
    ['12-29', [8250]],
    ['12-30', [12250], '점검 공지를 미리 보냄'],
    ['12-31', [9250], '요금제 변경'],
  ]

  it('writes the noted values with every digit, and no other value', () => {
    const svg = noted([['1월', [31250], ''], ['2월', [12100]], ['3월', [-9250], '필터를 켬']], 'preview')
    expect(boxes(svg, 'noted-value').map((box) => box.text)).toEqual(['31,250', '-9,250'])
    expect(boxes(svg, 'note').map((box) => box.text)).toEqual(['필터를 켬'])
    expect(svg.getAttribute('aria-label')).toContain('3월: 필터를 켬')
  })

  it.each(['preview', 'narrow'] as const)('stay inside the %s drawing, apart from each other and from the rules', (width) => {
    const svg = noted(crowded, width)
    const notes = boxes(svg, 'note')
    const values = boxes(svg, 'noted-value')
    expect([notes.length, values.length]).toEqual([4, 4])
    for (const box of [...notes, ...values]) {
      expect(box.left).toBeGreaterThanOrEqual(0)
      expect(box.right).toBeLessThanOrEqual(WIDTH[width])
      expect(box.top).toBeGreaterThanOrEqual(0)
    }
    for (const group of [notes, values]) {
      group.forEach((one, i) => {
        for (const other of group.slice(i + 1)) {
          const apart =
            one.right <= other.left || other.right <= one.left || one.bottom <= other.top || other.bottom <= one.top
          expect(apart, `${one.text} touches ${other.text}`).toBe(true)
        }
      })
    }
    for (const rule of svg.querySelectorAll('.masc-chart-note-rule')) {
      const x = Number(rule.getAttribute('x1'))
      const top = Number(rule.getAttribute('y1'))
      for (const note of notes) {
        expect(x > note.left && x < note.right && top < note.bottom, `a rule runs through ${note.text}`).toBe(false)
      }
    }
  })

  it('puts the value of the higher line above it and the other below', () => {
    const svg = noted([['1월', [120, 98]], ['2월', [90, 111], '리뉴얼'], ['3월', [188, 109]]], 'preview', ['올해', '작년'])
    const [higher, lower] = boxes(svg, 'noted-value')
    const point = (title: string) =>
      Number(Array.from(svg.querySelectorAll('circle')).find((el) => el.textContent === title)!.getAttribute('cy'))
    expect([higher!.text, lower!.text]).toEqual(['111', '90'])
    expect(higher!.bottom).toBeLessThan(point('2월 · 작년: 111'))
    expect(lower!.top).toBeGreaterThan(point('2월 · 올해: 90'))
  })

  it.each(['preview', 'narrow'] as const)('keeps each value beside its own point where the next row of the %s drawing is noted too', (width) => {
    const before = Array.from({ length: 5 }, (_, i): Noted => [`${i + 1}월`, [1150 + i * 10, 470 + i * 10]])
    const after = Array.from({ length: 5 }, (_, i): Noted => [`${i + 8}월`, [1200 + i * 5, 0]])
    for (const failures of [0, 300]) {
      const svg = noted(
        [...before, ['6월', [1200, 480], ''], ['7월', [1180, failures], '재시도 추가'], ...after],
        width,
        ['요청', '실패'],
      )
      const values = boxes(svg, 'noted-value')
      expect(values.map((value) => value.text)).toEqual(['1,200', '480', '1,180', String(failures)])
      const titles = ['6월 · 요청: 1200', '6월 · 실패: 480', '7월 · 요청: 1180', `7월 · 실패: ${failures}`]
      const points = titles.map((title) =>
        Number(Array.from(svg.querySelectorAll('circle')).find((el) => el.textContent === title)!.getAttribute('cy')),
      )
      values.forEach((value, i) => {
        const middle = (value.top + value.bottom) / 2
        const other = i % 2 === 0 ? i + 1 : i - 1
        expect(Math.abs(middle - points[i]!), `${titles[i]} reads as a value of the other line`).toBeLessThan(
          Math.abs(middle - points[other]!),
        )
      })
    }
  })

  it.each(['preview', 'narrow'] as const)('keeps the values of two rows apart at the top of the %s drawing', (width) => {
    const months = Array.from({ length: 12 }, (_, i): Noted => [`${i + 1}월`, [1500, 300]])
    months[5] = ['6월', [2000, 300], '']
    months[6] = ['7월', [2000, 300], '행사']
    const values = boxes(noted(months, width, ['요청', '실패']), 'noted-value')
    expect(values).toHaveLength(4)
    values.forEach((one, i) => values.slice(i + 1).forEach((other) => {
      const apart = one.right <= other.left || other.right <= one.left || one.bottom <= other.top || other.bottom <= one.top
      expect(apart, `${one.text} and ${other.text} stand on each other`).toBe(true)
    }))
  })

  it.each(['preview', 'narrow'] as const)('keeps two values near the floor of the %s drawing in the order of their lines', (width) => {
    for (const rows of [
      [['1주', [40, 60]], ['2주', [0, 3], '고침'], ['3주', [30, 50]]],
      [['10월', [80, 70]], ['11월', [6, 2], '바꿈'], ['12월', [4, 1], '']],
      [['1주', [60, 60]], ['2주', [55, 0], '고침'], ['3주', [60, 0]]],
    ] as const satisfies readonly (readonly Noted[])[]) {
      const values = boxes(noted(rows, width, ['오류', '경고']), 'noted-value')
      expect(values.length).toBeGreaterThan(0)
      for (let i = 0; i < values.length; i += 2) {
        const [higher, lower] = [values[i]!, values[i + 1]!]
        expect(Number(higher.text)).toBeGreaterThan(Number(lower.text))
        expect(higher.bottom, `${higher.text} over ${lower.text}`).toBeLessThanOrEqual(lower.top)
      }
    }
  })

  it('leaves the room above a line without notes as it was', () => {
    const plain = noted([['1월', [3]], ['2월', [5]]], 'preview').getAttribute('viewBox')
    expect(plain).toBe(draw('line', [['날짜', '건수'], ['1월', 3], ['2월', 5]])!.getAttribute('viewBox'))
    expect(noted([['1월', [3]], ['2월', [5], '켬']], 'preview').getAttribute('viewBox')).not.toBe(plain)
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

describe('numbers on a drawing', () => {
  const says = (svg: SVGElement) =>
    Array.from(svg.querySelectorAll('text')).map((text) =>
      Array.from(text.childNodes).filter((node) => node.nodeType === Node.TEXT_NODE).map((node) => node.textContent).join(''))
  const team = [['팀', '득점', '실점'], ['우리은행', '63.9', '63.0'], ['KB스타즈', '67.8', '0.0']] as const

  it('keep the closing zero that the table wrote', () => {
    expect(says(draw('bar', team)!)).toEqual(expect.arrayContaining(['63.9', '63.0', '67.8', '0.0']))
    expect(says(draw('heatmap', team)!)).toEqual(expect.arrayContaining(['63.9', '63.0', '67.8', '0.0']))
    expect(says(draw('pie', [['팀', '점'], ['가', '63.0'], ['나', '36.0']])!)).toEqual(
      expect.arrayContaining(['63.0 (63.6%)', '36.0 (36.4%)', '99.0']))
  })

  it('claim no decimals that the table did not write', () => {
    const said = says(draw('bar', [['항목', '값'], ['가', '120'], ['나', '-3'], ['다', '0.5']])!)
    expect(said).toEqual(expect.arrayContaining(['120', '-3', '0.5']))
  })

  it('add up to as many decimals as the parts have', () => {
    expect(says(draw('stacked', [['달', '가', '나'], ['1월', '1.5', '2.5'], ['2월', '3', '4']])!)).toEqual(
      expect.arrayContaining(['4.0', '7']))
  })
})

describe('names beside bars', () => {
  /** What the drawing says for the name, and where it begins and ends. */
  function name(svg: SVGElement, whole: string) {
    const el = Array.from(svg.querySelectorAll('text')).find((text) => text.querySelector('title')?.textContent === whole)!
    const said = Array.from(el.childNodes).filter((node) => node.nodeType === Node.TEXT_NODE).map((node) => node.textContent).join('')
    const end = Number(el.getAttribute('x'))
    return { said, end, start: end - estimateTextWidthPx(said, Number(el.getAttribute('font-size'))) }
  }
  const barStart = (svg: SVGElement) => Math.min(...Array.from(svg.querySelectorAll('rect[height="18.0"]')).map((rect) => Number(rect.getAttribute('x'))))

  it('keeps a path whole and starts the bars after it', () => {
    const svg = draw('bar', [['영역', '경로 수'], ['packages/agent_core', 851], ['test', 2499]])!
    const path = name(svg, 'packages/agent_core')
    expect(path.said).toBe('packages/agent_core')
    expect(path.start).toBeGreaterThanOrEqual(0)
    expect(barStart(svg)).toBeGreaterThan(path.end)
  })

  it('gives the room of short names to the bars', () => {
    const short = draw('bar', [['종류', '커밋 수'], ['fix', 1585], ['feat', 1184]])!
    const long = draw('bar', [['종류', '커밋 수'], ['fix', 1585], ['packages/agent_core', 1184]])!
    expect(barStart(short)).toBeLessThan(barStart(long))
  })

  it('cuts a name that would leave no room for the bars, inside the drawing', () => {
    const whole = '아주 긴 이름이 붙은 항목은 막대가 설 자리를 남기려고 끝을 줄여서 보여 준다'
    const cut = name(draw('bar', [['항목', '값'], [whole, 3], ['짧은 이름', 5]])!, whole)
    expect(cut.said.length).toBeLessThan(whole.length)
    expect(cut.start).toBeGreaterThanOrEqual(0)
  })
})

describe('names under a narrow chart', () => {
  const KINDS = ['column', 'stacked', 'line', 'area', 'heatmap'] as const
  const days = (count: number, day: (n: number) => string): Row[] => Array.from({ length: count }, (_, i) => [day(i + 1), 3 + i])

  const spaceless = (text: string) => text.replaceAll(' ', '')

  /** Each name that stands there: the whole of it, what is drawn, and where it begins and ends. */
  function names(kind: string, rows: readonly Row[]) {
    // A heatmap names its columns, the other charts their rows.
    const table = [['날짜', '건수'], ...rows]
    const svg = draw(kind, kind === 'heatmap' ? table[0]!.map((_, i) => table.map((row) => row[i]!)) : table, 'narrow')!
    return rows.flatMap(([name]) => {
      const whole = String(name)
      const el = Array.from(svg.querySelectorAll('text')).find((text) => text.querySelector('title')?.textContent === whole)
      if (!el) return []
      const lines = Array.from(el.childNodes).filter((node) => node.nodeName !== 'title')
      const texts = lines.map((line) => line.textContent!)
      // A break takes the place of a space, and a name on two lines has lost no letter.
      const said = spaceless(texts.join('')) === spaceless(whole) ? whole : texts.join('')
      const half = Math.max(...texts.map((text) => estimateTextWidthPx(text, Number(el.getAttribute('font-size'))))) / 2
      const middle = Number(el.getAttribute('x'))
      const second = el.querySelector('tspan')
      const baselines = [Number(el.getAttribute('y')), ...(second ? [Number(el.getAttribute('y')) + Number(second.getAttribute('dy'))] : [])]
      return [{ whole, said, texts, baselines, start: middle - half, end: middle + half }]
    })
  }

  it.each(KINDS)('keeps every date it shows whole, however many days a %s chart has', (kind) => {
    for (let count = 2; count <= 31; count += 1) {
      for (const day of [(n: number) => `12/${String(n).padStart(2, '0')}`, (n: number) => `2026-12-${String(n).padStart(2, '0')}`]) {
        const shown = names(kind, days(count, day))
        expect(shown.map(({ said }) => said)).toEqual(shown.map(({ whole }) => whole))
        expect(shown.at(-1)?.whole).toBe(day(count))
      }
    }
  })

  it.each(KINDS)('keeps the names of a %s chart apart, inside the drawing, and each of them itself', (kind) => {
    const shapes = [
      (n: number) => `packages/agent_${n}`,
      (n: number) => `2026-12-31 ${String(n % 24).padStart(2, '0')}:${n < 24 ? '00' : '30'}`,
      (n: number) => `어린이집 원장 선생님 설문 응답 ${String.fromCharCode(64 + n)}형`,
      (n: number) => `${['서울', '결제와 환불', '로그인이 안 됨', '그 밖의 여러 가지 문의'][n % 4]} ${n}`,
    ]
    for (const shape of shapes) {
      for (let count = 2; count <= 31; count += 1) {
        const all = Array.from({ length: count }, (_, i) => shape(i + 1))
        const shown = names(kind, days(count, shape))
        shown.forEach(({ whole, said, start, end }, i) => {
          // The names are placed to a tenth of a unit.
          expect(start).toBeGreaterThanOrEqual(-0.1)
          expect(end).toBeLessThanOrEqual(320.1)
          if (i > 0) expect(start).toBeGreaterThanOrEqual(shown[i - 1]!.end)
          if (said === whole || shown.length === 1) return
          const fits = said.startsWith('…')
            ? (other: string) => other.endsWith(said.slice(1))
            : (other: string) => other.startsWith(said.slice(0, -1))
          expect(all.filter(fits)).toEqual([whole])
        })
      }
    }
  })

  it('puts a name on two lines before it cuts it', () => {
    const teams = ['KB스타즈', '하나은행', '우리은행', 'BNK 썸', '삼성생명', '신한은행']
    const shown = names('column', teams.map((team, i): Row => [team, 3 + i]))
    expect(shown.map(({ said }) => said)).toEqual(teams)
    expect(shown.find(({ whole }) => whole === '하나은행')!.texts).toEqual(['하나', '은행'])
  })

  it('breaks a name at its space where both halves fit', () => {
    const shown = names('line', ['12-05 15:17Z', '12-06 06:39Z', '12-06 18:39Z', '12-07 05:01Z'].map((time, i): Row => [time, 3 + i]))
    expect(shown.map(({ texts }) => texts)).toEqual([['12-05', '15:17Z'], ['12-06', '06:39Z'], ['12-06', '18:39Z'], ['12-07', '05:01Z']])
  })

  it.each(['column', 'heatmap'])('keeps both lines of a name off the %s drawing and inside the picture', (kind) => {
    const long = ['하나은행', '우리은행', '삼성생명', '신한은행', '국민은행', '농협은행', '기업은행', '수협은행'].map((team, i): Row => [team, 3 + i])
    const table = [['팀', '점수'], ...long]
    const svg = draw(kind, kind === 'heatmap' ? table[0]!.map((_, i) => table.map((row) => row[i]!)) : table, 'narrow')!
    const height = Number(svg.getAttribute('viewBox')!.split(' ')[3])
    const marks = Array.from(svg.querySelectorAll('rect')).filter((rect) => rect.querySelector('title'))
    const top = Math.min(...marks.map((rect) => Number(rect.getAttribute('y'))))
    const bottom = Math.max(...marks.map((rect) => Number(rect.getAttribute('y')) + Number(rect.getAttribute('height'))))
    const baselines = names(kind, long).flatMap((name) => name.baselines)
    expect(new Set(baselines).size).toBe(2)
    for (const y of baselines) {
      if (kind === 'heatmap') expect(y).toBeLessThan(top)
      else expect(y - 11).toBeGreaterThan(bottom)
      expect(y).toBeLessThan(height)
    }
  })

  it('cuts long names only as long as they still differ', () => {
    const shown = names('column', [['서울특별시 어린이집', 3], ['부산광역시 어린이집', 5], ['제주특별자치도 어린이집', 4], ['세종특별자치시 어린이집', 2]])
    expect(shown).toHaveLength(4)
    expect(new Set(shown.map(({ said }) => said)).size).toBe(4)
  })

  it('moves the long name of the last point inside before it cuts more of it', () => {
    const shown = names('line', [['계획', 3], ['화면', 5], ['개발', 4], ['단계별 확인과 배포', 2]])
    expect(shown).toHaveLength(4)
    const spaceRightOfTheLastPoint = 24
    expect(shown.at(-1)!.end - shown.at(-1)!.start).toBeGreaterThan(2 * spaceRightOfTheLastPoint)
  })

  it('keeps the ends of names that begin alike, so that more than one stands there', () => {
    const shown = names('column', ['A', 'B', 'C'].map((form, i): Row => [`어린이집 원장 선생님 설문 응답 ${form}형`, 3 + i]))
    expect(shown.map(({ said }) => said.slice(-2))).toEqual(['A형', 'B형', 'C형'])
  })

  it('keeps the beginnings where they tell the names apart', () => {
    const shown = names('column', [['서울특별시 어린이집', 3], ['부산광역시 어린이집', 5], ['제주특별자치도 어린이집', 4], ['세종특별자치시 어린이집', 2]])
    expect(shown.map(({ said }) => said.slice(0, 2))).toEqual(['서울', '부산', '제주', '세종'])
  })

  it('draws a chart whose rows all have the same name', () => {
    expect(names('column', [['같은 이름의 긴 항목', 3], ['같은 이름의 긴 항목', 5], ['같은 이름의 긴 항목', 4]])).toHaveLength(3)
  })
})

describe('names beside their colour', () => {
  const said = (el: Element) => Array.from(el.childNodes).filter((node) => node.nodeType === Node.TEXT_NODE).map((node) => node.textContent).join('')
  const legend = (svg: SVGElement) => Array.from(svg.querySelectorAll('.masc-chart-legend text'))
  const lines = (...names: string[]) => [['글자 수', ...names], ['0', ...names.map((_, i) => 4 + i)], ['1', ...names.map((_, i) => 3 + i)]]

  it.each(['preview', 'narrow'] as const)('stand whole where the %s drawing has the room', (width) => {
    const names = ['글자당 비트 (훈련 1장)', '글자당 비트 (훈련 1·2장)', '말뭉치에 없던 연결 비율(%)']
    expect(legend(draw('line', lines(...names), width)!).map(said)).toEqual(names)
  })

  it('stay apart and inside the drawing when a row is too short for them', () => {
    const begin = '어린이집 원장 선생님이 지난 한 달 동안 답한 설문에서 고른 점수의 평균'
    const shown = legend(draw('line', lines(`${begin} 서울`, `${begin} 부산`), 'narrow')!)
    expect(new Set(shown.map(said)).size).toBe(2)
    for (const el of shown) {
      expect(Number(el.getAttribute('x')) + estimateTextWidthPx(said(el), 11)).toBeLessThanOrEqual(320)
    }
  })

  it('keep the beginnings when only two of them begin alike and all end alike', () => {
    const towns = ['서울 강남구 역삼동', '서울 강남구 역삼1동', '부산 해운대구 우동', '대구 수성구 범어동', '인천 연수구 송도동'].map((town) => `${town} 국공립 어린이집`)
    const svg = draw('heatmap', [['어린이집', '9시', '12시'], ...towns.map((town, i): Row => [town, 3 + i, 5 + i])], 'narrow')!
    const shown = towns.map((town) => said(Array.from(svg.querySelectorAll('text')).find((text) => text.querySelector('title')?.textContent === town)!))
    expect(shown.map((text) => text.slice(0, 2))).toEqual(['서울', '서울', '부산', '대구', '인천'])
  })

  it.each(['preview', 'narrow'] as const)('end before the number of a %s ring', (width) => {
    const long = '지난 한 달 동안 한 번이라도 들어온 적이 있는 어린이집 원장 선생님의 수를 모두 더한 값'
    const svg = draw('pie', [['무엇', '수'], [long, 1234567], ['그 밖', 89]], width)!
    const name = Array.from(svg.querySelectorAll('text')).find((text) => text.querySelector('title')?.textContent === long)!
    const number = Array.from(svg.querySelectorAll('text')).find((text) => text.getAttribute('text-anchor') === 'end' && text.getAttribute('y') === name.getAttribute('y'))!
    const nameEnd = Number(name.getAttribute('x')) + estimateTextWidthPx(said(name), 12)
    const numberStart = Number(number.getAttribute('x')) - estimateTextWidthPx(said(number), 11.5)
    expect(nameEnd).toBeLessThan(numberStart)
  })
})
