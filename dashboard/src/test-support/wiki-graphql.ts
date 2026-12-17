type Fixture = Record<string, unknown>

function isRecord(value: unknown): value is Fixture {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function pageNode(input: Fixture): Fixture {
  const {
    bodyMarkdown,
    outgoingLinks,
    embeds,
    backlinks,
    lintFindings,
    detail,
    ...common
  } = input
  const hasDetail = detail !== undefined
    || bodyMarkdown !== undefined
    || outgoingLinks !== undefined
    || embeds !== undefined
    || backlinks !== undefined
    || lintFindings !== undefined
  return {
    __typename: 'WikiPage',
    ...(typeof input.slug === 'string' ? { id: input.id ?? btoa(`WikiPage:${input.slug}`) } : {}),
    ...common,
    ...(hasDetail
      ? {
          detail: detail ?? {
            __typename: 'WikiPageDetail',
            bodyMarkdown,
            outgoingLinks,
            embeds,
            backlinks,
            lintFindings,
          },
        }
      : {}),
  }
}

function pageConnection(pages: readonly (Fixture | null)[]): Fixture {
  return {
    __typename: 'WikiPageConnection',
    totalCount: pages.length,
    edges: pages.map((node) => ({
      __typename: 'WikiPageEdge',
      cursor: node === null ? 'cursor-null' : `cursor-${String(node.slug)}`,
      node: node === null ? null : pageNode(node),
    })),
    pageInfo: {
      __typename: 'PageInfo',
      hasNextPage: false,
      hasPreviousPage: false,
      startCursor: pages.length > 0 ? `cursor-${String(pages[0]?.slug)}` : null,
      endCursor: pages.length > 0 ? `cursor-${String(pages[pages.length - 1]?.slug)}` : null,
    },
  }
}

function facets(pages: readonly Fixture[]): { tags: Fixture[]; sources: Fixture[] } {
  const tagNames = [...new Set(pages.flatMap((page) => Array.isArray(page.tags) ? page.tags as string[] : []))]
  return {
    tags: tagNames.map((tag) => ({
      __typename: 'WikiTagCount',
      tag,
      count: pages.filter((page) => Array.isArray(page.tags) && (page.tags as string[]).includes(tag)).length,
    })),
    sources: ['DIRECT_EXPERIENCE', 'RESEARCH', 'EXPERIMENT', 'OBSERVATION'].map((source) => ({
      __typename: 'WikiSourceCount',
      source,
      count: pages.filter((page) => page.source === source).length,
    })),
  }
}

export function normalizeWikiGraphqlFixture(body: unknown): unknown {
  if (!isRecord(body) || !isRecord(body.data)) return body
  const data: Fixture = { ...body.data }
  if (isRecord(data.wikiIndex)) {
    const index = { ...data.wikiIndex }
    if (Array.isArray(index.pages)) {
      const pages = index.pages.map((page) => page === null ? null : page)
      const counts = facets(pages.filter(isRecord))
      index.pages = pageConnection(pages)
      if (index.tags === undefined) index.tags = counts.tags
      if (index.sources === undefined) index.sources = counts.sources
    }
    data.wikiIndex = { __typename: 'WikiIndex', ...index }
  }
  if (isRecord(data.wikiPage)) data.wikiPage = pageNode(data.wikiPage)
  if (Array.isArray(data.wikiPages)) {
    data.wikiPages = data.wikiPages.map((page) => page === null ? null : pageNode(page))
  }
  if (isRecord(data.wikiSearch) && Array.isArray(data.wikiSearch.results)) {
    data.wikiSearch = {
      ...data.wikiSearch,
      results: data.wikiSearch.results.map((hit) => {
        if (!isRecord(hit) || isRecord(hit.page)) return hit
        const { score, matchTier, snippets, ...page } = hit
        return { score, matchTier, snippets, page: pageNode(page) }
      }),
    }
  }
  return { ...body, data }
}
