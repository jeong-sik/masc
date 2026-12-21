/**
 * @generated SignedSource<<0f6b0b19920a2a8ba9ed99ba1edf9bcb>>
 * @relayHash 07b9a3d258c8dbc00fe1ba8bca1bf0e4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4de5a377a95bb63d59c658527ad20d1107c5b22f9262e268f431cc532ae78671

import { ConcreteRequest } from 'relay-runtime';
export type DashboardShellDiskHealthStatus = "CRITICAL_SPACE" | "EXHAUSTED_ENOSPC" | "HEALTHY" | "LOW_SPACE" | "PROBE_UNAVAILABLE" | "%future added value";
export type DashboardShellDiskStatus = "CRITICAL" | "ERROR" | "OK" | "UNAVAILABLE" | "WARNING" | "%future added value";
export type ShellStateHostDiskQuery$variables = Record<PropertyKey, never>;
export type ShellStateHostDiskQuery$data = {
  readonly hostDisk: {
    readonly exhaustionTotal: number;
    readonly filesystem: {
      readonly __typename: "DashboardShellDiskFilesystemMeasured";
      readonly capacityPercent: number;
    } | {
      readonly __typename: "DashboardShellDiskFilesystemProbeError";
      readonly error: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly healthStatus: DashboardShellDiskHealthStatus;
    readonly status: DashboardShellDiskStatus;
  } | null | undefined;
};
export type ShellStateHostDiskQuery = {
  response: ShellStateHostDiskQuery$data;
  variables: ShellStateHostDiskQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "DashboardShellDiskObservation",
    "kind": "LinkedField",
    "name": "hostDisk",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "status",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "healthStatus",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "exhaustionTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "filesystem",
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
                "name": "capacityPercent",
                "storageKey": null
              }
            ],
            "type": "DashboardShellDiskFilesystemMeasured",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "type": "DashboardShellDiskFilesystemProbeError",
            "abstractKey": null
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ShellStateHostDiskQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ShellStateHostDiskQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "07b9a3d258c8dbc00fe1ba8bca1bf0e4",
    "id": "4de5a377a95bb63d59c658527ad20d1107c5b22f9262e268f431cc532ae78671",
    "metadata": {},
    "name": "ShellStateHostDiskQuery",
    "operationKind": "query",
    "text": "query ShellStateHostDiskQuery {\n  hostDisk {\n    status\n    healthStatus\n    exhaustionTotal\n    filesystem {\n      __typename\n      ... on DashboardShellDiskFilesystemMeasured {\n        capacityPercent\n      }\n      ... on DashboardShellDiskFilesystemProbeError {\n        error\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f48d31e24694c7a5acf10cf25633a96c";

export default node;
