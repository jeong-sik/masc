/**
 * @generated SignedSource<<e2009729d52ac0ca2c6bf1a25394976b>>
 * @relayHash 38a0a99088aed953b2a3a088664ae50f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7a86e19c868aed1e36a5ff3200eb695edefa15f185b287b39ba3a19ff7631ef8

import { ConcreteRequest } from 'relay-runtime';
export type PulseDataShellQuery$variables = Record<PropertyKey, never>;
export type PulseDataShellQuery$data = {
  readonly dashboardShell: {
    readonly counts: {
      readonly agents: number;
      readonly configuredKeepers: number;
      readonly keepers: number;
      readonly tasks: number;
      readonly tasksDone24h: number;
      readonly totalRuntimes: number;
    };
    readonly generatedAt: string;
    readonly groups: ReadonlyArray<{
      readonly group: string | null | undefined;
      readonly keeperCount: number;
      readonly keepers: ReadonlyArray<string>;
    }>;
    readonly scorecard24h: {
      readonly goalsCompleted24h: number | null | undefined;
      readonly oldestUnansweredRejectionAt: string | null | undefined;
      readonly tasksAwaitingVerification: number;
      readonly tasksDone24h: number;
      readonly tasksInProgress: number;
      readonly turns24h: number | null | undefined;
      readonly unansweredRejections: number;
      readonly verificationsPassed24h: number | null | undefined;
      readonly verificationsRejected24h: number | null | undefined;
    } | null | undefined;
    readonly status: {
      readonly project: string;
      readonly version: string | null | undefined;
    };
  };
};
export type PulseDataShellQuery = {
  response: PulseDataShellQuery$data;
  variables: PulseDataShellQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "tasksDone24h",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keepers",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "DashboardShell",
    "kind": "LinkedField",
    "name": "dashboardShell",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "generatedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardShellStatus",
        "kind": "LinkedField",
        "name": "status",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "project",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "version",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardShellCounts",
        "kind": "LinkedField",
        "name": "counts",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "agents",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tasks",
            "storageKey": null
          },
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "configuredKeepers",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalRuntimes",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardShellScorecard",
        "kind": "LinkedField",
        "name": "scorecard24h",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tasksAwaitingVerification",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tasksInProgress",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unansweredRejections",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "oldestUnansweredRejectionAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turns24h",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "verificationsPassed24h",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "verificationsRejected24h",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "goalsCompleted24h",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardShellGroup",
        "kind": "LinkedField",
        "name": "groups",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "group",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeperCount",
            "storageKey": null
          },
          (v1/*:: as any*/)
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
    "name": "PulseDataShellQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseDataShellQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "id": "7a86e19c868aed1e36a5ff3200eb695edefa15f185b287b39ba3a19ff7631ef8",
    "metadata": {},
    "name": "PulseDataShellQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "c0fb9b2de1015dce17e1bf5afd4e0e49";

export default node;
