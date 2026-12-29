/**
 * @generated SignedSource<<fce13ed43e205756355ff65ed2d2d7eb>>
 * @relayHash a7c53e729e4cdf08e2ace0be80e87541
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 819dde6a45970e72f4a6f25f03ed306e1e5896e64a62b81a110ad3c81bbdb8d7

import { ConcreteRequest } from 'relay-runtime';
export type KeeperOwnershipKind = "OPERATOR" | "PERSON" | "UNKNOWN" | "%future added value";
export type KeeperForkParentAccessQuery$variables = {
  keeper: string;
};
export type KeeperForkParentAccessQuery$data = {
  readonly keepers: {
    readonly members: ReadonlyArray<{
      readonly name: string;
      readonly observation: {
        readonly __typename: "KeeperRosterReady";
        readonly ownership: {
          readonly kind: KeeperOwnershipKind;
        };
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
    readonly observerInstanceId: string;
  };
};
export type KeeperForkParentAccessQuery = {
  response: KeeperForkParentAccessQuery$data;
  variables: KeeperForkParentAccessQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "name",
    "variableName": "keeper"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observerInstanceId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v4 = {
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
            }
          ],
          "storageKey": null
        }
      ],
      "type": "KeeperRosterReady",
      "abstractKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperForkParentAccessQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperRosterPage",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/)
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
    "name": "KeeperForkParentAccessQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperRosterPage",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/),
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
    "cacheID": "a7c53e729e4cdf08e2ace0be80e87541",
    "id": "819dde6a45970e72f4a6f25f03ed306e1e5896e64a62b81a110ad3c81bbdb8d7",
    "metadata": {},
    "name": "KeeperForkParentAccessQuery",
    "operationKind": "query",
    "text": "query KeeperForkParentAccessQuery(\n  $keeper: String!\n) {\n  keepers(name: $keeper) {\n    observerInstanceId\n    members {\n      name\n      observation {\n        __typename\n        ... on KeeperRosterReady {\n          ownership {\n            kind\n          }\n        }\n      }\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "38dc8d4c86ca9347bbc761e700e76bbf";

export default node;
