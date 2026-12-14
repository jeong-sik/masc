/**
 * @generated SignedSource<<c640d2e6775f782c07d2a569fce7af3a>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type ToolSeriesWidth = "DAY" | "HOUR" | "%future added value";
export type EfficiencyTabToolSeriesQuery$variables = {
  bucket: ToolSeriesWidth;
  sinceHours?: number | null | undefined;
  utcOffsetMin?: number | null | undefined;
};
export type EfficiencyTabToolSeriesQuery$data = {
  readonly toolSeries: {
    readonly buckets: ReadonlyArray<{
      readonly callCount: number;
      readonly deferredCount: number;
      readonly failureClasses: {
        readonly dependencyUnavailable: number;
        readonly operatorCancelled: number;
        readonly policyRejection: number;
        readonly runtimeFailure: number;
        readonly workflowRejection: number;
      };
      readonly failureCount: number;
      readonly failureUnclassifiedCount: number;
      readonly maxMs: number | null | undefined;
      readonly p50Ms: number | null | undefined;
      readonly p95Ms: number | null | undefined;
      readonly start: number;
      readonly totalMs: number;
    }>;
    readonly generatedAt: number;
    readonly topByTime: ReadonlyArray<{
      readonly name: string;
      readonly usage: {
        readonly callCount: number;
        readonly deferredCount: number;
        readonly failureClasses: {
          readonly dependencyUnavailable: number;
          readonly operatorCancelled: number;
          readonly policyRejection: number;
          readonly runtimeFailure: number;
          readonly workflowRejection: number;
        };
        readonly failureCount: number;
        readonly failureUnclassifiedCount: number;
        readonly maxMs: number | null | undefined;
        readonly p50Ms: number | null | undefined;
        readonly p95Ms: number | null | undefined;
        readonly totalMs: number;
      };
    }>;
    readonly total: {
      readonly callCount: number;
      readonly deferredCount: number;
      readonly failureClasses: {
        readonly dependencyUnavailable: number;
        readonly operatorCancelled: number;
        readonly policyRejection: number;
        readonly runtimeFailure: number;
        readonly workflowRejection: number;
      };
      readonly failureCount: number;
      readonly failureUnclassifiedCount: number;
      readonly maxMs: number | null | undefined;
      readonly p50Ms: number | null | undefined;
      readonly p95Ms: number | null | undefined;
      readonly totalMs: number;
    };
    readonly windowSince: number;
  };
};
export type EfficiencyTabToolSeriesQuery = {
  response: EfficiencyTabToolSeriesQuery$data;
  variables: EfficiencyTabToolSeriesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "bucket"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "sinceHours"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "utcOffsetMin"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "callCount",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "failureCount",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "concreteType": "ToolSeriesFailureClasses",
  "kind": "LinkedField",
  "name": "failureClasses",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "dependencyUnavailable",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "policyRejection",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "runtimeFailure",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "workflowRejection",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "operatorCancelled",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "failureUnclassifiedCount",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "deferredCount",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "totalMs",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "p50Ms",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "p95Ms",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "maxMs",
  "storageKey": null
},
v10 = [
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  (v3/*:: as any*/),
  (v4/*:: as any*/),
  (v5/*:: as any*/),
  (v6/*:: as any*/),
  (v7/*:: as any*/),
  (v8/*:: as any*/),
  (v9/*:: as any*/)
],
v11 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "bucket",
        "variableName": "bucket"
      },
      {
        "kind": "Variable",
        "name": "sinceHours",
        "variableName": "sinceHours"
      },
      {
        "kind": "Variable",
        "name": "utcOffsetMin",
        "variableName": "utcOffsetMin"
      }
    ],
    "concreteType": "ToolSeries",
    "kind": "LinkedField",
    "name": "toolSeries",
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
        "kind": "ScalarField",
        "name": "windowSince",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolSeriesStat",
        "kind": "LinkedField",
        "name": "total",
        "plural": false,
        "selections": (v10/*:: as any*/),
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolSeriesBucket",
        "kind": "LinkedField",
        "name": "buckets",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "start",
            "storageKey": null
          },
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v9/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolSeriesToolUsage",
        "kind": "LinkedField",
        "name": "topByTime",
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
            "concreteType": "ToolSeriesStat",
            "kind": "LinkedField",
            "name": "usage",
            "plural": false,
            "selections": (v10/*:: as any*/),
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
    "name": "EfficiencyTabToolSeriesQuery",
    "selections": (v11/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "EfficiencyTabToolSeriesQuery",
    "selections": (v11/*:: as any*/)
  },
  "params": {
    "cacheID": "ffe2f4b772fe660b9f4cec599553e503",
    "id": null,
    "metadata": {},
    "name": "EfficiencyTabToolSeriesQuery",
    "operationKind": "query",
    "text": "query EfficiencyTabToolSeriesQuery(\n  $bucket: ToolSeriesWidth!\n  $sinceHours: Int\n  $utcOffsetMin: Int\n) {\n  toolSeries(bucket: $bucket, sinceHours: $sinceHours, utcOffsetMin: $utcOffsetMin) {\n    generatedAt\n    windowSince\n    total {\n      callCount\n      failureCount\n      failureClasses {\n        dependencyUnavailable\n        policyRejection\n        runtimeFailure\n        workflowRejection\n        operatorCancelled\n      }\n      failureUnclassifiedCount\n      deferredCount\n      totalMs\n      p50Ms\n      p95Ms\n      maxMs\n    }\n    buckets {\n      start\n      callCount\n      failureCount\n      failureClasses {\n        dependencyUnavailable\n        policyRejection\n        runtimeFailure\n        workflowRejection\n        operatorCancelled\n      }\n      failureUnclassifiedCount\n      deferredCount\n      totalMs\n      p50Ms\n      p95Ms\n      maxMs\n    }\n    topByTime {\n      name\n      usage {\n        callCount\n        failureCount\n        failureClasses {\n          dependencyUnavailable\n          policyRejection\n          runtimeFailure\n          workflowRejection\n          operatorCancelled\n        }\n        failureUnclassifiedCount\n        deferredCount\n        totalMs\n        p50Ms\n        p95Ms\n        maxMs\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "59361824f3769a6a2991856a4f0e99bd";

export default node;
