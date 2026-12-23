/**
 * @generated SignedSource<<2669dce4b47261f263881102a973aa58>>
 * @relayHash 70a108c3840d5fcb7496a4b5cd35d373
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID cfb40f402316325c73d89a1763d7c878fe209434675f3f92bfea74bde201f4fd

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
      readonly keeperName: string;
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
var v0 = [
  {
    "kind": "Literal",
    "name": "includeResolved",
    "value": true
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
  "name": "returned",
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
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "askedAt",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goalId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "context",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "returnsTo",
  "storageKey": null
},
v10 = {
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
v11 = {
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
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ConnectorQuestionsQuery",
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
              (v2/*:: as any*/),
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
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/)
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
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ConnectorQuestionsQuery",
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
              (v2/*:: as any*/),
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
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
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
          }
        ],
        "storageKey": "keeperAsks(includeResolved:true)"
      }
    ]
  },
  "params": {
    "cacheID": "70a108c3840d5fcb7496a4b5cd35d373",
    "id": "cfb40f402316325c73d89a1763d7c878fe209434675f3f92bfea74bde201f4fd",
    "metadata": {},
    "name": "ConnectorQuestionsQuery",
    "operationKind": "query",
    "text": "query ConnectorQuestionsQuery {\n  keeperAsks(includeResolved: true) {\n    __typename\n    ... on KeeperAsksList {\n      returned\n      asks {\n        askId\n        keeperName\n        askedAt\n        taskId\n        goalId\n        context\n        returnsTo\n        questions {\n          questionId\n          header\n          prompt\n          mode\n          freeText {\n            allowed\n            hint\n          }\n          choices {\n            choiceId\n            label\n            description\n          }\n        }\n        resolution {\n          __typename\n          ... on KeeperAskOpen {\n            open\n          }\n          ... on KeeperAskAnswered {\n            answeredAt\n            answeredQuestionIds\n          }\n          ... on KeeperAskWithdrawn {\n            withdrawnAt\n            reason\n          }\n        }\n        id\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f27833e19d6c4a0379c9bb64a6579fc7";

export default node;
