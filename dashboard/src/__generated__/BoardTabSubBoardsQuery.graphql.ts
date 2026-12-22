/**
 * @generated SignedSource<<6155e19164c956330260bca53a9bdea1>>
 * @relayHash 7d1ef27249d5288465092d1eddc1728b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID bbcbbf51b1c7cf9db35904c5b2453db07dbddd43b2b88ef9e9ecfb061fdbf65b

import { ConcreteRequest } from 'relay-runtime';
export type BoardSubBoardAccess = "MEMBERS_ONLY" | "OPEN" | "OWNER_ONLY" | "%future added value";
export type BoardTabSubBoardsQuery$variables = Record<PropertyKey, never>;
export type BoardTabSubBoardsQuery$data = {
  readonly boardSubBoards: {
    readonly __typename: "BoardSubBoardsReady";
    readonly subBoards: ReadonlyArray<{
      readonly access: BoardSubBoardAccess;
      readonly description: string;
      readonly name: string;
      readonly postCount: number;
      readonly slug: string;
      readonly subBoardId: string;
    }>;
  } | {
    readonly __typename: "BoardSubBoardsUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardTabSubBoardsQuery = {
  response: BoardTabSubBoardsQuery$data;
  variables: BoardTabSubBoardsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "subBoardId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "slug",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "description",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "access",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postCount",
  "storageKey": null
},
v7 = {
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
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardTabSubBoardsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardSubBoards",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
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
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "BoardSubBoardsReady",
            "abstractKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "BoardTabSubBoardsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardSubBoards",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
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
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "BoardSubBoardsReady",
            "abstractKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "7d1ef27249d5288465092d1eddc1728b",
    "id": "bbcbbf51b1c7cf9db35904c5b2453db07dbddd43b2b88ef9e9ecfb061fdbf65b",
    "metadata": {},
    "name": "BoardTabSubBoardsQuery",
    "operationKind": "query",
    "text": "query BoardTabSubBoardsQuery {\n  boardSubBoards {\n    __typename\n    ... on BoardSubBoardsReady {\n      subBoards {\n        subBoardId\n        slug\n        name\n        description\n        access\n        postCount\n        id\n      }\n    }\n    ... on BoardSubBoardsUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "cdfa98606cd82ce4881c51ba9809697b";

export default node;
