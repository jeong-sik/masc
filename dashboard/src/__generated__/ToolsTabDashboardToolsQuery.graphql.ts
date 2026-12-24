/**
 * @generated SignedSource<<e407c758566cd71576550265f2b7fb08>>
 * @relayHash c87f2b6ac6df3daa7fa17a396734e39e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 5adba4a0dbe1209852e3a056e68060b41d4688d69dd32ae4e2a6ab890af87899

import { ConcreteRequest } from 'relay-runtime';
export type DashboardToolBoundary = "INTERNAL_CORE" | "LANE_ADDON_EXPORT" | "PUBLIC_MCP" | "SPAWNED_AGENT_MCP" | "%future added value";
export type ToolsTabDashboardToolsQuery$variables = Record<PropertyKey, never>;
export type ToolsTabDashboardToolsQuery$data = {
  readonly dashboardTools: {
    readonly tools: ReadonlyArray<{
      readonly backendToolName: string;
      readonly boundary: DashboardToolBoundary;
      readonly description: string;
      readonly domain: string;
      readonly family: string | null | undefined;
      readonly name: string;
      readonly usage: {
        readonly callCount: number;
        readonly deferredCount: number;
        readonly durationObservedCount: number;
        readonly failureCount: number;
        readonly p95Ms: number | null | undefined;
      } | null | undefined;
    }>;
  };
};
export type ToolsTabDashboardToolsQuery = {
  response: ToolsTabDashboardToolsQuery$data;
  variables: ToolsTabDashboardToolsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "DashboardTools",
    "kind": "LinkedField",
    "name": "dashboardTools",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardToolInventoryEntry",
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
            "name": "backendToolName",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "description",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "domain",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "family",
            "storageKey": null
          },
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
            "concreteType": "DashboardToolUsageRow",
            "kind": "LinkedField",
            "name": "usage",
            "plural": false,
            "selections": [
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
                "name": "deferredCount",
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
                "name": "durationObservedCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "p95Ms",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ToolsTabDashboardToolsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ToolsTabDashboardToolsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "c87f2b6ac6df3daa7fa17a396734e39e",
    "id": "5adba4a0dbe1209852e3a056e68060b41d4688d69dd32ae4e2a6ab890af87899",
    "metadata": {},
    "name": "ToolsTabDashboardToolsQuery",
    "operationKind": "query",
    "text": "query ToolsTabDashboardToolsQuery {\n  dashboardTools {\n    tools {\n      name\n      backendToolName\n      description\n      domain\n      family\n      boundary\n      usage {\n        callCount\n        deferredCount\n        failureCount\n        durationObservedCount\n        p95Ms\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ce1086c210d7604d0a9bfda911462011";

export default node;
