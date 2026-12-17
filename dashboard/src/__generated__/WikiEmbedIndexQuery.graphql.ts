/**
 * @generated SignedSource<<38d6a20a861b134dd584f0ee486ed552>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WikiLintKind = "BROKEN_ARTIFACT_EMBED" | "BROKEN_LINK" | "BROKEN_MEDIA_EMBED" | "BROKEN_WIKI_EMBED" | "HEARSAY_ONLY" | "INVALID_EMBED" | "MISSING_SOURCES" | "ORPHAN" | "ORPHAN_UNCONFIRMED" | "REVISION_LOG_GAP" | "REVISION_LOG_HOLE" | "UNREADABLE_PAGE" | "UNSUPPORTED_EMBED" | "UNSUPPORTED_LINK" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
export type WikiEmbedIndexQuery$variables = Record<PropertyKey, never>;
export type WikiEmbedIndexQuery$data = {
  readonly wikiIndex: {
    readonly lint: {
      readonly counts: ReadonlyArray<{
        readonly count: number;
        readonly kind: WikiLintKind;
      }>;
      readonly duplicateTitleCandidates: ReadonlyArray<{
        readonly pageA: string;
        readonly pageB: string;
        readonly reason: string;
        readonly titleA: string;
        readonly titleB: string;
      }>;
      readonly findings: ReadonlyArray<{
        readonly file: string | null | undefined;
        readonly form: string | null | undefined;
        readonly kind: WikiLintKind;
        readonly line: number | null | undefined;
        readonly page: string | null | undefined;
        readonly reason: string | null | undefined;
        readonly subject: string;
        readonly target: string | null | undefined;
      }>;
      readonly logHoleSuppressed: boolean;
      readonly orphans: ReadonlyArray<string>;
      readonly totalFindings: number;
    };
    readonly pages: {
      readonly edges: ReadonlyArray<{
        readonly node: {
          readonly author: string;
          readonly backlinkCount: number;
          readonly created: string;
          readonly file: string;
          readonly hearsayCount: number;
          readonly id: string;
          readonly outgoingLinkCount: number;
          readonly revision: number;
          readonly sha256: string;
          readonly slug: string;
          readonly source: WikiSource;
          readonly sourcesCount: number;
          readonly summary: string;
          readonly tags: ReadonlyArray<string>;
          readonly title: string;
          readonly updated: string;
        };
      }>;
    };
    readonly pagesReadable: number;
    readonly pagesTotal: number;
    readonly pagesUnreadable: number;
    readonly unreadablePages: ReadonlyArray<{
      readonly file: string;
      readonly reason: string;
    }>;
  };
};
export type WikiEmbedIndexQuery = {
  response: WikiEmbedIndexQuery$data;
  variables: WikiEmbedIndexQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WikiIndex",
    "kind": "LinkedField",
    "name": "wikiIndex",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesReadable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesUnreadable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": [
          {
            "kind": "Literal",
            "name": "first",
            "value": 100
          },
          {
            "kind": "Literal",
            "name": "sort",
            "value": "UPDATED"
          }
        ],
        "concreteType": "WikiPageConnection",
        "kind": "LinkedField",
        "name": "pages",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiPageEdge",
            "kind": "LinkedField",
            "name": "edges",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "node",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "slug",
                    "storageKey": null
                  },
                  (v0/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "title",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "summary",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "source",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "author",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "created",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "updated",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "revision",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "tags",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "backlinkCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "outgoingLinkCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sourcesCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hearsayCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sha256",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": "pages(first:100,sort:\"UPDATED\")"
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiUnreadablePage",
        "kind": "LinkedField",
        "name": "unreadablePages",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiLint",
        "kind": "LinkedField",
        "name": "lint",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalFindings",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "logHoleSuppressed",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "orphans",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiLintCount",
            "kind": "LinkedField",
            "name": "counts",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "count",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiDuplicateTitleCandidate",
            "kind": "LinkedField",
            "name": "duplicateTitleCandidates",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "pageA",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "titleA",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "pageB",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "titleB",
                "storageKey": null
              },
              (v1/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiLintFinding",
            "kind": "LinkedField",
            "name": "findings",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "subject",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "page",
                "storageKey": null
              },
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "line",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "target",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "form",
                "storageKey": null
              },
              (v1/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiEmbedIndexQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "WikiEmbedIndexQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "2f26457d0414ae4aa68c3157cb32ada5",
    "id": null,
    "metadata": {},
    "name": "WikiEmbedIndexQuery",
    "operationKind": "query",
    "text": "query WikiEmbedIndexQuery {\n  wikiIndex {\n    pagesTotal\n    pagesReadable\n    pagesUnreadable\n    pages(first: 100, sort: UPDATED) {\n      edges {\n        node {\n          id\n          slug\n          file\n          title\n          summary\n          source\n          author\n          created\n          updated\n          revision\n          tags\n          backlinkCount\n          outgoingLinkCount\n          sourcesCount\n          hearsayCount\n          sha256\n        }\n      }\n    }\n    unreadablePages {\n      file\n      reason\n    }\n    lint {\n      totalFindings\n      logHoleSuppressed\n      orphans\n      counts {\n        kind\n        count\n      }\n      duplicateTitleCandidates {\n        pageA\n        titleA\n        pageB\n        titleB\n        reason\n      }\n      findings {\n        kind\n        subject\n        page\n        file\n        line\n        target\n        form\n        reason\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ee7888e4899f6b4aef27dffff5596d4a";

export default node;
