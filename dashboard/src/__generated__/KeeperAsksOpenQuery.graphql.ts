/**
 * @generated SignedSource<<d01b8484b7085e94d48bd00ed9238ca3>>
 * @relayHash ed8d18f01cb18d9c3909e0541d058529
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7cf944bb5c7aca1f9ff27ac0566aa69bbf6a741d8d00d2d0911aab1cd44f4c8e

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAskMode = "MULTI" | "SINGLE" | "%future added value";
export type KeeperAskReturnsTo = "DISCORD_CONVERSATION" | "ELSEWHERE" | "KEEPER" | "SLACK_CONVERSATION" | "SLACK_DIRECT_MESSAGE" | "%future added value";
export type KeeperAsksOpenQuery$variables = Record<PropertyKey, never>;
export type KeeperAsksOpenQuery$data = {
  readonly keeperAsks: {
    readonly __typename: "KeeperAsksList";
    readonly asks: ReadonlyArray<{
      readonly askId: string;
      readonly askedAt: number;
      readonly context: string | null | undefined;
      readonly keeperName: string;
      readonly pushedToOperator: boolean | null | undefined;
      readonly questions: ReadonlyArray<{
        readonly choices: ReadonlyArray<{
          readonly choiceId: string;
          readonly description: string | null | undefined;
          readonly label: string;
        }>;
        readonly freeText: {
          readonly hint: string | null | undefined;
        };
        readonly header: string;
        readonly mode: KeeperAskMode;
        readonly prompt: string;
        readonly questionId: string;
      }>;
      readonly resolution: {
        readonly __typename: "KeeperAskAnswered";
        readonly answeredAt: number;
      } | {
        readonly __typename: "KeeperAskOpen";
        readonly open: boolean;
      } | {
        readonly __typename: "KeeperAskWithdrawn";
        readonly withdrawnAt: number;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly returnsTo: KeeperAskReturnsTo;
      readonly viewerCanAnswer: boolean;
    }>;
  } | {
    readonly __typename: "KeeperAsksNotFound";
    readonly detail: string;
    readonly keeperName: string;
  } | {
    readonly __typename: "KeeperAsksUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeeperAsksOpenQuery = {
  response: KeeperAsksOpenQuery$data;
  variables: KeeperAsksOpenQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "kind": "Literal",
    "name": "includeResolved",
    "value": false
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "askId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "askedAt",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pushedToOperator",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "viewerCanAnswer",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "context",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "returnsTo",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "KeeperAskQuestion",
  "kind": "LinkedField",
  "name": "questions",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "questionId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "header",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "prompt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "mode",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperAskFreeText",
      "kind": "LinkedField",
      "name": "freeText",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hint",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperAskChoice",
      "kind": "LinkedField",
      "name": "choices",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "choiceId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "label",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "description",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "resolution",
  "plural": false,
  "selections": [
    (v1/*:: as any*/),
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
        }
      ],
      "type": "KeeperAskWithdrawn",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v12 = {
  "kind": "InlineFragment",
  "selections": [
    (v3/*:: as any*/),
    (v11/*:: as any*/)
  ],
  "type": "KeeperAsksNotFound",
  "abstractKey": null
},
v13 = {
  "kind": "InlineFragment",
  "selections": [
    (v11/*:: as any*/)
  ],
  "type": "KeeperAsksUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperAsksOpenQuery",
    "selections": [
      {
        "alias": null,
        "args": (v0/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keeperAsks",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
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
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "KeeperAsksList",
            "abstractKey": null
          },
          (v12/*:: as any*/),
          (v13/*:: as any*/)
        ],
        "storageKey": "keeperAsks(includeResolved:false)"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperAsksOpenQuery",
    "selections": [
      {
        "alias": null,
        "args": (v0/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keeperAsks",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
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
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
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
          (v12/*:: as any*/),
          (v13/*:: as any*/)
        ],
        "storageKey": "keeperAsks(includeResolved:false)"
      }
    ]
  },
  "params": {
    "cacheID": "ed8d18f01cb18d9c3909e0541d058529",
    "id": "7cf944bb5c7aca1f9ff27ac0566aa69bbf6a741d8d00d2d0911aab1cd44f4c8e",
    "metadata": {},
    "name": "KeeperAsksOpenQuery",
    "operationKind": "query",
    "text": "query KeeperAsksOpenQuery {\n  keeperAsks(includeResolved: false) {\n    __typename\n    ... on KeeperAsksList {\n      asks {\n        askId\n        keeperName\n        askedAt\n        pushedToOperator\n        viewerCanAnswer\n        context\n        returnsTo\n        questions {\n          questionId\n          header\n          prompt\n          mode\n          freeText {\n            hint\n          }\n          choices {\n            choiceId\n            label\n            description\n          }\n        }\n        resolution {\n          __typename\n          ... on KeeperAskOpen {\n            open\n          }\n          ... on KeeperAskAnswered {\n            answeredAt\n          }\n          ... on KeeperAskWithdrawn {\n            withdrawnAt\n          }\n        }\n        id\n      }\n    }\n    ... on KeeperAsksNotFound {\n      keeperName\n      detail\n    }\n    ... on KeeperAsksUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9c05e10d544438b0d1d282c38a4cd8a4";

export default node;
