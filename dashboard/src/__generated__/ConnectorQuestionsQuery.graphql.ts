/**
 * @generated SignedSource<<50c32c8d5c194497d4fa3d3413500f61>>
 * @relayHash 4be0ddabbe714319b335a4d27b8a78aa
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 3b38fe2b4ef33b39da5b72a35eff0f7a95418ab8d6774b26d210ee054a5b4cf2

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAskMode = "MULTI" | "SINGLE" | "%future added value";
export type KeeperAskReturnsTo = "DISCORD_CONVERSATION" | "ELSEWHERE" | "KEEPER" | "SLACK_CONVERSATION" | "SLACK_DIRECT_MESSAGE" | "%future added value";
export type ConnectorQuestionsQuery$variables = Record<PropertyKey, never>;
export type ConnectorQuestionsQuery$data = {
  readonly keeperAsks: {
    readonly __typename: "KeeperAsksList";
    readonly asks: ReadonlyArray<{
      readonly askId: string;
      readonly askedAt: number;
      readonly context: string | null | undefined;
      readonly goalId: string | null | undefined;
      readonly keeper: string;
      readonly questions: ReadonlyArray<{
        readonly choices: ReadonlyArray<{
          readonly choiceId: string;
          readonly description: string | null | undefined;
          readonly label: string;
        }>;
        readonly freeText: {
          readonly allowed: boolean;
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
        readonly answeredQuestionIds: ReadonlyArray<string>;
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
      readonly returnsTo: KeeperAskReturnsTo;
      readonly taskId: string | null | undefined;
    }>;
    readonly returned: number;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type ConnectorQuestionsQuery = {
  response: ConnectorQuestionsQuery$data;
  variables: ConnectorQuestionsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "includeResolved",
        "value": true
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
            "kind": "ScalarField",
            "name": "returned",
            "storageKey": null
          },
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
                "name": "taskId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "goalId",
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
                        "name": "allowed",
                        "storageKey": null
                      },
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
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "answeredQuestionIds",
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
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperAsksList",
        "abstractKey": null
      }
    ],
    "storageKey": "keeperAsks(includeResolved:true)"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ConnectorQuestionsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ConnectorQuestionsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "4be0ddabbe714319b335a4d27b8a78aa",
    "id": "3b38fe2b4ef33b39da5b72a35eff0f7a95418ab8d6774b26d210ee054a5b4cf2",
    "metadata": {},
    "name": "ConnectorQuestionsQuery",
    "operationKind": "query",
    "text": "query ConnectorQuestionsQuery {\n  keeperAsks(includeResolved: true) {\n    __typename\n    ... on KeeperAsksList {\n      returned\n      asks {\n        askId\n        keeper\n        askedAt\n        taskId\n        goalId\n        context\n        returnsTo\n        questions {\n          questionId\n          header\n          prompt\n          mode\n          freeText {\n            allowed\n            hint\n          }\n          choices {\n            choiceId\n            label\n            description\n          }\n        }\n        resolution {\n          __typename\n          ... on KeeperAskOpen {\n            open\n          }\n          ... on KeeperAskAnswered {\n            answeredAt\n            answeredQuestionIds\n          }\n          ... on KeeperAskWithdrawn {\n            withdrawnAt\n            reason\n          }\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "2f0ea132f321816e2ba37863e0f15135";

export default node;
