/**
 * @generated SignedSource<<c91326b8681c21747c7d87c1e9570cfb>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type BoardSource = "COMMENTS" | "POSTS" | "REACTIONS" | "VOTES" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type BoardFeed_query$data = {
  readonly boardPosts: {
    readonly edges: ReadonlyArray<{
      readonly node: {
        readonly postId: string;
        readonly " $fragmentSpreads": FragmentRefs<"BoardPostHead_post" | "BoardRow_post">;
      };
    }>;
    readonly pageInfo: {
      readonly endCursor: string | null | undefined;
      readonly hasNextPage: boolean;
    };
    readonly unreadableSources: ReadonlyArray<BoardSource>;
  };
  readonly " $fragmentType": "BoardFeed_query";
};
export type BoardFeed_query$key = {
  readonly " $data"?: BoardFeed_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardFeed_query">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "count"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "cursor"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "excludeSystem"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "hearth"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "search"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "sortBy"
    }
  ],
  "kind": "Fragment",
  "metadata": {
    "connection": [
      {
        "count": "count",
        "cursor": "cursor",
        "direction": "forward",
        "path": [
          "boardPosts"
        ]
      }
    ]
  },
  "name": "BoardFeed_query",
  "selections": [
    {
      "alias": "boardPosts",
      "args": [
        {
          "kind": "Variable",
          "name": "excludeSystem",
          "variableName": "excludeSystem"
        },
        {
          "kind": "Variable",
          "name": "hearth",
          "variableName": "hearth"
        },
        {
          "kind": "Variable",
          "name": "query",
          "variableName": "search"
        },
        {
          "kind": "Variable",
          "name": "sortBy",
          "variableName": "sortBy"
        }
      ],
      "concreteType": "BoardPostConnection",
      "kind": "LinkedField",
      "name": "__BoardFeed_boardPosts_connection",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "BoardPostEdge",
          "kind": "LinkedField",
          "name": "edges",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "concreteType": "BoardPost",
              "kind": "LinkedField",
              "name": "node",
              "plural": false,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "postId",
                  "storageKey": null
                },
                {
                  "args": null,
                  "kind": "FragmentSpread",
                  "name": "BoardPostHead_post"
                },
                {
                  "args": null,
                  "kind": "FragmentSpread",
                  "name": "BoardRow_post"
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
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unreadableSources",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};

(node as any).hash = "1ea19b63f84405b86e53a763137ee143";

export default node;
