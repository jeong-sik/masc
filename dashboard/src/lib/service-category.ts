/** The groups that services are offered in, in the order a screen shows them. */

const NAMES = {
  communication: '대화 · 메일 · 회의',
  planning: '일정 · 할 일',
  documents: '문서 · 파일',
  design: '디자인 · 웹사이트',
  development: '개발 · 배포',
  monitoring: '모니터링 · 장애',
  data: '데이터 · 분석',
  customers: '고객 · 마케팅 · 채용',
  payments: '결제 · 정산',
  ai: 'AI · 자동화',
} as const

export type ServiceCategory = keyof typeof NAMES

const CATEGORIES = Object.keys(NAMES) as readonly ServiceCategory[]

/** The category the server names, or none for a service that was declared without one. */
export function serviceCategoryOf(raw: unknown): ServiceCategory | undefined {
  return CATEGORIES.find(category => category === raw)
}

/** What a screen calls the group, which a person may type to find it. */
export const categoryName = (category: ServiceCategory): string => NAMES[category]

interface Group<T> {
  readonly name: string
  readonly services: readonly T[]
}

/** The services by category, each group in the order given. The ones without a category come last. */
export function groupByCategory<T extends { readonly category?: ServiceCategory }>(services: readonly T[]): readonly Group<T>[] {
  const under = (category: ServiceCategory | undefined) => services.filter(service => service.category === category)
  return [
    ...CATEGORIES.map(category => ({ name: NAMES[category], services: under(category) })),
    { name: '기타', services: under(undefined) },
  ].filter(group => group.services.length > 0)
}
