/**
 * @generated SignedSource<<25fde53bbcde6698214128883da3a841>>
 * @relayHash 2dd58a9bb7bfb028ccfaa09979e7f996
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID cc63b71b3c6e7933d8522115433f355766cbb5e4f6a3556a391d5b8f4816822b

import { ConcreteRequest } from 'relay-runtime';
export type DashboardToolBoundary = "INTERNAL_CORE" | "LANE_ADDON_EXPORT" | "PUBLIC_MCP" | "SPAWNED_AGENT_MCP" | "%future added value";
export type ToolsTabDashboardToolsQuery$variables = Record<PropertyKey, never>;
export type ToolsTabDashboardToolsQuery$data = {
  readonly dashboardTools: {
    readonly __typename: "DashboardToolsReady";
    readonly tools: ReadonlyArray<{
      readonly backendToolName: string;
      readonly boundary: DashboardToolBoundary;
      readonly description: string;
      readonly domain: string | null | undefined;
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
var v0 = [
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
    "cacheID": "2dd58a9bb7bfb028ccfaa09979e7f996",
    "id": "cc63b71b3c6e7933d8522115433f355766cbb5e4f6a3556a391d5b8f4816822b",
    "metadata": {},
    "name": "ToolsTabDashboardToolsQuery",
    "operationKind": "query",
    "text": "query ToolsTabDashboardToolsQuery {\n  dashboardTools {\n    __typename\n    ... on DashboardToolsReady {\n      tools {\n        name\n        backendToolName\n        description\n        domain\n        family\n        boundary\n        usage {\n          callCount\n          deferredCount\n          failureCount\n          durationObservedCount\n          p95Ms\n        }\n      }\n    }\n    ... on DashboardToolsWarming {\n      staleReason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "386e9358f5e5a3303d9bb40747dd2d4c";

export default node;
