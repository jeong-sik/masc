/**
 * @generated SignedSource<<e62c12cbc0f9e5913ea8d686cea2f78f>>
 * @relayHash 339053222fa4a8a1dafd3e0b3807d431
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 819a117a3b168007d9e6081894e394ab936c74a054c507aace7e64031a37cd6e

import { ConcreteRequest } from 'relay-runtime';
export type KeeperOwnershipKind = "OPERATOR" | "PERSON" | "UNKNOWN" | "%future added value";
export type KeeperRosterNamesQuery$variables = {
  withOwnership: boolean;
};
export type KeeperRosterNamesQuery$data = {
  readonly keepers: {
    readonly members: ReadonlyArray<{
      readonly name: string;
      readonly observation?: {
        readonly __typename: "KeeperRosterReady";
        readonly ownership: {
          readonly kind: KeeperOwnershipKind;
          readonly ownerAccountId: string | null | undefined;
        };
      } | {
        readonly __typename: "KeeperRosterUnreadable";
        readonly ownership: {
          readonly kind: KeeperOwnershipKind;
          readonly ownerAccountId: string | null | undefined;
        };
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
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
],
v3 = {
  "condition": "withOwnership",
  "kind": "Condition",
  "passingValue": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "observation",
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
          "selections": (v2/*:: as any*/),
          "type": "KeeperRosterReady",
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
  ]
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperRosterNamesQuery",
    "selections": [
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
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v3/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperRosterNamesQuery",
    "selections": [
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
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "339053222fa4a8a1dafd3e0b3807d431",
    "id": "819a117a3b168007d9e6081894e394ab936c74a054c507aace7e64031a37cd6e",
    "metadata": {},
    "name": "KeeperRosterNamesQuery",
    "operationKind": "query",
    "text": "query KeeperRosterNamesQuery(\n  $withOwnership: Boolean!\n) {\n  keepers {\n    members {\n      name\n      observation @include(if: $withOwnership) {\n        __typename\n        ... on KeeperRosterReady {\n          ownership {\n            kind\n            ownerAccountId\n          }\n        }\n        ... on KeeperRosterUnreadable {\n          ownership {\n            kind\n            ownerAccountId\n          }\n        }\n      }\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "a577b879780923668fc5841d62dc00b0";

export default node;
