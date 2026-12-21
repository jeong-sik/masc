/**
 * @generated SignedSource<<fe93254b4f85ee68e84107025ca11a3c>>
 * @relayHash deb4ba86a7ae6d24400b1d7ce0b0afb1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 458b6aa44a2687cf08b8f9c3abd5933602301df2d7d4fb5610e713c6288be4a2

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAskResolutionQuery$variables = {
  keeper: string;
};
export type KeeperAskResolutionQuery$data = {
  readonly keeperAsks: {
    readonly __typename: "KeeperAsksList";
    readonly asks: ReadonlyArray<{
      readonly askId: string;
      readonly resolution: {
        readonly __typename: "KeeperAskAnswered";
        readonly answeredAt: number;
      } | {
        readonly __typename: "KeeperAskOpen";
        readonly open: boolean;
      } | {
        readonly __typename: "KeeperAskWithdrawn";
        readonly reason: string;
        readonly withdrawnAt: number;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
  } | {
    readonly __typename: "KeeperAsksNotFound";
    readonly detail: string;
  } | {
    readonly __typename: "KeeperAsksUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeeperAskResolutionQuery = {
  response: KeeperAskResolutionQuery$data;
  variables: KeeperAskResolutionQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = [
  {
    "kind": "Literal",
    "name": "includeResolved",
    "value": true
  },
  {
    "kind": "Variable",
    "name": "keeper",
    "variableName": "keeper"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "askId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "resolution",
  "plural": false,
  "selections": [
    (v2/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "open",
          "storageKey": null
        }
      ],
      "type": "KeeperAskOpen",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "answeredAt",
          "storageKey": null
        }
      ],
      "type": "KeeperAskAnswered",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "withdrawnAt",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "reason",
          "storageKey": null
        }
      ],
      "type": "KeeperAskWithdrawn",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v6 = {
  "kind": "InlineFragment",
  "selections": (v5/*:: as any*/),
  "type": "KeeperAsksNotFound",
  "abstractKey": null
},
v7 = {
  "kind": "InlineFragment",
  "selections": (v5/*:: as any*/),
  "type": "KeeperAsksUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperAskResolutionQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keeperAsks",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperAsk",
                "kind": "LinkedField",
                "name": "asks",
                "plural": true,
                "selections": [
                  (v3/*:: as any*/),
                  (v4/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "KeeperAsksList",
            "abstractKey": null
          },
          (v6/*:: as any*/),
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperAskResolutionQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keeperAsks",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperAsk",
                "kind": "LinkedField",
                "name": "asks",
                "plural": true,
                "selections": [
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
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
            "type": "KeeperAsksList",
            "abstractKey": null
          },
          (v6/*:: as any*/),
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "deb4ba86a7ae6d24400b1d7ce0b0afb1",
    "id": "458b6aa44a2687cf08b8f9c3abd5933602301df2d7d4fb5610e713c6288be4a2",
    "metadata": {},
    "name": "KeeperAskResolutionQuery",
    "operationKind": "query",
    "text": "query KeeperAskResolutionQuery(\n  $keeper: String!\n) {\n  keeperAsks(includeResolved: true, keeper: $keeper) {\n    __typename\n    ... on KeeperAsksList {\n      asks {\n        askId\n        resolution {\n          __typename\n          ... on KeeperAskOpen {\n            open\n          }\n          ... on KeeperAskAnswered {\n            answeredAt\n          }\n          ... on KeeperAskWithdrawn {\n            withdrawnAt\n            reason\n          }\n        }\n        id\n      }\n    }\n    ... on KeeperAsksNotFound {\n      detail\n    }\n    ... on KeeperAsksUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6dc940646f69151631df11cd267f02b5";

export default node;
