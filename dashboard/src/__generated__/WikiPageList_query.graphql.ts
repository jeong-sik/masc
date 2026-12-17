/**
 * @generated SignedSource<<83ea6e508b8c63e6c260f97d4b1dc051>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WikiPageList_query$data = {
  readonly wikiIndex: {
    readonly lint: {
      readonly totalFindings: number;
    };
    readonly pages: {
      readonly edges: ReadonlyArray<{
        readonly node: {
          readonly id: string;
          readonly " $fragmentSpreads": FragmentRefs<"WikiPageRow_page">;
        };
      }>;
      readonly totalCount: number;
    };
    readonly pagesReadable: number;
    readonly pagesTotal: number;
    readonly pagesUnreadable: number;
    readonly sources: ReadonlyArray<{
      readonly count: number;
      readonly source: WikiSource;
    }>;
    readonly tags: ReadonlyArray<{
      readonly count: number;
      readonly tag: string;
    }>;
  };
  readonly " $fragmentType": "WikiPageList_query";
};
export type WikiPageList_query$key = {
  readonly " $data"?: WikiPageList_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiPageList_query">;
};

import WikiPageListPaginationQuery_graphql from './WikiPageListPaginationQuery.graphql';

const node: ReaderFragment = (function(){
var v0 = [
  "wikiIndex",
  "pages"
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "count",
  "storageKey": null
};
return {
  "argumentDefinitions": [
    {
      "defaultValue": 50,
      "kind": "LocalArgument",
      "name": "count"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "cursor"
    },
    {
      "defaultValue": "UPDATED",
      "kind": "LocalArgument",
      "name": "sort"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "source"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "tag"
    }
  ],
  "kind": "Fragment",
  "metadata": {
    "connection": [
      {
        "count": "count",
        "cursor": "cursor",
        "direction": "forward",
        "path": (v0/*:: as any*/)
      }
    ],
    "refetch": {
      "connection": {
        "forward": {
          "count": "count",
          "cursor": "cursor"
        },
        "backward": null,
        "path": (v0/*:: as any*/)
      },
      "fragmentPathInResult": [],
      "operation": WikiPageListPaginationQuery_graphql
    }
  },
  "name": "WikiPageList_query",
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
          "alias": "pages",
          "args": [
            {
              "kind": "Variable",
              "name": "sort",
              "variableName": "sort"
            },
            {
              "kind": "Variable",
              "name": "source",
              "variableName": "source"
            },
            {
              "kind": "Variable",
              "name": "tag",
              "variableName": "tag"
            }
          ],
          "concreteType": "WikiPageConnection",
          "kind": "LinkedField",
          "name": "__WikiPageList_pages_connection",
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
                      "args": null,
                      "kind": "FragmentSpread",
                      "name": "WikiPageRow_page"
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
            (v1/*:: as any*/)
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
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "source",
              "storageKey": null
            },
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
            }
          ],
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};
})();

(node as any).hash = "31691c1d00fa995a5e5c804a9c4c7ed4";

export default node;
