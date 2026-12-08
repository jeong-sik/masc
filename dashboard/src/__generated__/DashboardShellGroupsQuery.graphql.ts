/**
 * @generated SignedSource<<b8930a4ff8c2d9cc046ff07869f2d9cf>>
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
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keepers",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "configuredKeeperNames",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "DashboardShellGroupsQuery",
    "selections": [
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
              (v0/*:: as any*/),
              (v1/*:: as any*/)
            ],
            "storageKey": null
          },
          (v2/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardShellGroupsQuery",
    "selections": [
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
              (v0/*:: as any*/),
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          (v2/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "ddd7640e5beb268e71293d195e6981ec",
    "id": null,
    "metadata": {},
    "name": "DashboardShellGroupsQuery",
    "operationKind": "query",
    "text": "query DashboardShellGroupsQuery {\n  keeperGroups {\n    groups {\n      name\n      keepers\n      id\n    }\n    configuredKeeperNames\n  }\n}\n"
  }
};
})();

(node as any).hash = "b5bc015d2a43ef37597f556f9c3593c1";

export default node;
