/**
 * @generated SignedSource<<282dd1e0dd068ff4acf15061ae4c8840>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type DashboardShellDiskHealthStatus = "CRITICAL_SPACE" | "EXHAUSTED_ENOSPC" | "HEALTHY" | "LOW_SPACE" | "PROBE_UNAVAILABLE" | "%future added value";
export type DashboardShellDiskStatus = "CRITICAL" | "ERROR" | "OK" | "UNAVAILABLE" | "WARNING" | "%future added value";
export type DashboardShellDiskStatusReason = "CRITICAL_DISK_SPACE" | "DISK_PROBE_UNAVAILABLE" | "LOW_DISK_SPACE" | "STORAGE_SPACE_EXHAUSTED_ENOSPC" | "%future added value";
export type ShellStateHostDiskObservationQuery$variables = Record<PropertyKey, never>;
export type ShellStateHostDiskObservationQuery$data = {
  readonly dashboardShell: {
    readonly diskObservation: {
      readonly exhaustionTotal: number;
      readonly filesystem: {
        readonly __typename: "DashboardShellDiskFilesystemMeasured";
        readonly availableBytes: string;
        readonly availablePercent: number;
        readonly capacityPercent: number;
        readonly filesystem: string;
        readonly mountedOn: string;
        readonly path: string;
        readonly totalBytes: string;
        readonly usedBytes: string;
      } | {
        readonly __typename: "DashboardShellDiskFilesystemProbeError";
        readonly error: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly healthStatus: DashboardShellDiskHealthStatus;
      readonly lastExhaustionTs: number | null | undefined;
      readonly mascRoot: string;
      readonly status: DashboardShellDiskStatus;
      readonly statusReasons: ReadonlyArray<DashboardShellDiskStatusReason>;
    } | null | undefined;
  };
};
export type ShellStateHostDiskObservationQuery = {
  response: ShellStateHostDiskObservationQuery$data;
  variables: ShellStateHostDiskObservationQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "light",
        "value": true
      }
    ],
    "concreteType": "DashboardShell",
    "kind": "LinkedField",
    "name": "dashboardShell",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardShellDiskObservation",
        "kind": "LinkedField",
        "name": "diskObservation",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "mascRoot",
            "storageKey": null
          },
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
            "name": "statusReasons",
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
            "kind": "ScalarField",
            "name": "lastExhaustionTs",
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
                    "name": "path",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "filesystem",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "mountedOn",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "totalBytes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "usedBytes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "availableBytes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "capacityPercent",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "availablePercent",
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
    ],
    "storageKey": "dashboardShell(light:true)"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ShellStateHostDiskObservationQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ShellStateHostDiskObservationQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "60f2888d69d519baa6da873aa039c5a3",
    "id": null,
    "metadata": {},
    "name": "ShellStateHostDiskObservationQuery",
    "operationKind": "query",
    "text": "query ShellStateHostDiskObservationQuery {\n  dashboardShell(light: true) {\n    diskObservation {\n      mascRoot\n      status\n      healthStatus\n      statusReasons\n      exhaustionTotal\n      lastExhaustionTs\n      filesystem {\n        __typename\n        ... on DashboardShellDiskFilesystemMeasured {\n          path\n          filesystem\n          mountedOn\n          totalBytes\n          usedBytes\n          availableBytes\n          capacityPercent\n          availablePercent\n        }\n        ... on DashboardShellDiskFilesystemProbeError {\n          error\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "97d4220cf6b277fa1aa3134b2a1942f2";

export default node;
