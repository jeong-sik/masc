/**
 * @generated SignedSource<<50484f81df08b2b699df89cf3ff6bed9>>
 * @relayHash 043678bf85dbc3d3a9a481a3d62a11bc
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 18151d3f1c08b5a515bf15568a04316df019efec5e0afa2885f556784b9139c6

import { ConcreteRequest } from 'relay-runtime';
export type DashboardGateApprovalQueuePhase = "BLOCKED" | "HUMAN_REQUIRED" | "JUDGING" | "QUEUED" | "%future added value";
export type DashboardGateDecisionKind = "APPROVE" | "REJECT" | "%future added value";
export type DashboardGateDecisionSource = "ALWAYS_ALLOWED" | "AUTO_JUDGE" | "HUMAN_OPERATOR" | "%future added value";
export type KeeperTurnOutcome = "CANCELLED" | "CLOSE_MISSING" | "COMPLETED" | "ERRORED" | "PROCESS_EXITED" | "ROLLED_OVER" | "SAVE_FAILED" | "STALE_SAVE" | "%future added value";
export type PatchbayCableTurnBoundary = "LOG_START" | "READ_ERROR" | "WINDOW_LIMIT" | "%future added value";
export type DashboardGateTurnInput = {
  keeperName: string;
  turnRef: string;
};
export type PatchbayTurnApprovalsQuery$variables = {
  turn: DashboardGateTurnInput;
};
export type PatchbayTurnApprovalsQuery$data = {
  readonly dashboardGate: {
    readonly approvalQueue: {
      readonly __typename: "DashboardGateApprovalQueueReady";
      readonly items: ReadonlyArray<{
        readonly approvalId: string;
        readonly heldTool: string | null | undefined;
        readonly keeperName: string;
        readonly origin: {
          readonly turnRef: string | null | undefined;
        };
        readonly phase: DashboardGateApprovalQueuePhase;
        readonly requestedAt: number;
        readonly toolName: string;
        readonly waitsForPerson: boolean;
      }>;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly recentResolved: {
      readonly __typename: "DashboardGateRecentResolvedReady";
      readonly items: ReadonlyArray<{
        readonly approvalId: string;
        readonly continuationHistory: {
          readonly attempts: ReadonlyArray<{
            readonly callsUntil: number;
            readonly closedAt: number;
            readonly openedAt: number;
            readonly outcome: KeeperTurnOutcome;
            readonly turnRef: string;
          }>;
          readonly boundary: PatchbayCableTurnBoundary;
          readonly runningRef: string | null | undefined;
          readonly runningSince: number | null | undefined;
        } | null | undefined;
        readonly decisionKind: DashboardGateDecisionKind;
        readonly decisionSource: DashboardGateDecisionSource;
        readonly heldTool: string | null | undefined;
        readonly keeperName: string;
        readonly resolvedAt: number;
        readonly toolName: string;
        readonly turnRef: string | null | undefined;
      }>;
      readonly page: {
        readonly scanExhausted: boolean;
        readonly truncated: boolean;
        readonly windowMinutes: number;
      };
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type PatchbayTurnApprovalsQuery = {
  response: PatchbayTurnApprovalsQuery$data;
  variables: PatchbayTurnApprovalsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "turn"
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
  "name": "approvalId",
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
  "name": "turnRef",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "toolName",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "heldTool",
  "storageKey": null
},
v7 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "forTurn",
        "variableName": "turn"
      }
    ],
    "concreteType": "DashboardGate",
    "kind": "LinkedField",
    "name": "dashboardGate",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "approvalQueue",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "DashboardGatePendingApproval",
                "kind": "LinkedField",
                "name": "items",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "DashboardGateApprovalOrigin",
                    "kind": "LinkedField",
                    "name": "origin",
                    "plural": false,
                    "selections": [
                      (v4/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "requestedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "phase",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "waitsForPerson",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "DashboardGateApprovalQueueReady",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "recentResolved",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "DashboardGateResolvedApproval",
                "kind": "LinkedField",
                "name": "items",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "resolvedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "decisionKind",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "decisionSource",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PatchbayCableTurnHistory",
                    "kind": "LinkedField",
                    "name": "continuationHistory",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "boundary",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "runningSince",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "runningRef",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "PatchbayCableTurnAttempt",
                        "kind": "LinkedField",
                        "name": "attempts",
                        "plural": true,
                        "selections": [
                          (v4/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "openedAt",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "closedAt",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "callsUntil",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "outcome",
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
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "DashboardGateResolvedPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "windowMinutes",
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
                    "name": "scanExhausted",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "DashboardGateRecentResolvedReady",
            "abstractKey": null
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
    "name": "PatchbayTurnApprovalsQuery",
    "selections": (v7/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayTurnApprovalsQuery",
    "selections": (v7/*:: as any*/)
  },
  "params": {
    "cacheID": "043678bf85dbc3d3a9a481a3d62a11bc",
    "id": "18151d3f1c08b5a515bf15568a04316df019efec5e0afa2885f556784b9139c6",
    "metadata": {},
    "name": "PatchbayTurnApprovalsQuery",
    "operationKind": "query",
    "text": "query PatchbayTurnApprovalsQuery(\n  $turn: DashboardGateTurnInput!\n) {\n  dashboardGate(forTurn: $turn) {\n    approvalQueue {\n      __typename\n      ... on DashboardGateApprovalQueueReady {\n        items {\n          approvalId\n          keeperName\n          origin {\n            turnRef\n          }\n          toolName\n          heldTool\n          requestedAt\n          phase\n          waitsForPerson\n        }\n      }\n    }\n    recentResolved {\n      __typename\n      ... on DashboardGateRecentResolvedReady {\n        items {\n          approvalId\n          keeperName\n          turnRef\n          toolName\n          heldTool\n          resolvedAt\n          decisionKind\n          decisionSource\n          continuationHistory {\n            boundary\n            runningSince\n            runningRef\n            attempts {\n              turnRef\n              openedAt\n              closedAt\n              callsUntil\n              outcome\n            }\n          }\n        }\n        page {\n          windowMinutes\n          truncated\n          scanExhausted\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "a64c163699a66438f2441c9dc5ff3e3b";

export default node;
