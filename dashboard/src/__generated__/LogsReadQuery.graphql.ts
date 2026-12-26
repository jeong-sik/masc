/**
 * @generated SignedSource<<96905f15928ac932cdc88608c705b9dc>>
 * @relayHash 0ed9e6f41e42f0b1def822a314e8e7dd
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 08253b0767d8cd7cbb3f8fefa039d9c692790e6181ffd370b3c411d32731f5b6

import { ConcreteRequest } from 'relay-runtime';
export type DashboardLogLevel = "DEBUG" | "ERROR" | "INFO" | "WARN" | "%future added value";
export type DashboardLogsSource = "MASC_LOG_RING" | "SYSTEM_LOG_DAILY_FILES" | "%future added value";
export type LogsReadQuery$variables = {
  installation?: string | null | undefined;
  limit: number;
};
export type LogsReadQuery$data = {
  readonly dashboardLogs: {
    readonly entries: ReadonlyArray<{
      readonly detailsJson: string;
      readonly keeperName: string;
      readonly level: DashboardLogLevel;
      readonly message: string;
      readonly module: string;
      readonly seq: number;
      readonly source: string;
      readonly ts: string;
      readonly turnId: number | null | undefined;
    }>;
    readonly query: {
      readonly installation: string | null | undefined;
      readonly unreadableRows: number | null | undefined;
    };
    readonly source: DashboardLogsSource;
  };
};
export type LogsReadQuery = {
  response: LogsReadQuery$data;
  variables: LogsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "installation"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "installation",
        "variableName": "installation"
      },
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      }
    ],
    "concreteType": "DashboardLogs",
    "kind": "LinkedField",
    "name": "dashboardLogs",
    "plural": false,
    "selections": [
      (v2/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardLogsQuery",
        "kind": "LinkedField",
        "name": "query",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "installation",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadableRows",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardLogEntry",
        "kind": "LinkedField",
        "name": "entries",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "seq",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "ts",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "level",
            "storageKey": null
          },
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "module",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeperName",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turnId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "message",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "detailsJson",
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
    "name": "LogsReadQuery",
    "selections": (v3/*:: as any*/),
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
    "name": "LogsReadQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "0ed9e6f41e42f0b1def822a314e8e7dd",
    "id": "08253b0767d8cd7cbb3f8fefa039d9c692790e6181ffd370b3c411d32731f5b6",
    "metadata": {},
    "name": "LogsReadQuery",
    "operationKind": "query",
    "text": "query LogsReadQuery(\n  $limit: Int!\n  $installation: String\n) {\n  dashboardLogs(limit: $limit, installation: $installation) {\n    source\n    query {\n      installation\n      unreadableRows\n    }\n    entries {\n      seq\n      ts\n      level\n      source\n      module\n      keeperName\n      turnId\n      message\n      detailsJson\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "eb67efe7e3c46640f2dcb688fdf2b0bf";

export default node;
