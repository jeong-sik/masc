/**
 * @generated SignedSource<<1f8705d5722664b0dcf3d56eed3d6d81>>
 * @relayHash 9c162fad79ba84a9f10cc69dd89cabc1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID c09b1ce476a92b78ca7a9165fbe731fd9589a0912bc708a5f4c5dd959207b03f

import { ConcreteRequest } from 'relay-runtime';
export type DashboardShellGroupsQuery$variables = Record<PropertyKey, never>;
export type DashboardShellGroupsQuery$data = {
  readonly keeperGroups: {
    readonly __typename: "KeeperGroupsSnapshot";
    readonly configuredKeeperNames: ReadonlyArray<string>;
    readonly groups: ReadonlyArray<{
      readonly keepers: ReadonlyArray<string>;
      readonly name: string | null | undefined;
    }>;
  } | {
    readonly __typename: "KeeperGroupsUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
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
  "name": "__typename",
  "storageKey": null
},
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
  "name": "keepers",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "configuredKeeperNames",
  "storageKey": null
},
v4 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "detail",
      "storageKey": null
    }
  ],
  "type": "KeeperGroupsUnavailable",
  "abstractKey": null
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keeperGroups",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperGroup",
                "kind": "LinkedField",
                "name": "groups",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/)
                ],
                "storageKey": null
              },
              (v3/*:: as any*/)
            ],
            "type": "KeeperGroupsSnapshot",
            "abstractKey": null
          },
          (v4/*:: as any*/)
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keeperGroups",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperGroup",
                "kind": "LinkedField",
                "name": "groups",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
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
              (v3/*:: as any*/)
            ],
            "type": "KeeperGroupsSnapshot",
            "abstractKey": null
          },
          (v4/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "9c162fad79ba84a9f10cc69dd89cabc1",
    "id": "c09b1ce476a92b78ca7a9165fbe731fd9589a0912bc708a5f4c5dd959207b03f",
    "metadata": {},
    "name": "DashboardShellGroupsQuery",
    "operationKind": "query",
    "text": "query DashboardShellGroupsQuery {\n  keeperGroups {\n    __typename\n    ... on KeeperGroupsSnapshot {\n      groups {\n        name\n        keepers\n        id\n      }\n      configuredKeeperNames\n    }\n    ... on KeeperGroupsUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "621fb28e0374a4e7dbbe5c25613a4b48";

export default node;
