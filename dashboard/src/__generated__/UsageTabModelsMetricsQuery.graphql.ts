/**
 * @generated SignedSource<<2664fffb085b50b4c714448b9dd3b4b3>>
 * @relayHash b0d885c18c2641170a652331f20a0a73
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 009698c8778c5dd4daae67d72deca387270a54c932fe327d3dc133d23dd8c42d

import { ConcreteRequest } from 'relay-runtime';
export type UsageTabModelsMetricsQuery$variables = {
  bucketMinutes?: number | null | undefined;
  windowMinutes: number;
};
export type UsageTabModelsMetricsQuery$data = {
  readonly modelsMetrics: {
    readonly bucketMinutes: number;
    readonly models: ReadonlyArray<{
      readonly buckets: ReadonlyArray<{
        readonly cachedInput: {
          readonly cacheReadTokens: number;
          readonly inputTokens: number;
          readonly sampleCount: number;
        } | null | undefined;
        readonly entryCount: number;
        readonly errorCount: number;
        readonly successCount: number;
        readonly totalCostUsd: number | null | undefined;
        readonly tsStart: number;
      }>;
      readonly cachedInput: {
        readonly cacheReadTokens: number;
        readonly inputTokens: number;
        readonly sampleCount: number;
      } | null | undefined;
      readonly entryCount: number;
      readonly errorCount: number;
      readonly successCount: number;
    }>;
    readonly totalEntries: number;
    readonly totalErrorEntries: number;
    readonly windowMinutes: number;
  };
};
export type UsageTabModelsMetricsQuery = {
  response: UsageTabModelsMetricsQuery$data;
  variables: UsageTabModelsMetricsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "bucketMinutes"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "windowMinutes"
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "entryCount",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "successCount",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "errorCount",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeMetricsCachedInput",
  "kind": "LinkedField",
  "name": "cachedInput",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "inputTokens",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "cacheReadTokens",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "sampleCount",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "bucketMinutes",
        "variableName": "bucketMinutes"
      },
      {
        "kind": "Variable",
        "name": "windowMinutes",
        "variableName": "windowMinutes"
      }
    ],
    "concreteType": "ModelsMetrics",
    "kind": "LinkedField",
    "name": "modelsMetrics",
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
        "name": "bucketMinutes",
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
        "name": "totalErrorEntries",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelsMetricsModel",
        "kind": "LinkedField",
        "name": "models",
        "plural": true,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeMetricsBucket",
            "kind": "LinkedField",
            "name": "buckets",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "tsStart",
                "storageKey": null
              },
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "totalCostUsd",
                "storageKey": null
              },
              (v5/*:: as any*/)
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "UsageTabModelsMetricsQuery",
    "selections": (v6/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "UsageTabModelsMetricsQuery",
    "selections": (v6/*:: as any*/)
  },
  "params": {
    "cacheID": "b0d885c18c2641170a652331f20a0a73",
    "id": "009698c8778c5dd4daae67d72deca387270a54c932fe327d3dc133d23dd8c42d",
    "metadata": {},
    "name": "UsageTabModelsMetricsQuery",
    "operationKind": "query",
    "text": "query UsageTabModelsMetricsQuery(\n  $windowMinutes: Int!\n  $bucketMinutes: Int\n) {\n  modelsMetrics(windowMinutes: $windowMinutes, bucketMinutes: $bucketMinutes) {\n    windowMinutes\n    bucketMinutes\n    totalEntries\n    totalErrorEntries\n    models {\n      entryCount\n      successCount\n      errorCount\n      cachedInput {\n        inputTokens\n        cacheReadTokens\n        sampleCount\n      }\n      buckets {\n        tsStart\n        entryCount\n        successCount\n        errorCount\n        totalCostUsd\n        cachedInput {\n          inputTokens\n          cacheReadTokens\n          sampleCount\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "b21cc97bdb59b16c1f1acfe7e5961b5f";

export default node;
