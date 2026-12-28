/**
 * @generated SignedSource<<a4cce0b9f37f055d56aa2830f059b36e>>
 * @relayHash c40c2f29331f719fc39fc66007254e66
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2ea3eaca6011ea818ec81cdb4a8330c88019216c52cf256d9bd68a0789bced94

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardSortOrder = "DISCUSSED" | "HOT" | "RECENT" | "TRENDING" | "UPDATED" | "%future added value";
export type BoardListQuery$variables = {
  count: number;
  excludeSystem: boolean;
  hearth?: string | null | undefined;
  search?: string | null | undefined;
  sortBy: BoardSortOrder;
};
export type BoardListQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"BoardFeed_query" | "BoardHearths_query">;
};
export type BoardListQuery = {
  response: BoardListQuery$data;
  variables: BoardListQuery$variables;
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
v1 = {
  "kind": "Variable",
  "name": "excludeSystem",
  "variableName": "excludeSystem"
},
v2 = {
  "kind": "Variable",
  "name": "hearth",
  "variableName": "hearth"
},
v3 = {
  "kind": "Variable",
  "name": "sortBy",
  "variableName": "sortBy"
},
v4 = [
  {
    "kind": "Literal",
    "name": "excludeSuperseded",
    "value": true
  },
  (v1/*:: as any*/),
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "count"
  },
  (v2/*:: as any*/),
  {
    "kind": "Variable",
    "name": "query",
    "variableName": "search"
  },
  (v3/*:: as any*/)
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardListQuery",
    "selections": [
      {
        "args": [
          {
            "kind": "Variable",
            "name": "count",
            "variableName": "count"
          },
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          {
            "kind": "Variable",
            "name": "search",
            "variableName": "search"
          },
          (v3/*:: as any*/)
        ],
        "kind": "FragmentSpread",
        "name": "BoardFeed_query"
      },
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "BoardHearths_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardListQuery",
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
                    "name": "visibility",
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
                  (v6/*:: as any*/),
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
          "excludeSystem",
          "hearth",
          "query",
          "sortBy"
        ],
        "handle": "connection",
        "key": "BoardFeed_boardPosts",
        "kind": "LinkedHandle",
        "name": "boardPosts"
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "BoardHearth",
        "kind": "LinkedField",
        "name": "boardHearths",
        "plural": true,
        "selections": [
          (v7/*:: as any*/),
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardSubBoards",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardSubBoard",
                "kind": "LinkedField",
                "name": "subBoards",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "slug",
                    "storageKey": null
                  },
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "description",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "postCount",
                    "storageKey": null
                  },
                  (v6/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "BoardSubBoardsReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "detail",
                "storageKey": null
              }
            ],
            "type": "BoardSubBoardsUnavailable",
            "abstractKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "c40c2f29331f719fc39fc66007254e66",
    "id": "2ea3eaca6011ea818ec81cdb4a8330c88019216c52cf256d9bd68a0789bced94",
    "metadata": {},
    "name": "BoardListQuery",
    "operationKind": "query",
    "text": "query BoardListQuery(\n  $count: Int!\n  $excludeSystem: Boolean!\n  $hearth: String\n  $search: String\n  $sortBy: BoardSortOrder!\n) {\n  ...BoardFeed_query_uoiMA\n  ...BoardHearths_query\n}\n\nfragment BoardAudience_audience on BoardAudience {\n  __isBoardAudience: __typename\n  __typename\n  ... on BoardAudienceTargets {\n    targets\n  }\n  ... on BoardAudienceBroadcast {\n    broadcast\n  }\n}\n\nfragment BoardFeed_query_uoiMA on Query {\n  boardPosts(first: $count, excludeSuperseded: true, excludeSystem: $excludeSystem, hearth: $hearth, query: $search, sortBy: $sortBy) {\n    edges {\n      node {\n        postId\n        ...BoardPostHead_post\n        ...BoardRow_post\n        id\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n    unreadableSources\n  }\n}\n\nfragment BoardHearths_query on Query {\n  boardHearths {\n    name\n    count\n  }\n  boardSubBoards {\n    __typename\n    ... on BoardSubBoardsReady {\n      subBoards {\n        slug\n        name\n        description\n        postCount\n        id\n      }\n    }\n    ... on BoardSubBoardsUnavailable {\n      detail\n    }\n  }\n}\n\nfragment BoardPostHead_post on BoardPost {\n  title\n  author\n  visibility\n  hearth\n  pinned\n  createdAtIso\n  updatedAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n  origin {\n    turnRef\n  }\n}\n\nfragment BoardRow_post on BoardPost {\n  title\n  author\n  visibility\n  hearth\n  pinned\n  votes\n  replyCount\n  attachmentCount\n  predecessorCount\n  updatedAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n}\n"
  }
};
})();

(node as any).hash = "f4d4da8dd33e6bd7794c8d4ff3a51d91";

export default node;
