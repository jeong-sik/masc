/**
 * @generated SignedSource<<cb7e6ff43036b534a21ebbf88be28652>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type DashboardToolBoundary = "INTERNAL_CORE" | "LANE_ADDON_EXPORT" | "PUBLIC_MCP" | "SPAWNED_AGENT_MCP" | "%future added value";
export type ToolsTabDashboardToolsQuery$variables = Record<PropertyKey, never>;
export type ToolsTabDashboardToolsQuery$data = {
  readonly dashboardTools: {
    readonly __typename: "DashboardToolsReady";
    readonly tools: ReadonlyArray<{
      readonly boundary: DashboardToolBoundary;
      readonly description: string;
      readonly domain: string | null | undefined;
      readonly family: string | null | undefined;
      readonly name: string;
    }>;
    readonly usageByTool: ReadonlyArray<{
      readonly callCount: number;
      readonly deferredCount: number;
      readonly failureCount: number;
      readonly name: string;
      readonly p95Ms: number | null | undefined;
      readonly publicNames: ReadonlyArray<string>;
    }>;
  } | {
    readonly __typename: "DashboardToolsWarming";
    readonly staleReason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type ToolsTabDashboardToolsQuery = {
  response: ToolsTabDashboardToolsQuery$data;
  variables: ToolsTabDashboardToolsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "dashboardTools",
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
            "concreteType": "DashboardToolInventoryEntry",
            "kind": "LinkedField",
            "name": "tools",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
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
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "DashboardToolUsageRow",
            "kind": "LinkedField",
            "name": "usageByTool",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "publicNames",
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
                "name": "p95Ms",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "DashboardToolsReady",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "staleReason",
            "storageKey": null
          }
        ],
        "type": "DashboardToolsWarming",
        "abstractKey": null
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
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ToolsTabDashboardToolsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "35da180f94306ae16a4ec5d3123f109b",
    "id": null,
    "metadata": {},
    "name": "ToolsTabDashboardToolsQuery",
    "operationKind": "query",
    "text": "query ToolsTabDashboardToolsQuery {\n  dashboardTools {\n    __typename\n    ... on DashboardToolsReady {\n      tools {\n        name\n        description\n        domain\n        family\n        boundary\n      }\n      usageByTool {\n        name\n        publicNames\n        callCount\n        deferredCount\n        failureCount\n        p95Ms\n      }\n    }\n    ... on DashboardToolsWarming {\n      staleReason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "79b4f42842617e3175a4881bd9cf90d1";

export default node;
