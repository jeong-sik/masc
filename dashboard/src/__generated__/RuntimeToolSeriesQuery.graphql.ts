/**
 * @generated SignedSource<<bf0f1bea8499ee9c9871a95f70221dee>>
 * @relayHash 7622754c376a45563c27155847bd39b3
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1ed7144e8f34f23ed6449c5222aa914a817dcbf9fbbe2f2696b922377f221866

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ToolSeriesWidth = "DAY" | "HOUR" | "%future added value";
export type RuntimeToolSeriesQuery$variables = {
  bucket: ToolSeriesWidth;
  sinceHours: number;
  utcOffsetMin: number;
};
export type RuntimeToolSeriesQuery$data = {
  readonly toolSeries: {
    readonly buckets: ReadonlyArray<{
      readonly callCount: number;
      readonly deferredCount: number;
      readonly failureCount: number;
      readonly start: number;
    }>;
    readonly generatedAt: number;
    readonly total: {
      readonly " $fragmentSpreads": FragmentRefs<"ToolSeriesStat_stat">;
    };
    readonly windowSince: number;
  };
};
export type RuntimeToolSeriesQuery = {
  response: RuntimeToolSeriesQuery$data;
  variables: RuntimeToolSeriesQuery$variables;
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
v1 = [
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
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "windowSince",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "callCount",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "failureCount",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "deferredCount",
  "storageKey": null
},
v7 = [
  (v4/*:: as any*/),
  (v5/*:: as any*/),
  (v6/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "failureUnclassifiedCount",
    "storageKey": null
  },
  {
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
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "totalMs",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "p50Ms",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "p95Ms",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "maxMs",
    "storageKey": null
  }
],
v8 = {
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
    (v4/*:: as any*/),
    (v5/*:: as any*/),
    (v6/*:: as any*/)
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "RuntimeToolSeriesQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "ToolSeries",
        "kind": "LinkedField",
        "name": "toolSeries",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "ToolSeriesStat",
            "kind": "LinkedField",
            "name": "total",
            "plural": false,
            "selections": [
              {
                "kind": "InlineDataFragmentSpread",
                "name": "ToolSeriesStat_stat",
                "selections": (v7/*:: as any*/),
                "args": null,
                "argumentDefinitions": []
              }
            ],
            "storageKey": null
          },
          (v8/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "RuntimeToolSeriesQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "ToolSeries",
        "kind": "LinkedField",
        "name": "toolSeries",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "ToolSeriesStat",
            "kind": "LinkedField",
            "name": "total",
            "plural": false,
            "selections": (v7/*:: as any*/),
            "storageKey": null
          },
          (v8/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "7622754c376a45563c27155847bd39b3",
    "id": "1ed7144e8f34f23ed6449c5222aa914a817dcbf9fbbe2f2696b922377f221866",
    "metadata": {},
    "name": "RuntimeToolSeriesQuery",
    "operationKind": "query",
    "text": "query RuntimeToolSeriesQuery(\n  $bucket: ToolSeriesWidth!\n  $sinceHours: Int!\n  $utcOffsetMin: Int!\n) {\n  toolSeries(bucket: $bucket, sinceHours: $sinceHours, utcOffsetMin: $utcOffsetMin) {\n    generatedAt\n    windowSince\n    total {\n      ...ToolSeriesStat_stat\n    }\n    buckets {\n      start\n      callCount\n      failureCount\n      deferredCount\n    }\n  }\n}\n\nfragment ToolSeriesStat_stat on ToolSeriesStat {\n  callCount\n  failureCount\n  deferredCount\n  failureUnclassifiedCount\n  failureClasses {\n    dependencyUnavailable\n    policyRejection\n    runtimeFailure\n    workflowRejection\n    operatorCancelled\n  }\n  totalMs\n  p50Ms\n  p95Ms\n  maxMs\n}\n"
  }
};
})();

(node as any).hash = "3f5934911832e548af85f60f69bcafdf";

export default node;
