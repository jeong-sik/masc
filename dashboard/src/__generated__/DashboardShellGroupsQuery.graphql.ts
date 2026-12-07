/**
 * @generated SignedSource<<cb53d5983d96aef0e8d74e743bb374a5>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type DashboardShellGroupsQuery$variables = Record<PropertyKey, never>;
export type DashboardShellGroupsQuery$data = {
  readonly keeperGroups: {
    readonly configuredKeeperNames: ReadonlyArray<string>;
    readonly groups: ReadonlyArray<{
      readonly keepers: ReadonlyArray<string>;
      readonly name: string | null | undefined;
    }>;
  };
};
export type DashboardShellGroupsQuery = {
  response: DashboardShellGroupsQuery$data;
  variables: DashboardShellGroupsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperGroupsSnapshot",
    "kind": "LinkedField",
    "name": "keeperGroups",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperGroup",
        "kind": "LinkedField",
        "name": "groups",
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
            "kind": "ScalarField",
            "name": "keepers",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "configuredKeeperNames",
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
    "name": "DashboardShellGroupsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardShellGroupsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "64cdfd6a9bc0da47b1c54cc54e0df49f",
    "id": null,
    "metadata": {},
    "name": "DashboardShellGroupsQuery",
    "operationKind": "query",
    "text": "query DashboardShellGroupsQuery {\n  keeperGroups {\n    groups {\n      name\n      keepers\n    }\n    configuredKeeperNames\n  }\n}\n"
  }
};
})();

(node as any).hash = "b5bc015d2a43ef37597f556f9c3593c1";

export default node;
