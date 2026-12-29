/**
 * @generated SignedSource<<d697df51a2dbdea48b1af99ffdf1103e>>
 * @relayHash 819c95a2f87d74bae60e4b2ad936729b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID e4a8608523b26eb00ac1da334b1a6ece86bf988bac4a5bda2445d9417a1f1ba6

import { ConcreteRequest } from 'relay-runtime';
export type PulseDataShellQuery$variables = Record<PropertyKey, never>;
export type PulseDataShellQuery$data = {
  readonly dashboardShell: {
    readonly counts: {
      readonly configuredKeepers: number | null | undefined;
    };
    readonly generatedAt: string;
    readonly groups: ReadonlyArray<{
      readonly group: string | null | undefined;
      readonly keeperCount: number;
      readonly keepers: ReadonlyArray<string>;
    }> | null | undefined;
    readonly scorecard24h: {
      readonly oldestUnansweredRejectionAt: string | null | undefined;
      readonly tasksAwaitingVerification: number | null | undefined;
      readonly tasksDone24h: number | null | undefined;
      readonly tasksInProgress: number | null | undefined;
      readonly turns24h: number | null | undefined;
      readonly turns24hCoverage: {
        readonly asOf: number;
        readonly completeKeepers: number;
        readonly invalidDeclarations: number;
        readonly latestKnownSince: number | null | undefined;
        readonly observedKeepers: number;
        readonly observedTurns: number | null | undefined;
        readonly targetKeepers: number;
        readonly windowStart: number;
      } | null | undefined;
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
            "concreteType": "DashboardShellTurnCoverage",
            "kind": "LinkedField",
            "name": "turns24hCoverage",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "asOf",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "windowStart",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "targetKeepers",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "invalidDeclarations",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "observedKeepers",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "completeKeepers",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "latestKnownSince",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "observedTurns",
                "storageKey": null
              }
            ],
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
    "cacheID": "819c95a2f87d74bae60e4b2ad936729b",
    "id": "e4a8608523b26eb00ac1da334b1a6ece86bf988bac4a5bda2445d9417a1f1ba6",
    "metadata": {},
    "name": "PulseDataShellQuery",
    "operationKind": "query",
    "text": "query PulseDataShellQuery {\n  dashboardShell {\n    generatedAt\n    status {\n      project\n      version\n    }\n    counts {\n      configuredKeepers\n    }\n    scorecard24h {\n      tasksDone24h\n      tasksAwaitingVerification\n      tasksInProgress\n      unansweredRejections\n      oldestUnansweredRejectionAt\n      turns24h\n      turns24hCoverage {\n        asOf\n        windowStart\n        targetKeepers\n        invalidDeclarations\n        observedKeepers\n        completeKeepers\n        latestKnownSince\n        observedTurns\n      }\n      verificationsPassed24h\n      verificationsRejected24h\n    }\n    groups {\n      group\n      keeperCount\n      keepers\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "aaf4d6c24a1f2d5a2c35577cb621d669";

export default node;
