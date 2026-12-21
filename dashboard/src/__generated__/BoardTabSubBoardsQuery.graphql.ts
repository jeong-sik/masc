/**
 * @generated SignedSource<<9723c318bda5bd24e7bb01458ec85c2d>>
 * @relayHash afa0feddddd354748061a3957e4e83fa
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 3284997babedeac997dd63bf89cb53cadc433d77da25003cbb1f880ac4792bd9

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
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "boardSubBoards",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "__typename",
        "storageKey": null
      },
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
                "name": "subBoardId",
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
                "name": "name",
                "storageKey": null
              },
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
                "name": "access",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "postCount",
                "storageKey": null
              }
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
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardTabSubBoardsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "BoardTabSubBoardsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "id": "3284997babedeac997dd63bf89cb53cadc433d77da25003cbb1f880ac4792bd9",
    "metadata": {},
    "name": "BoardTabSubBoardsQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "cdfa98606cd82ce4881c51ba9809697b";

export default node;
