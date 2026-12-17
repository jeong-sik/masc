# Wiki Relay Best Practices Design

## Intent and why

Wiki 진단 반복과 중복 요청은 #60270에서 줄였지만, 현재 Dashboard는 Relay 응답을 `resourceCache`와 React 상태로 복사하고 목록·검색·상세를 서로 다른 GraphQL 타입으로 읽는다. Relay의 fragment 데이터 마스킹, 정규화, Connection, 구독형 query, mutation 응답 갱신을 실제로 얻지 못한다.

이 변경은 Wiki 읽기·검색·임베드·저장에 Relay 21.0.1 공식 문서의 해당 관행을 끝까지 적용한다. 사용자에게는 기존 Wiki 목록, 필터, Lint, 문서 탭, 검색, Log, 임베드, CAS 편집과 정보/경고 분류가 그대로 보여야 한다.

## Goals

- 목록·검색·상세·mutation이 하나의 canonical `WikiPage` Node를 사용한다.
- `WikiIndex.pages`는 keyset cursor, 서버 정렬·필터, `PageInfo`를 갖는 Connection이다.
- 화면은 preload + `usePreloadedQuery` + colocated `useFragment`로 렌더링하고, 목록은 `usePaginationFragment`를 사용한다.
- `store-or-network`를 기본으로 하고 명시적 새로고침과 SSE 재검증을 구분한다. Suspense와 ErrorBoundary가 로딩·실패를 표시한다.
- 검색·임베드에 페이지별 네트워크 조회가 없고, 임베드 카드는 slug 일괄 조회와 `Map`을 사용한다.
- 저장은 typed GraphQL mutation 결과와 canonical Node를 반환한다. 성공 시 상세 재요청이 없고, CAS 충돌 응답은 최신 페이지를 포함한다.
- REST Wiki 계약과 TUI의 기존 동작을 유지하면서 GraphQL Connection·detail 형식으로 생성 쿼리를 갱신한다.

## Non-goals and applicability

- GraphQL subscription, `@defer`/`@stream`, persisted query, optimistic CAS revision은 도입하지 않는다. 현재 서버와 제품 시나리오에 해당 입력이 없다. 라이브 변경은 기존 인증 SSE와 `subscribeObserverFrames`가 담당한다.
- Wiki 저장소를 데이터베이스로 교체하지 않는다. Connection은 네트워크와 클라이언트 탐색을 줄이며, 한 요청 안의 Wiki 분석은 기존 읽기 모델을 공유한다.
- Dashboard의 다른 workspace나 무관한 `resourceCache` 소비자는 바꾸지 않는다.
- Wiki 경고 분류와 편집기의 시각 디자인은 바꾸지 않는다.

## Constraints

- `react-relay`/`relay-runtime`/`relay-compiler` 21.0.1을 사용하고 새 의존성을 추가하지 않는다.
- MASC Native Stack 네 개로 나누고, 외부 coding session에서 로컬 Dune 빌드를 실행하지 않는다. OCaml은 현재 head의 targeted CI와 독립 source review로 검증한다.
- 기존 REST `PUT /api/v1/wiki/:slug`와 GraphQL mutation은 한 저장 구현을 공유한다. CAS·파일 잠금·atomic write·journal·audit·SSE를 복제하지 않는다.
- `slug`는 편집 중 변경할 수 없으므로 `Base64("WikiPage:" + slug)`가 Node ID다. Node 조회는 다른 타입 ID와 잘못된 Base64를 `null`로 처리한다.
- 세션 epoch 변경 시 새 Relay Environment를 사용하는 보안 경계를 유지한다.

## Canonical GraphQL model

