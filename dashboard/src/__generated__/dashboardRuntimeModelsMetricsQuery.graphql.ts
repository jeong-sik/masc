/**
 * @generated SignedSource<<4b3342f1e029cf2e0254cc00fb1f8d0f>>
 * @relayHash 2dd7b4af0f0bc5de763ac3be7a5a904a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2eda2e7f4d0a4913647e05cfb81dcb2a930e3497fd65301fde13fbe7e7f91a3d

import { ConcreteRequest } from 'relay-runtime';
export type dashboardRuntimeModelsMetricsQuery$variables = {
  bucketMinutes?: number | null | undefined;
  windowMinutes: number;
};
export type dashboardRuntimeModelsMetricsQuery$data = {
  readonly modelsMetrics: {
    readonly bucketMinutes: number;
    readonly models: ReadonlyArray<{
      readonly avgTokPerSec: number | null | undefined;
      readonly buckets: ReadonlyArray<{
        readonly cacheHitRatio: number | null | undefined;
        readonly cachedInput: {
          readonly cacheReadTokens: number;
          readonly inputTokens: number;
          readonly sampleCount: number;
        } | null | undefined;
        readonly entryCount: number;
        readonly errorCount: number;
        readonly errorRate: number;
        readonly p50LatencyMs: number | null | undefined;
        readonly p95LatencyMs: number | null | undefined;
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
      readonly modelId: string;
      readonly p50LatencyMs: number | null | undefined;
      readonly p95LatencyMs: number | null | undefined;
      readonly successCount: number;
      readonly totalCacheCreationTokens: number | null | undefined;
      readonly totalCacheReadTokens: number | null | undefined;
      readonly totalCostUsd: number | null | undefined;
      readonly totalInputTokens: number | null | undefined;
      readonly totalOutputTokens: number | null | undefined;
      readonly totalToolCalls: number;
    }>;
    readonly totalEntries: number;
    readonly totalErrorEntries: number;
    readonly windowMinutes: number;
  };
};
export type dashboardRuntimeModelsMetricsQuery = {
  response: dashboardRuntimeModelsMetricsQuery$data;
  variables: dashboardRuntimeModelsMetricsQuery$variables;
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
  "kind": "ScalarField",
  "name": "p50LatencyMs",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "p95LatencyMs",
  "storageKey": null
},
v7 = {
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
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "totalCostUsd",
  "storageKey": null
},
v9 = [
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "modelId",
            "storageKey": null
          },
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "avgTokPerSec",
            "storageKey": null
          },
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalInputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalOutputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalCacheReadTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalCacheCreationTokens",
            "storageKey": null
          },
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalToolCalls",
            "storageKey": null
          },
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
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "errorRate",
                "storageKey": null
              },
              (v8/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cacheHitRatio",
                "storageKey": null
              },
              (v7/*:: as any*/)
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
    "name": "dashboardRuntimeModelsMetricsQuery",
    "selections": (v9/*:: as any*/),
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
    "name": "dashboardRuntimeModelsMetricsQuery",
    "selections": (v9/*:: as any*/)
  },
  "params": {
    "cacheID": "2dd7b4af0f0bc5de763ac3be7a5a904a",
    "id": "2eda2e7f4d0a4913647e05cfb81dcb2a930e3497fd65301fde13fbe7e7f91a3d",
    "metadata": {},
    "name": "dashboardRuntimeModelsMetricsQuery",
    "operationKind": "query",
    "text": "query dashboardRuntimeModelsMetricsQuery(\n  $windowMinutes: Int!\n  $bucketMinutes: Int\n) {\n  modelsMetrics(windowMinutes: $windowMinutes, bucketMinutes: $bucketMinutes) {\n    windowMinutes\n    bucketMinutes\n    totalEntries\n    totalErrorEntries\n    models {\n      modelId\n      entryCount\n      successCount\n      errorCount\n      avgTokPerSec\n      p50LatencyMs\n      p95LatencyMs\n      totalInputTokens\n      totalOutputTokens\n      totalCacheReadTokens\n      totalCacheCreationTokens\n      cachedInput {\n        inputTokens\n        cacheReadTokens\n        sampleCount\n      }\n      totalCostUsd\n      totalToolCalls\n      buckets {\n        tsStart\n        entryCount\n        successCount\n        errorCount\n        p50LatencyMs\n        p95LatencyMs\n        errorRate\n        totalCostUsd\n        cacheHitRatio\n        cachedInput {\n          inputTokens\n          cacheReadTokens\n          sampleCount\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c4c76eb29c32e2a2b1d63be39fdbc4b0";

export default node;
