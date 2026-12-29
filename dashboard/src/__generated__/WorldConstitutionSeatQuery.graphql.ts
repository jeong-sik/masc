/**
 * @generated SignedSource<<c56438acbcd97c0a18b4e99e4e601c9a>>
 * @relayHash 9e638104c4505c5d05eb17fd14fdfea4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f8671f1d4912a467dff10fd3ddfa7fca36fee11885b009d9295f3ab52a04594b

import { ConcreteRequest } from 'relay-runtime';
export type WorldConstitutionSeatQuery$variables = {
  name: string;
};
export type WorldConstitutionSeatQuery$data = {
  readonly keepers: {
    readonly members: ReadonlyArray<{
      readonly name: string;
      readonly observation: {
        readonly __typename: "KeeperRosterDeclared";
        readonly candleBalanceMilli: string | null | undefined;
        readonly group: string | null | undefined;
      } | {
        readonly __typename: "KeeperRosterReady";
        readonly candleBalanceMilli: string | null | undefined;
        readonly group: string | null | undefined;
      } | {
        readonly __typename: "KeeperRosterUnreadable";
        readonly candleBalanceMilli: string | null | undefined;
        readonly group: string | null | undefined;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
  };
};
export type WorldConstitutionSeatQuery = {
  response: WorldConstitutionSeatQuery$data;
  variables: WorldConstitutionSeatQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "name"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "name",
    "variableName": "name"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "group",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "candleBalanceMilli",
    "storageKey": null
  }
],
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
      "selections": (v3/*:: as any*/),
      "type": "KeeperRosterReady",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v3/*:: as any*/),
      "type": "KeeperRosterDeclared",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v3/*:: as any*/),
      "type": "KeeperRosterUnreadable",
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
    "name": "WorldConstitutionSeatQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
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
              (v2/*:: as any*/),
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
    "name": "WorldConstitutionSeatQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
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
              (v2/*:: as any*/),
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
    "cacheID": "9e638104c4505c5d05eb17fd14fdfea4",
    "id": "f8671f1d4912a467dff10fd3ddfa7fca36fee11885b009d9295f3ab52a04594b",
    "metadata": {},
    "name": "WorldConstitutionSeatQuery",
    "operationKind": "query",
    "text": "query WorldConstitutionSeatQuery(\n  $name: String!\n) {\n  keepers(name: $name) {\n    members {\n      name\n      observation {\n        __typename\n        ... on KeeperRosterReady {\n          group\n          candleBalanceMilli\n        }\n        ... on KeeperRosterDeclared {\n          group\n          candleBalanceMilli\n        }\n        ... on KeeperRosterUnreadable {\n          group\n          candleBalanceMilli\n        }\n      }\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "dc0d30b9ffa8e733335f55b06582cb6a";

export default node;
