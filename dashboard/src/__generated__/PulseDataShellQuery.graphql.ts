/**
 * @generated SignedSource<<c038a3c6554437b067693370778a6150>>
 * @relayHash 006de08f2d6014781ffcbea4d7930a04
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1ce2d89b3f8fe9ff131c26a40ef0a58e4ee43b09ae0d16f415e1ff6263d0700e

import { ConcreteRequest } from 'relay-runtime';
export type PulseDataShellQuery$variables = Record<PropertyKey, never>;
export type PulseDataShellQuery$data = {
  readonly dashboardShell: {
    readonly counts: {
      readonly configuredKeepers: number;
    };
    readonly generatedAt: string;
    readonly groups: ReadonlyArray<{
      readonly group: string | null | undefined;
      readonly keeperCount: number;
      readonly keepers: ReadonlyArray<string>;
    }>;
    readonly scorecard24h: {
      readonly oldestUnansweredRejectionAt: string | null | undefined;
      readonly tasksAwaitingVerification: number | null | undefined;
      readonly tasksDone24h: number | null | undefined;
      readonly tasksInProgress: number | null | undefined;
      readonly turns24h: number | null | undefined;
      readonly unansweredRejections: number | null | undefined;
      readonly verificationsPassed24h: number | null | undefined;
      readonly verificationsRejected24h: number | null | undefined;
    };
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
var v0 = [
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
            "name": "configuredKeepers",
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tasksDone24h",
            "storageKey": null
          },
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keepers",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PulseDataShellQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseDataShellQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "006de08f2d6014781ffcbea4d7930a04",
    "id": "1ce2d89b3f8fe9ff131c26a40ef0a58e4ee43b09ae0d16f415e1ff6263d0700e",
    "metadata": {},
    "name": "PulseDataShellQuery",
    "operationKind": "query",
    "text": "query PulseDataShellQuery {\n  dashboardShell {\n    generatedAt\n    status {\n      project\n      version\n    }\n    counts {\n      configuredKeepers\n    }\n    scorecard24h {\n      tasksDone24h\n      tasksAwaitingVerification\n      tasksInProgress\n      unansweredRejections\n      oldestUnansweredRejectionAt\n      turns24h\n      verificationsPassed24h\n      verificationsRejected24h\n    }\n    groups {\n      group\n      keeperCount\n      keepers\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "3818139d220fb28d18e604f4431a30f0";

export default node;
