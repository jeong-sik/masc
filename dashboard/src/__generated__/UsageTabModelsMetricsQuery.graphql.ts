/**
 * @generated SignedSource<<c8890a9026725e638f92f34dc5c0e7b2>>
 * @relayHash d67b9e17e5c72c1d73b6634ca57d3252
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ab03247415c72f82c247aa3af89906fbd9c3af4743c1685159b623eced3f0272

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
        readonly unobservedOutcomeCount: number;
      }>;
      readonly cachedInput: {
        readonly cacheReadTokens: number;
        readonly inputTokens: number;
        readonly sampleCount: number;
      } | null | undefined;
      readonly entryCount: number;
      readonly errorCount: number;
      readonly successCount: number;
      readonly unobservedOutcomeCount: number;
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
  "kind": "ScalarField",
  "name": "unobservedOutcomeCount",
  "storageKey": null
},
v6 = {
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
v7 = [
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
          (v6/*:: as any*/),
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "totalCostUsd",
                "storageKey": null
              },
              (v6/*:: as any*/)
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
    "selections": (v7/*:: as any*/),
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
    "selections": (v7/*:: as any*/)
  },
  "params": {
    "cacheID": "d67b9e17e5c72c1d73b6634ca57d3252",
    "id": "ab03247415c72f82c247aa3af89906fbd9c3af4743c1685159b623eced3f0272",
    "metadata": {},
    "name": "UsageTabModelsMetricsQuery",
    "operationKind": "query",
    "text": "query UsageTabModelsMetricsQuery(\n  $windowMinutes: Int!\n  $bucketMinutes: Int\n) {\n  modelsMetrics(windowMinutes: $windowMinutes, bucketMinutes: $bucketMinutes) {\n    windowMinutes\n    bucketMinutes\n    totalEntries\n    totalErrorEntries\n    models {\n      entryCount\n      successCount\n      errorCount\n      unobservedOutcomeCount\n      cachedInput {\n        inputTokens\n        cacheReadTokens\n        sampleCount\n      }\n      buckets {\n        tsStart\n        entryCount\n        successCount\n        errorCount\n        unobservedOutcomeCount\n        totalCostUsd\n        cachedInput {\n          inputTokens\n          cacheReadTokens\n          sampleCount\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "b3354a326b86c5ccda1fa50275231641";

export default node;
