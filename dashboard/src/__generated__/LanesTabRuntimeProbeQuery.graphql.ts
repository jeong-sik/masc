/**
 * @generated SignedSource<<795b0df7bfe48f143ff24275de0976b7>>
 * @relayHash 3f77fbcb7c76d912a6f99164f53b7607
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2365785ed9620c8ac2252ed49bb7f8f17de1ac11d30b4ca01e47a9914a4a7872

import { ConcreteRequest } from 'relay-runtime';
export type RuntimeProbeRefreshState = "FRESH" | "RECENT" | "SERVED_STALE" | "WARMING_UP" | "%future added value";
export type RuntimeProbeStatus = "DEGRADED" | "IDLE" | "OK" | "UNAVAILABLE" | "UNREACHABLE" | "WARMING_UP" | "%future added value";
export type RuntimeProbeTransport = "CLI" | "HTTP" | "%future added value";
export type RuntimeProviderProbeStatus = "AUTH_FAILED" | "ENDPOINT_NOT_FOUND" | "HTTP_ERROR" | "INVALID_ENDPOINT" | "INVALID_EXECUTION_TRANSPORT" | "MISSING_AUTH" | "NETWORK_ERROR" | "REACHABLE" | "REFUSED" | "SERVER_ERROR" | "SKIPPED_CLI" | "SKIPPED_NATIVE_AUTH" | "%future added value";
export type LanesTabRuntimeProbeQuery$variables = {
  force?: boolean | null | undefined;
};
export type LanesTabRuntimeProbeQuery$data = {
  readonly runtimeProbe: {
    readonly cacheAgeSec: number | null | undefined;
    readonly cacheHit: boolean;
    readonly cacheTtlSec: number;
    readonly generatedAt: string;
    readonly probe: {
      readonly errors: ReadonlyArray<string>;
      readonly limitations: ReadonlyArray<string>;
      readonly observations: ReadonlyArray<string>;
      readonly probeOk: boolean;
      readonly providers: ReadonlyArray<{
        readonly checkedAt: string;
        readonly error: string | null | undefined;
        readonly httpStatus: number | null | undefined;
        readonly latencyMs: number | null | undefined;
        readonly reachable: boolean | null | undefined;
        readonly runtimeId: string;
        readonly status: RuntimeProviderProbeStatus;
        readonly transport: RuntimeProbeTransport;
      }>;
      readonly status: RuntimeProbeStatus;
      readonly summary: {
        readonly defaultRuntimeId: string | null | undefined;
        readonly failed: number;
        readonly probed: number;
        readonly reachable: number;
        readonly runtimes: number;
        readonly skipped: number;
      };
    };
    readonly refreshState: RuntimeProbeRefreshState;
  };
};
export type LanesTabRuntimeProbeQuery = {
  response: LanesTabRuntimeProbeQuery$data;
  variables: LanesTabRuntimeProbeQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "force"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reachable",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "force",
        "variableName": "force"
      }
    ],
    "concreteType": "RuntimeProbe",
    "kind": "LinkedField",
    "name": "runtimeProbe",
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
        "name": "cacheTtlSec",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "cacheAgeSec",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "cacheHit",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "refreshState",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeProbeFindings",
        "kind": "LinkedField",
        "name": "probe",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "probeOk",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeProbeSummary",
            "kind": "LinkedField",
            "name": "summary",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "runtimes",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "probed",
                "storageKey": null
              },
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "failed",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "skipped",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "defaultRuntimeId",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeProviderProbe",
            "kind": "LinkedField",
            "name": "providers",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "runtimeId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "transport",
                "storageKey": null
              },
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "httpStatus",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "latencyMs",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "checkedAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "errors",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "observations",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "limitations",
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
    "name": "LanesTabRuntimeProbeQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "LanesTabRuntimeProbeQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "3f77fbcb7c76d912a6f99164f53b7607",
    "id": "2365785ed9620c8ac2252ed49bb7f8f17de1ac11d30b4ca01e47a9914a4a7872",
    "metadata": {},
    "name": "LanesTabRuntimeProbeQuery",
    "operationKind": "query",
    "text": "query LanesTabRuntimeProbeQuery(\n  $force: Boolean\n) {\n  runtimeProbe(force: $force) {\n    generatedAt\n    cacheTtlSec\n    cacheAgeSec\n    cacheHit\n    refreshState\n    probe {\n      status\n      probeOk\n      summary {\n        runtimes\n        probed\n        reachable\n        failed\n        skipped\n        defaultRuntimeId\n      }\n      providers {\n        runtimeId\n        transport\n        status\n        reachable\n        httpStatus\n        latencyMs\n        error\n        checkedAt\n      }\n      errors\n      observations\n      limitations\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9f2161f4b2500229a097fa0dcce75b5c";

export default node;
