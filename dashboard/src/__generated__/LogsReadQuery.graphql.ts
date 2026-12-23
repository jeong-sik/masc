/**
 * @generated SignedSource<<3b8a24dbe6a6ca6209270ffb63954671>>
 * @relayHash 4d178efed9fba396ce948ee4aeddd889
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 8dba68d07eb12225b18728d776c0b19acb4ecaaa82700f093caab0d7179ce948

import { ConcreteRequest } from 'relay-runtime';
export type DashboardLogLevel = "DEBUG" | "ERROR" | "INFO" | "WARN" | "%future added value";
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
v2 = [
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "source",
            "storageKey": null
          },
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
    "selections": (v2/*:: as any*/),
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
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "4d178efed9fba396ce948ee4aeddd889",
    "id": "8dba68d07eb12225b18728d776c0b19acb4ecaaa82700f093caab0d7179ce948",
    "metadata": {},
    "name": "LogsReadQuery",
    "operationKind": "query",
    "text": "query LogsReadQuery(\n  $limit: Int!\n  $installation: String\n) {\n  dashboardLogs(limit: $limit, installation: $installation) {\n    entries {\n      seq\n      ts\n      level\n      source\n      module\n      keeperName\n      turnId\n      message\n      detailsJson\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "bdaa20c67068d0492bd059c264cccdc7";

export default node;
