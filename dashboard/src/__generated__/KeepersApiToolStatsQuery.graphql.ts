/**
 * @generated SignedSource<<61025ea30d70202cf834a1c11dc3cd02>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type KeepersApiToolStatsQuery$variables = {
  keeper: string;
  windowHours?: number | null | undefined;
};
export type KeepersApiToolStatsQuery$data = {
  readonly keeperToolStats: {
    readonly health: string;
    readonly keeper: string;
    readonly staleReason: string | null | undefined;
    readonly tools: ReadonlyArray<{
      readonly avgDurationMs: number;
      readonly callCount: number;
      readonly failureCount: number;
      readonly name: string;
      readonly p95DurationMs: number;
      readonly successCount: number;
    }>;
    readonly totalEntries: number;
    readonly windowHours: number;
  };
};
export type KeepersApiToolStatsQuery = {
  response: KeepersApiToolStatsQuery$data;
  variables: KeepersApiToolStatsQuery$variables;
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
    "name": "windowHours"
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
        "name": "windowHours",
        "variableName": "windowHours"
      }
    ],
    "concreteType": "KeeperToolStats",
    "kind": "LinkedField",
    "name": "keeperToolStats",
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
        "name": "windowHours",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalEntries",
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
        "kind": "ScalarField",
        "name": "staleReason",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperToolStat",
        "kind": "LinkedField",
        "name": "tools",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "name",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "callCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "successCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "failureCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "avgDurationMs",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "p95DurationMs",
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
    "name": "KeepersApiToolStatsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeepersApiToolStatsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "12c89062ac62cde4dbfb947ce1b637be",
    "id": null,
    "metadata": {},
    "name": "KeepersApiToolStatsQuery",
    "operationKind": "query",
    "text": "query KeepersApiToolStatsQuery(\n  $keeper: String!\n  $windowHours: Int\n) {\n  keeperToolStats(keeper: $keeper, windowHours: $windowHours) {\n    keeper\n    windowHours\n    totalEntries\n    health\n    staleReason\n    tools {\n      name\n      callCount\n      successCount\n      failureCount\n      avgDurationMs\n      p95DurationMs\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "becb172fac9eb33d70a94978dea4ad2e";

export default node;
