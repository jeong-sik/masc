/**
 * @generated SignedSource<<637329b8118d8370b86f0ac105baa13f>>
 * @relayHash 515c84a6b0390c3cc3458f7d1c7d2e93
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 47c2c7ee0522b54cd73508befabaa57ba34e26c8319185f17ea60000ef7297ba

import { ConcreteRequest } from 'relay-runtime';
export type KeeperOwnershipKind = "OPERATOR" | "PERSON" | "UNKNOWN" | "%future added value";
export type KeeperRosterNamesQuery$variables = {
  withOwnership: boolean;
};
export type KeeperRosterNamesQuery$data = {
  readonly keepers: {
    readonly keepers: ReadonlyArray<{
      readonly __typename: "KeeperRosterDeclared";
      readonly name: string;
    } | {
      readonly __typename: "KeeperRosterReady";
      readonly name: string;
      readonly ownership?: {
        readonly kind: KeeperOwnershipKind;
        readonly ownerAccountId: string | null | undefined;
      };
    } | {
      readonly __typename: "KeeperRosterUnreadable";
      readonly name: string;
      readonly ownership?: {
        readonly kind: KeeperOwnershipKind;
        readonly ownerAccountId: string | null | undefined;
      };
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
  };
};
export type KeeperRosterNamesQuery = {
  response: KeeperRosterNamesQuery$data;
  variables: KeeperRosterNamesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "withOwnership"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = [
  (v1/*:: as any*/),
  {
    "condition": "withOwnership",
    "kind": "Condition",
    "passingValue": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperOwnership",
        "kind": "LinkedField",
        "name": "ownership",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "kind",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "ownerAccountId",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  }
],
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperRosterPage",
    "kind": "LinkedField",
    "name": "keepers",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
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
            "selections": (v2/*:: as any*/),
            "type": "KeeperRosterReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/)
            ],
            "type": "KeeperRosterDeclared",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v2/*:: as any*/),
            "type": "KeeperRosterUnreadable",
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperRosterNamesQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperRosterNamesQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "515c84a6b0390c3cc3458f7d1c7d2e93",
    "id": "47c2c7ee0522b54cd73508befabaa57ba34e26c8319185f17ea60000ef7297ba",
    "metadata": {},
    "name": "KeeperRosterNamesQuery",
    "operationKind": "query",
    "text": "query KeeperRosterNamesQuery(\n  $withOwnership: Boolean!\n) {\n  keepers {\n    keepers {\n      __typename\n      ... on KeeperRosterReady {\n        name\n        ownership @include(if: $withOwnership) {\n          kind\n          ownerAccountId\n        }\n      }\n      ... on KeeperRosterDeclared {\n        name\n      }\n      ... on KeeperRosterUnreadable {\n        name\n        ownership @include(if: $withOwnership) {\n          kind\n          ownerAccountId\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c148219f3acd700c2f64649f82d713e1";

export default node;
