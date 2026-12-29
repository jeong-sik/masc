/**
 * @generated SignedSource<<8e640dc5df3338364b592bc369da3f9c>>
 * @relayHash 0d5b492e7aef6f60f6b16a56dc43bd60
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ed655a7c52471f856508cf8ea2f5938df1e544175eeb7b11b78df4f063df822c

import { ConcreteRequest } from 'relay-runtime';
export type DashboardGateApprovalQueuePhase = "BLOCKED" | "HUMAN_REQUIRED" | "JUDGING" | "QUEUED" | "%future added value";
export type DashboardGateDecisionKind = "APPROVE" | "REJECT" | "%future added value";
export type DashboardGateDecisionSource = "ALWAYS_ALLOWED" | "AUTO_JUDGE" | "HUMAN_OPERATOR" | "%future added value";
export type PatchbayTurnApprovalsQuery$variables = Record<PropertyKey, never>;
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
  "name": "approvalId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "turnRef",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "toolName",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "heldTool",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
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
          (v0/*:: as any*/),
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
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "DashboardGateApprovalOrigin",
                    "kind": "LinkedField",
                    "name": "origin",
                    "plural": false,
                    "selections": [
                      (v3/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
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
          (v0/*:: as any*/),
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
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayTurnApprovalsQuery",
    "selections": (v6/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PatchbayTurnApprovalsQuery",
    "selections": (v6/*:: as any*/)
  },
  "params": {
    "cacheID": "0d5b492e7aef6f60f6b16a56dc43bd60",
    "id": "ed655a7c52471f856508cf8ea2f5938df1e544175eeb7b11b78df4f063df822c",
    "metadata": {},
    "name": "PatchbayTurnApprovalsQuery",
    "operationKind": "query",
    "text": "query PatchbayTurnApprovalsQuery {\n  dashboardGate {\n    approvalQueue {\n      __typename\n      ... on DashboardGateApprovalQueueReady {\n        items {\n          approvalId\n          keeperName\n          origin {\n            turnRef\n          }\n          toolName\n          heldTool\n          requestedAt\n          phase\n          waitsForPerson\n        }\n      }\n    }\n    recentResolved {\n      __typename\n      ... on DashboardGateRecentResolvedReady {\n        items {\n          approvalId\n          keeperName\n          turnRef\n          toolName\n          heldTool\n          resolvedAt\n          decisionKind\n          decisionSource\n        }\n        page {\n          windowMinutes\n          truncated\n          scanExhausted\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ddd096bc6d4b2e5a323ec87dcbf8dc74";

export default node;
