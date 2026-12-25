/**
 * @generated SignedSource<<61eae09353f9f0226225a3e469d7e5b0>>
 * @relayHash a05673d542c7e88c4abdfe7c6f7fd81a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 5e1f46c2228399cde54e55772096cfab6cbc11b17ce0540d569925b7c3ea49bb

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardSortOrder = "DISCUSSED" | "HOT" | "RECENT" | "TRENDING" | "UPDATED" | "%future added value";
export type BoardFeedPageQuery$variables = {
  count: number;
  cursor?: string | null | undefined;
  hearth?: string | null | undefined;
  search?: string | null | undefined;
  signalOnly: boolean;
  sortBy: BoardSortOrder;
};
export type BoardFeedPageQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"BoardFeed_query">;
};
export type BoardFeedPageQuery = {
  response: BoardFeedPageQuery$data;
  variables: BoardFeedPageQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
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
    "name": "signalOnly"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "sortBy"
  }
],
v1 = {
  "kind": "Variable",
  "name": "hearth",
  "variableName": "hearth"
},
v2 = {
  "kind": "Variable",
  "name": "signalOnly",
  "variableName": "signalOnly"
},
v3 = {
  "kind": "Variable",
  "name": "sortBy",
  "variableName": "sortBy"
},
v4 = [
  {
    "kind": "Variable",
    "name": "after",
    "variableName": "cursor"
  },
  {
    "kind": "Literal",
    "name": "excludeSuperseded",
    "value": true
  },
  {
    "kind": "Variable",
    "name": "excludeSystem",
    "variableName": "signalOnly"
  },
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "count"
  },
  (v1/*:: as any*/),
  {
    "kind": "Variable",
    "name": "query",
    "variableName": "search"
  },
  (v2/*:: as any*/),
  (v3/*:: as any*/)
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardFeedPageQuery",
    "selections": [
      {
        "args": [
          {
            "kind": "Variable",
            "name": "count",
            "variableName": "count"
          },
          {
            "kind": "Variable",
            "name": "cursor",
            "variableName": "cursor"
          },
          (v1/*:: as any*/),
          {
            "kind": "Variable",
            "name": "search",
            "variableName": "search"
          },
          (v2/*:: as any*/),
          (v3/*:: as any*/)
        ],
        "kind": "FragmentSpread",
        "name": "BoardFeed_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardFeedPageQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": "BoardPostConnection",
        "kind": "LinkedField",
        "name": "boardPosts",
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
                    "name": "author",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hearth",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "pinned",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "createdAtIso",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "updatedAtIso",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "audience",
                    "plural": false,
                    "selections": [
                      (v5/*:: as any*/),
                      {
                        "kind": "TypeDiscriminator",
                        "abstractKey": "__isBoardAudience"
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "targets",
                            "storageKey": null
                          }
                        ],
                        "type": "BoardAudienceTargets",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "broadcast",
                            "storageKey": null
                          }
                        ],
                        "type": "BoardAudienceBroadcast",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "BoardPostOrigin",
                    "kind": "LinkedField",
                    "name": "origin",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "turnRef",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "votes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "replyCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "attachmentCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "predecessorCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
                  (v5/*:: as any*/)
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
      },
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "filters": [
          "hearth",
          "query",
          "signalOnly",
          "sortBy"
        ],
        "handle": "connection",
        "key": "BoardFeed_boardPosts",
        "kind": "LinkedHandle",
        "name": "boardPosts"
      }
    ]
  },
  "params": {
    "cacheID": "a05673d542c7e88c4abdfe7c6f7fd81a",
    "id": "5e1f46c2228399cde54e55772096cfab6cbc11b17ce0540d569925b7c3ea49bb",
    "metadata": {},
    "name": "BoardFeedPageQuery",
    "operationKind": "query",
    "text": "query BoardFeedPageQuery(\n  $count: Int!\n  $cursor: String\n  $hearth: String\n  $search: String\n  $signalOnly: Boolean!\n  $sortBy: BoardSortOrder!\n) {\n  ...BoardFeed_query_20dpJp\n}\n\nfragment BoardAudience_audience on BoardAudience {\n  __isBoardAudience: __typename\n  __typename\n  ... on BoardAudienceTargets {\n    targets\n  }\n  ... on BoardAudienceBroadcast {\n    broadcast\n  }\n}\n\nfragment BoardFeed_query_20dpJp on Query {\n  boardPosts(first: $count, after: $cursor, excludeSuperseded: true, excludeSystem: $signalOnly, hearth: $hearth, query: $search, signalOnly: $signalOnly, sortBy: $sortBy) {\n    edges {\n      node {\n        postId\n        ...BoardPostHead_post\n        ...BoardRow_post\n        id\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n    unreadableSources\n  }\n}\n\nfragment BoardPostHead_post on BoardPost {\n  title\n  author\n  hearth\n  pinned\n  createdAtIso\n  updatedAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n  origin {\n    turnRef\n  }\n}\n\nfragment BoardRow_post on BoardPost {\n  title\n  author\n  hearth\n  pinned\n  votes\n  replyCount\n  attachmentCount\n  predecessorCount\n  updatedAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n}\n"
  }
};
})();

(node as any).hash = "cb387eec96e88092a932158b56aad003";

export default node;
