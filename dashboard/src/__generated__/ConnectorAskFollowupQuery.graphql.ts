/**
 * @generated SignedSource<<00f18c72ca2be3fc51c9956cf8c77e0b>>
 * @relayHash c328b9c291ed77c53f61fc1b3dd66dd4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 49cc81827d5c2a431c333fd8641e9feee5ea75540d48f0400ad11bb7176e6eab

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAskTurnState = "CANCELLED" | "FINISHED" | "NOT_STARTED" | "STARTED" | "TAKEN_WITHOUT_TURN" | "%future added value";
export type ScheduleTurnDisposition = "CANCELLED" | "CHECKPOINTED" | "COMPLETED" | "FAILED" | "INPUT_REQUIRED" | "RESTED" | "SKIPPED" | "%future added value";
export type ConnectorAskFollowupQuery$variables = {
  id: string;
};
export type ConnectorAskFollowupQuery$data = {
  readonly node: {
    readonly resolution?: {
      readonly toolResults?: {
        readonly failed: number;
        readonly latest: {
          readonly at: number;
          readonly tool: string;
        } | null | undefined;
        readonly succeeded: number;
        readonly unconfirmed: number;
      } | null | undefined;
      readonly turn?: {
        readonly at: number | null | undefined;
        readonly disposition: ScheduleTurnDisposition | null | undefined;
        readonly state: KeeperAskTurnState;
      } | null | undefined;
    };
  } | null | undefined;
};
export type ConnectorAskFollowupQuery = {
  response: ConnectorAskFollowupQuery$data;
  variables: ConnectorAskFollowupQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "id"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "id"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "at",
  "storageKey": null
},
v3 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperAskTurn",
      "kind": "LinkedField",
      "name": "turn",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "state",
          "storageKey": null
        },
        (v2/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "disposition",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperAskToolResults",
      "kind": "LinkedField",
      "name": "toolResults",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "succeeded",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "failed",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unconfirmed",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperAskToolCall",
          "kind": "LinkedField",
          "name": "latest",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "tool",
              "storageKey": null
            },
            (v2/*:: as any*/)
          ],
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "KeeperAskAnswered",
  "abstractKey": null
},
v4 = {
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
    "name": "ConnectorAskFollowupQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "resolution",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "KeeperAsk",
            "abstractKey": null
          }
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
    "name": "ConnectorAskFollowupQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          (v4/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "resolution",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  (v3/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "KeeperAsk",
            "abstractKey": null
          },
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
    ]
  },
  "params": {
    "cacheID": "c328b9c291ed77c53f61fc1b3dd66dd4",
    "id": "49cc81827d5c2a431c333fd8641e9feee5ea75540d48f0400ad11bb7176e6eab",
    "metadata": {},
    "name": "ConnectorAskFollowupQuery",
    "operationKind": "query",
    "text": "query ConnectorAskFollowupQuery(\n  $id: ID!\n) {\n  node(id: $id) {\n    __typename\n    ... on KeeperAsk {\n      resolution {\n        __typename\n        ... on KeeperAskAnswered {\n          turn {\n            state\n            at\n            disposition\n          }\n          toolResults {\n            succeeded\n            failed\n            unconfirmed\n            latest {\n              tool\n              at\n            }\n          }\n        }\n      }\n    }\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "cf6cefccea878b7148fcf3bed395946a";

export default node;