```graphql
type WikiPage implements Node {
  id: ID!
  slug: String!
  file: String!
  title: String!
  summary: String!
  source: WikiSource!
  author: String!
  created: String!
  updated: String!
  revision: Int!
  tags: [String!]!
  backlinkCount: Int!
  outgoingLinkCount: Int!
  sourcesCount: Int!
  hearsayCount: Int!
  sha256: String!
  detail: WikiPageDetail!
}

type WikiPageDetail {
  bodyMarkdown: String!
  outgoingLinks: [WikiOutgoingLink!]!
  embeds: [WikiEmbed!]!
  backlinks: [String!]!
  lintFindings: [WikiLintFinding!]!
}

type WikiIndex {
  pagesTotal: Int!
  pagesReadable: Int!
  pagesUnreadable: Int!
  pages(first: Int, after: String, last: Int, before: String,
        sort: WikiPageSort, tag: String, source: WikiSource): WikiPageConnection!
  tags: [WikiTagCount!]!
  sources: [WikiSourceCount!]!
  unreadablePages: [WikiUnreadablePage!]!
  lint: WikiLint!
}

type WikiSearchHit {
  page: WikiPage!
  score: Float!
  matchTier: WikiSearchTier!
  snippets: [WikiSearchSnippet!]!
}
```

- `WikiPageSummary`와 검색 hit의 복제 페이지 필드를 제거한다. `WikiPage.detail`은 상세 fragment가 요청할 때만 resolve하므로 목록·검색·임베드는 본문을 읽지 않는다.
- `pages`의 `totalCount`는 필터 적용 후 전체 개수고, `WikiIndex.pagesTotal`은 전체 Wiki 개수다. tag/source facet은 필터와 무관하게 전체 readable page를 집계한다.
- 정렬은 `UPDATED`(수정일 내림차순), `TITLE`(소문자 제목 오름차순), `RANK`(backlink 내림차순)이며 slug를 최종 tie-breaker로 사용한다. cursor는 정렬 키와 slug를 포함해 항목이 사라진 뒤에도 keyset 경계를 유지한다. 생략한 정렬은 기존 TUI/REST와 같은 `TITLE`이고 Dashboard는 항상 `UPDATED`를 명시한다.
- `Query.wikiPages(slugs: [String!]!): [WikiPage]!`는 입력 순서를 유지하고 없는 slug를 `null`로 반환한다. 한 index 분석으로 전체 요청을 처리한다.
- `Wiki_search.search_loaded`는 이미 읽은 page 목록에서 순위를 계산한다. GraphQL 검색은 한 Wiki 분석으로 index row와 검색 결과를 함께 만들어 페이지별 상세 조회를 하지 않는다. REST 검색은 기존 `Wiki_search.search`를 그대로 사용한다.

## Dashboard read architecture

- `wiki-tab.ts`는 query lifetime과 문서 탭·편집 상태를 소유한다. `wiki-page-list.ts`, `wiki-page-detail.ts`, `wiki-lint-panel.ts`, `wiki-search-results.ts`, `wiki-log-panel.ts`가 각각 fragment와 렌더링을 소유한다.
- Query fragment `WikiPageList_query`는 `@refetchable`, `@argumentDefinitions`, `@connection(key: "WikiPageList_pages", filters: ["sort", "tag", "source"])`를 사용한다. 행·임베드 선택은 child fragment로 조합한다.
- `loadQuery`/`useQueryLoader`와 `usePreloadedQuery`를 사용한다. 최초 로드는 `store-or-network`, 명시적 새로고침은 network read 후 `store-only` reference로 기존 화면을 유지한다.
- `loadNext`와 Connection refetch는 `startTransition`으로 감싼다. 정렬·태그·출처 변경은 Connection 변수 refetch이며 클라이언트의 부분 목록 필터링이 아니다.
- 상세·검색·Log는 선택된 slug, 제출된 검색어, 활성 보기에 따라 preload한다. 오래된 query reference는 dispose하고 ErrorBoundary retry가 새 network read를 만든다.
- `wiki`/`wiki_updated` SSE frame과 stream resync는 mounted Relay read를 재검증한다. 여러 frame이 한 chunk에 있으면 한 번만 읽고, unmount 시 listener를 정리한다.
- React 외부의 CAS conflict 처리와 Markdown hydration에만 `fetchQuery` + `readInlineData`를 사용한다. React 상태로 전체 응답 DTO를 복사하지 않는다.

