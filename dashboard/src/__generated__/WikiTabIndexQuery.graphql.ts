/**
 * @generated SignedSource<<8ddab2e728831dda0e573f87b6f97196>>
 * @relayHash 42da2dfd00d4e5a3d3d371cd12b84031
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ca5a534b7b346d5e6e339e7a448a3b6148af73a53ba4de8b5b724fd4e4540691

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiPageSort = "RANK" | "TITLE" | "UPDATED" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
export type WikiTabIndexQuery$variables = {
  count?: number | null | undefined;
  sort?: WikiPageSort | null | undefined;
  source?: WikiSource | null | undefined;
  tag?: string | null | undefined;
};
export type WikiTabIndexQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"WikiPageList_query">;
};
export type WikiTabIndexQuery = {
  response: WikiTabIndexQuery$data;
  variables: WikiTabIndexQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": 50,
  "kind": "LocalArgument",
  "name": "count"
},
v1 = {
  "defaultValue": "UPDATED",
  "kind": "LocalArgument",
  "name": "sort"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "source"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "tag"
},
v4 = {
  "kind": "Variable",
  "name": "sort",
  "variableName": "sort"
},
v5 = {
  "kind": "Variable",
  "name": "source",
  "variableName": "source"
},
v6 = {
  "kind": "Variable",
  "name": "tag",
  "variableName": "tag"
},
v7 = [
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "count"
  },
  (v4/*:: as any*/),
  (v5/*:: as any*/),
  (v6/*:: as any*/)
],
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "count",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabIndexQuery",
    "selections": [
      {
        "args": [
          {
            "kind": "Variable",
            "name": "count",
            "variableName": "count"
          },
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/)
        ],
        "kind": "FragmentSpread",
        "name": "WikiPageList_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v3/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "WikiTabIndexQuery",
    "selections": [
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
            "args": (v7/*:: as any*/),
            "concreteType": "WikiPageConnection",
            "kind": "LinkedField",
            "name": "pages",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "totalCount",
                "storageKey": null
              },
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
                      (v8/*:: as any*/),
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
                        "name": "__typename",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "cursor",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PageInfo",
                "kind": "LinkedField",
                "name": "pageInfo",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "endCursor",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hasNextPage",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": (v7/*:: as any*/),
            "filters": [
              "sort",
              "tag",
              "source"
            ],
            "handle": "connection",
            "key": "WikiPageList_pages",
            "kind": "LinkedHandle",
            "name": "pages"
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiTagCount",
            "kind": "LinkedField",
            "name": "tags",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "tag",
                "storageKey": null
              },
              (v9/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiSourceCount",
            "kind": "LinkedField",
            "name": "sources",
            "plural": true,
            "selections": [
              (v8/*:: as any*/),
              (v9/*:: as any*/)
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
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "42da2dfd00d4e5a3d3d371cd12b84031",
    "id": "ca5a534b7b346d5e6e339e7a448a3b6148af73a53ba4de8b5b724fd4e4540691",
    "metadata": {},
    "name": "WikiTabIndexQuery",
    "operationKind": "query",
    "text": "query WikiTabIndexQuery(\n  $count: Int = 50\n  $sort: WikiPageSort = UPDATED\n  $tag: String\n  $source: WikiSource\n) {\n  ...WikiPageList_query_4gnfIR\n}\n\nfragment WikiPageList_query_4gnfIR on Query {\n  wikiIndex {\n    pagesTotal\n    pagesReadable\n    pagesUnreadable\n    pages(first: $count, sort: $sort, tag: $tag, source: $source) {\n      totalCount\n      edges {\n        node {\n          id\n          slug\n          title\n          summary\n          source\n          updated\n          revision\n          tags\n          backlinkCount\n          __typename\n        }\n        cursor\n      }\n      pageInfo {\n        endCursor\n        hasNextPage\n      }\n    }\n    tags {\n      tag\n      count\n    }\n    sources {\n      source\n      count\n    }\n    lint {\n      totalFindings\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "dc8800185b080d1979cce017608713fc";

export default node;
