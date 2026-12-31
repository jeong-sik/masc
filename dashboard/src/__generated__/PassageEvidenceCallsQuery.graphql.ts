/**
 * @generated SignedSource<<21e2fa9353399591572e9f97850ae64a>>
 * @relayHash 24984631fab782059fea46098bd03efe
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID af62e1ff2591cef3aeb5344a8d4b0e0be0efa3bfa8d7be6ca484971540078b85

import { ConcreteRequest } from 'relay-runtime';
export type KeeperSurfacePostFailureEffect = "EFFECT_OUTCOME_UNKNOWN" | "PROVEN_POST_EFFECT" | "PROVEN_PRE_EFFECT" | "%future added value";
export type KeeperSurfacePostService = "DISCORD" | "SLACK" | "%future added value";
export type KeeperToolCallOutcome = "DEFERRED" | "FAILED" | "MALFORMED" | "SUCCEEDED" | "UNSETTLED" | "%future added value";
export type PassageEvidenceCallsQuery$variables = {
  keeper: string;
  turnRef: string;
};
export type PassageEvidenceCallsQuery$data = {
  readonly keeperTurnToolCalls: {
    readonly clockReversed: boolean;
    readonly window: {
      readonly calls: ReadonlyArray<{
        readonly durationMs: number | null | undefined;
        readonly outcome: KeeperToolCallOutcome;
        readonly surfacePost: {
          readonly __typename: "KeeperSurfacePostFailed";
          readonly effect: KeeperSurfacePostFailureEffect;
        } | {
          readonly __typename: "KeeperSurfacePostSent";
          readonly approvalRef: string | null | undefined;
          readonly hasReceipt: boolean;
          readonly service: KeeperSurfacePostService;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        } | null | undefined;
        readonly tool: string;
        readonly ts: number;
      }>;
      readonly from: number;
      readonly health: string;
      readonly keeper: string;
      readonly truncated: boolean;
      readonly until: number;
    };
  } | null | undefined;
};
export type PassageEvidenceCallsQuery = {
  response: PassageEvidenceCallsQuery$data;
  variables: PassageEvidenceCallsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "turnRef"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "turnRef",
        "variableName": "turnRef"
      }
    ],
    "concreteType": "KeeperTurnToolCalls",
    "kind": "LinkedField",
    "name": "keeperTurnToolCalls",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "clockReversed",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperToolCallWindow",
        "kind": "LinkedField",
        "name": "window",
        "plural": false,
        "selections": [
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
            "name": "from",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "until",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "truncated",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "health",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperToolCall",
            "kind": "LinkedField",
            "name": "calls",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "tool",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "ts",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "outcome",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "durationMs",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "surfacePost",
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
                        "kind": "ScalarField",
                        "name": "service",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "hasReceipt",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "approvalRef",
                        "storageKey": null
                      }
                    ],
                    "type": "KeeperSurfacePostSent",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "effect",
                        "storageKey": null
                      }
                    ],
                    "type": "KeeperSurfacePostFailed",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "PassageEvidenceCallsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PassageEvidenceCallsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "24984631fab782059fea46098bd03efe",
    "id": "af62e1ff2591cef3aeb5344a8d4b0e0be0efa3bfa8d7be6ca484971540078b85",
    "metadata": {},
    "name": "PassageEvidenceCallsQuery",
    "operationKind": "query",
    "text": "query PassageEvidenceCallsQuery(\n  $keeper: String!\n  $turnRef: String!\n) {\n  keeperTurnToolCalls(keeper: $keeper, turnRef: $turnRef) {\n    clockReversed\n    window {\n      keeper\n      from\n      until\n      truncated\n      health\n      calls {\n        tool\n        ts\n        outcome\n        durationMs\n        surfacePost {\n          __typename\n          ... on KeeperSurfacePostSent {\n            service\n            hasReceipt\n            approvalRef\n          }\n          ... on KeeperSurfacePostFailed {\n            effect\n          }\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f55cb53d9263039c2f92716e77b64472";

export default node;
