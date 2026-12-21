/**
 * @generated SignedSource<<91f8a9ebc4dad05f2e3313ec4d919a75>>
 * @relayHash c5bbe0bce24460bbfe7c5550726ee051
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 371db445d33f0bd4dbd2cc9f6dde1132881e56f88a20fb996bdc1cb808fdbc52

import { ConcreteRequest } from 'relay-runtime';
export type RuntimeMetricsUnavailableCause = "DIRECTORY_UNAVAILABLE" | "FILES_UNREADABLE" | "ROWS_INVALID" | "%future added value";
export type PulseDataRuntimeMetricsQuery$variables = Record<PropertyKey, never>;
export type PulseDataRuntimeMetricsQuery$data = {
  readonly runtimeMetrics: {
    readonly __typename: "RuntimeMetricsReady";
    readonly attributedEntries: number;
    readonly attributedReadings: number;
    readonly bucketMinutes: number;
    readonly observedAt: number;
    readonly runtimes: ReadonlyArray<{
      readonly buckets: ReadonlyArray<{
        readonly cacheReadTokens: number | null | undefined;
        readonly cachedInput: {
          readonly cacheReadTokens: number;
          readonly inputTokens: number;
          readonly sampleCount: number;
        } | null | undefined;
        readonly entryCount: number;
        readonly errorCount: number;
        readonly inputTokens: number | null | undefined;
        readonly outputTokens: number | null | undefined;
        readonly tsStart: number;
      }>;
      readonly cachedInput: {
        readonly cacheReadTokens: number;
        readonly inputTokens: number;
        readonly sampleCount: number;
      } | null | undefined;
      readonly entryCount: number;
      readonly errorCount: number;
      readonly p50LatencyMs: number | null | undefined;
      readonly p95LatencyMs: number | null | undefined;
      readonly readingCount: number;
      readonly runtimeId: string;
      readonly totalCostUsd: number | null | undefined;
      readonly totalInputTokens: number | null | undefined;
      readonly totalOutputTokens: number | null | undefined;
    }>;
    readonly unattributedEntries: number;
    readonly windowMinutes: number;
  } | {
    readonly __typename: "RuntimeMetricsUnavailable";
    readonly cause: RuntimeMetricsUnavailableCause;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PulseDataRuntimeMetricsQuery = {
  response: PulseDataRuntimeMetricsQuery$data;
  variables: PulseDataRuntimeMetricsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "entryCount",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "errorCount",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "inputTokens",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cacheReadTokens",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeMetricsCachedInput",
  "kind": "LinkedField",
  "name": "cachedInput",
  "plural": false,
  "selections": [
    (v2/*:: as any*/),
    (v3/*:: as any*/),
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
v5 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "runtimeMetrics",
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
            "kind": "ScalarField",
            "name": "observedAt",
            "storageKey": null
          },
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
            "name": "attributedEntries",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "attributedReadings",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unattributedEntries",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeMetricsRuntime",
            "kind": "LinkedField",
            "name": "runtimes",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "runtimeId",
                "storageKey": null
              },
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "readingCount",
                "storageKey": null
              },
              (v1/*:: as any*/),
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
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "totalCostUsd",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "p50LatencyMs",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "p95LatencyMs",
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
                  (v0/*:: as any*/),
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "outputTokens",
                    "storageKey": null
                  },
                  (v3/*:: as any*/),
                  (v4/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "RuntimeMetricsReady",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cause",
            "storageKey": null
          }
        ],
        "type": "RuntimeMetricsUnavailable",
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
    "name": "PulseDataRuntimeMetricsQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseDataRuntimeMetricsQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "c5bbe0bce24460bbfe7c5550726ee051",
    "id": "371db445d33f0bd4dbd2cc9f6dde1132881e56f88a20fb996bdc1cb808fdbc52",
    "metadata": {},
    "name": "PulseDataRuntimeMetricsQuery",
    "operationKind": "query",
    "text": "query PulseDataRuntimeMetricsQuery {\n  runtimeMetrics {\n    __typename\n    ... on RuntimeMetricsReady {\n      observedAt\n      windowMinutes\n      bucketMinutes\n      attributedEntries\n      attributedReadings\n      unattributedEntries\n      runtimes {\n        runtimeId\n        entryCount\n        readingCount\n        errorCount\n        totalInputTokens\n        totalOutputTokens\n        cachedInput {\n          inputTokens\n          cacheReadTokens\n          sampleCount\n        }\n        totalCostUsd\n        p50LatencyMs\n        p95LatencyMs\n        buckets {\n          tsStart\n          entryCount\n          errorCount\n          inputTokens\n          outputTokens\n          cacheReadTokens\n          cachedInput {\n            inputTokens\n            cacheReadTokens\n            sampleCount\n          }\n        }\n      }\n    }\n    ... on RuntimeMetricsUnavailable {\n      cause\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d44a1398b6153c8ec80cad5af22c20a8";

export default node;
