/**
 * @generated SignedSource<<0d6e529848dff0d4d89e70bfba626252>>
 * @relayHash 25ff380f4c4ab045abb87ca9b46cf077
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 47538d8031ea633ca9d2892da33c6fc7699ec3f431edcd794fc0fbf4e5621ed4

import { ConcreteRequest } from 'relay-runtime';
export type ToolQualitySampling = "RECENT_N" | "WINDOW_HOURS" | "%future added value";
export type ToolQualityQuery$variables = {
  windowHours?: number | null | undefined;
};
export type ToolQualityQuery$data = {
  readonly toolQuality: {
    readonly byKeeper: ReadonlyArray<{
      readonly calls: number;
      readonly name: string;
      readonly successPct: number;
    }>;
    readonly byRuntime: ReadonlyArray<{
      readonly calls: number;
      readonly name: string;
      readonly successPct: number;
    }>;
    readonly byTool: ReadonlyArray<{
      readonly avgMs: number;
      readonly avgOutputChars: number;
      readonly calls: number;
      readonly name: string;
      readonly outputTruncatedCount: number;
      readonly successPct: number;
    }>;
    readonly deferred: number;
    readonly failure: number;
    readonly failureCategories: ReadonlyArray<{
      readonly category: string;
      readonly count: number;
    }>;
    readonly generatedAt: string;
    readonly malformed: number;
    readonly sampling: ToolQualitySampling;
    readonly success: number;
    readonly successRate: number;
    readonly total: number;
    readonly unsettled: number;
  };
};
export type ToolQualityQuery = {
  response: ToolQualityQuery$data;
  variables: ToolQualityQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "windowHours"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "calls",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "successPct",
  "storageKey": null
},
v4 = [
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  (v3/*:: as any*/)
],
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "windowHours",
        "variableName": "windowHours"
      }
    ],
    "concreteType": "ToolQuality",
    "kind": "LinkedField",
    "name": "toolQuality",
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
        "name": "sampling",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "total",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "success",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "failure",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "deferred",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unsettled",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "malformed",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "successRate",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolQualityTool",
        "kind": "LinkedField",
        "name": "byTool",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "avgMs",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outputTruncatedCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "avgOutputChars",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolQualityRate",
        "kind": "LinkedField",
        "name": "byKeeper",
        "plural": true,
        "selections": (v4/*:: as any*/),
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolQualityRate",
        "kind": "LinkedField",
        "name": "byRuntime",
        "plural": true,
        "selections": (v4/*:: as any*/),
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ToolQualityFailureCategory",
        "kind": "LinkedField",
        "name": "failureCategories",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "category",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "count",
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
    "name": "ToolQualityQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "ToolQualityQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "25ff380f4c4ab045abb87ca9b46cf077",
    "id": "47538d8031ea633ca9d2892da33c6fc7699ec3f431edcd794fc0fbf4e5621ed4",
    "metadata": {},
    "name": "ToolQualityQuery",
    "operationKind": "query",
    "text": "query ToolQualityQuery(\n  $windowHours: Float\n) {\n  toolQuality(windowHours: $windowHours) {\n    generatedAt\n    sampling\n    total\n    success\n    failure\n    deferred\n    unsettled\n    malformed\n    successRate\n    byTool {\n      name\n      calls\n      successPct\n      avgMs\n      outputTruncatedCount\n      avgOutputChars\n    }\n    byKeeper {\n      name\n      calls\n      successPct\n    }\n    byRuntime {\n      name\n      calls\n      successPct\n    }\n    failureCategories {\n      category\n      count\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ae5dbf766bb6cb05c1efcb97fbac8730";

export default node;
