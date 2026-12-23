/**
 * @generated SignedSource<<bdd1f816686a2f0a0749de083840e14f>>
 * @relayHash fa759aa35e616e8418b015bf8f78f2a9
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID fd244ac1d9b512963f027b01d154a8d24f5817d52775ba61b778121ff5ac6460

import { ConcreteRequest } from 'relay-runtime';
export type DashboardGateApprovalQueuePhase = "BLOCKED" | "HUMAN_REQUIRED" | "JUDGING" | "QUEUED" | "%future added value";
export type DashboardGateQueueQuery$variables = Record<PropertyKey, never>;
export type DashboardGateQueueQuery$data = {
  readonly dashboardGate: {
    readonly approvalQueue: {
      readonly __typename: "DashboardGateApprovalQueueReady";
      readonly items: ReadonlyArray<{
        readonly approvalId: string;
        readonly keeperName: string;
        readonly phase: DashboardGateApprovalQueuePhase;
        readonly pushedToOperator: boolean | null | undefined;
        readonly requestedAt: number;
        readonly sequence: number;
        readonly toolName: string;
        readonly waitingSec: number;
        readonly waitsForPerson: boolean;
      }>;
    } | {
      readonly __typename: "DashboardGateApprovalQueueUnavailable";
      readonly code: string;
      readonly icon: string;
      readonly operatorDetail: string;
      readonly severity: string;
      readonly title: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type DashboardGateQueueQuery = {
  response: DashboardGateQueueQuery$data;
  variables: DashboardGateQueueQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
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
                "concreteType": "DashboardGatePendingApproval",
                "kind": "LinkedField",
                "name": "items",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "approvalId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "keeperName",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "toolName",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sequence",
                    "storageKey": null
                  },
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
                    "name": "waitingSec",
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
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "pushedToOperator",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "DashboardGateApprovalQueueReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "code",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "title",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "operatorDetail",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "severity",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "icon",
                "storageKey": null
              }
            ],
            "type": "DashboardGateApprovalQueueUnavailable",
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
    "name": "DashboardGateQueueQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardGateQueueQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "fa759aa35e616e8418b015bf8f78f2a9",
    "id": "fd244ac1d9b512963f027b01d154a8d24f5817d52775ba61b778121ff5ac6460",
    "metadata": {},
    "name": "DashboardGateQueueQuery",
    "operationKind": "query",
    "text": "query DashboardGateQueueQuery {\n  dashboardGate {\n    approvalQueue {\n      __typename\n      ... on DashboardGateApprovalQueueReady {\n        items {\n          approvalId\n          keeperName\n          toolName\n          sequence\n          requestedAt\n          waitingSec\n          phase\n          waitsForPerson\n          pushedToOperator\n        }\n      }\n      ... on DashboardGateApprovalQueueUnavailable {\n        code\n        title\n        operatorDetail\n        severity\n        icon\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "201fc7919973706f274755645be23409";

export default node;
