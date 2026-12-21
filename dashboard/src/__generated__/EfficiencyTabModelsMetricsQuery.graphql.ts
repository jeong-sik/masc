/**
 * @generated SignedSource<<3e123a7e1602cd86cf364b7baf695473>>
 * @relayHash 75766caf21056156851439d97eac7f75
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b52aa3b27985e885f947ccb0772fce58a258e2880379fb28ce05d74576872916

import { ConcreteRequest } from 'relay-runtime';
export type EfficiencyTabModelsMetricsQuery$variables = {
  bucketMinutes?: number | null | undefined;
  windowMinutes: number;
};
export type EfficiencyTabModelsMetricsQuery$data = {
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
        readonly inputTokens: number | null | undefined;
        readonly outputTokens: number | null | undefined;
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
export type EfficiencyTabModelsMetricsQuery = {
  response: EfficiencyTabModelsMetricsQuery$data;
  variables: EfficiencyTabModelsMetricsQuery$variables;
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
  "kind": "ScalarField",
  "name": "inputTokens",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeMetricsCachedInput",
  "kind": "LinkedField",
  "name": "cachedInput",
  "plural": false,
  "selections": [
    (v7/*:: as any*/),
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
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "totalCostUsd",
  "storageKey": null
},
v10 = [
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
          (v8/*:: as any*/),
          (v9/*:: as any*/),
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
              (v9/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cacheHitRatio",
                "storageKey": null
              },
              (v8/*:: as any*/),
              (v7/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "outputTokens",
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "EfficiencyTabModelsMetricsQuery",
    "selections": (v10/*:: as any*/),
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
    "name": "EfficiencyTabModelsMetricsQuery",
    "selections": (v10/*:: as any*/)
  },
  "params": {
    "id": "b52aa3b27985e885f947ccb0772fce58a258e2880379fb28ce05d74576872916",
    "metadata": {},
    "name": "EfficiencyTabModelsMetricsQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "a4625a633f3045369a3e1039f39448af";

export default node;
