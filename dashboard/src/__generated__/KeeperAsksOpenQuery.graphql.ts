/**
 * @generated SignedSource<<6d4eede4fe07030d99f8a1df14b12c76>>
 * @relayHash ac151155b14ef21c9944d21afd4edc3d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 42cba2294e8fe0aebe2c5c0bee8349fff51a57efd8acfd99bd589e6967a8a91c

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
      readonly keeper: string;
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
  "name": "detail",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "includeResolved",
        "value": false
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "keeperAsks",
    "plural": false,
    "selections": [
      (v0/*:: as any*/),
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "askId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "keeper",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "askedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "pushedToOperator",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "context",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "returnsTo",
                "storageKey": null
              },
              {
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
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "resolution",
                "plural": false,
                "selections": [
                  (v0/*:: as any*/),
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
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperAsksList",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeperName",
            "storageKey": null
          },
          (v1/*:: as any*/)
        ],
        "type": "KeeperAsksNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "KeeperAsksUnavailable",
        "abstractKey": null
      }
    ],
    "storageKey": "keeperAsks(includeResolved:false)"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperAsksOpenQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperAsksOpenQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "ac151155b14ef21c9944d21afd4edc3d",
    "id": "42cba2294e8fe0aebe2c5c0bee8349fff51a57efd8acfd99bd589e6967a8a91c",
    "metadata": {},
    "name": "KeeperAsksOpenQuery",
    "operationKind": "query",
    "text": "query KeeperAsksOpenQuery {\n  keeperAsks(includeResolved: false) {\n    __typename\n    ... on KeeperAsksList {\n      asks {\n        askId\n        keeper\n        askedAt\n        pushedToOperator\n        context\n        returnsTo\n        questions {\n          questionId\n          header\n          prompt\n          mode\n          freeText {\n            hint\n          }\n          choices {\n            choiceId\n            label\n            description\n          }\n        }\n        resolution {\n          __typename\n          ... on KeeperAskOpen {\n            open\n          }\n          ... on KeeperAskAnswered {\n            answeredAt\n          }\n          ... on KeeperAskWithdrawn {\n            withdrawnAt\n          }\n        }\n      }\n    }\n    ... on KeeperAsksNotFound {\n      keeperName\n      detail\n    }\n    ... on KeeperAsksUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "df095dd19630e90077b57b84a74bd4e6";

export default node;