## Embed architecture

- hydration은 컨테이너의 유효한 Wiki slug를 중복 제거해 `MarkdownEmbedRuntimeWikiPagesQuery` 한 번으로 읽는다.
- `readInlineData(WikiEmbedCard_page)` 결과를 slug-keyed `Map`에 저장하고 각 카드는 O(1)로 조회한다. 입력의 `null`은 기존 `문서 없음` pill로 표시한다.
- picker는 목록 Connection의 이미 로드된 canonical node와 같은 pagination controller를 공유한다. 검색어가 있으면 `wikiSearch`를 사용하고, 빈 검색어는 복사하지 않은 Connection row를 보여준다.

## Save architecture

- `Wiki_page_save`가 검증, 단일 durable lock, CAS, revision, atomic write, journal/index, audit, media warnings와 기존 `tui_v2_dataset_changed` 알림을 담당한다. REST adapter는 JSON과 HTTP 상태만 변환한다.
- `Mutation.saveWikiPage(input: SaveWikiPageInput!): SaveWikiPageResult!`은 `SaveWikiPageSuccess`, `SaveWikiPageConflict`, `SaveWikiPageValidationFailure`, `SaveWikiPageUnavailable` union을 반환한다.
- success는 `CREATED|UPDATED`, warnings, missing media와 `page { ...WikiPageDetail_page }`를 반환한다. conflict는 message와 최신 `page`를 반환한다. 권한 거부는 기존 GraphQL FORBIDDEN 경로를 사용한다.
- Dashboard는 `useMutation<WikiTabSaveMutation>`을 사용한다. 성공 fragment가 같은 Node ID의 상세·목록·검색을 갱신하므로 상세를 다시 요청하지 않는다. 목록 membership·facet·Lint처럼 파생 범위가 넓은 값만 Connection을 한 번 refetch한다.
- 낙관적 revision은 만들지 않는다. 서버가 확정한 revision과 CAS 충돌 최신본만 편집 상태에 반영한다.

## Test and acceptance evidence

- Node round-trip, 잘못된 ID, summary/detail 공통 ID, summary 타입 부재, search Node 참조를 GraphQL 실행 테스트로 확인한다.
- 3개 이상 페이지에서 정렬·필터·facet·`first/after`·`last/before`·악성 cursor·삭제된 cursor anchor를 확인한다.
- Dashboard는 50개 첫 페이지 + 다음 페이지, 필터 refetch, store-or-network 재사용, 상세 mutation의 목록 반영, ErrorBoundary 재시도, SSE chunk coalescing을 확인한다.
- 임베드 3개에 Wiki 요청 1개와 `Map` 조회를 확인하고, artifact 동작과 미디어 lazy loading은 유지한다.
- 생성·수정·CAS 충돌·검증 실패·권한 거부·저장소 실패를 확인하고 mutation 성공 후 상세 추가 요청이 0개임을 확인한다.
- `pnpm relay`, `relay:check`, `typecheck`, `check:unreached`, 관련 및 전체 Dashboard test, ESLint, `vite build`, TUI query generator check를 통과한다.
- 실제 8935-compatible backend와 Vite 화면에서 52개 이상 Wiki의 페이지 이동, 필터, 상세, 임베드, 생성·CAS 편집을 확인한다. OCaml은 targeted CI에서 확인한다.

## Implementation choices made by the builder

- 4-layer Native Stack과 Native inline execution을 선택했다. (1) canonical server/read contract, (2) fragment index/Lint, (3) detail/search/log/embed, (4) shared save mutation이다.
- `WikiPage.detail` 중첩을 선택해 목록의 비용과 canonical Node 정규화를 함께 유지한다.
- Connection membership만 refetch하고 상세는 mutation fragment로 갱신한다. 저장마다 모든 Wiki 데이터를 다시 읽지 않는다.
