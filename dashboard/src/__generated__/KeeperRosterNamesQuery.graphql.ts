/**
 * @generated SignedSource<<7d5e7a8ac005e8614c0fd218e42d979f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type KeeperRosterNamesQuery$variables = Record<PropertyKey, never>;
export type KeeperRosterNamesQuery$data = {
  readonly keepers: {
    readonly keepers: ReadonlyArray<{
      readonly __typename: "KeeperRosterDeclared";
      readonly name: string;
    } | {
      readonly __typename: "KeeperRosterReady";
      readonly name: string;
    } | {
      readonly __typename: "KeeperRosterUnreadable";
      readonly name: string;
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
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "name",
    "storageKey": null
  }
],
v1 = [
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
            "selections": (v0/*:: as any*/),
            "type": "KeeperRosterReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v0/*:: as any*/),
            "type": "KeeperRosterDeclared",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v0/*:: as any*/),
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperRosterNamesQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperRosterNamesQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "bf093caf2f9509eb1a8de8768e2c8908",
    "id": null,
    "metadata": {},
    "name": "KeeperRosterNamesQuery",
    "operationKind": "query",
    "text": "query KeeperRosterNamesQuery {\n  keepers {\n    keepers {\n      __typename\n      ... on KeeperRosterReady {\n        name\n      }\n      ... on KeeperRosterDeclared {\n        name\n      }\n      ... on KeeperRosterUnreadable {\n        name\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "3e57f2e3e56c3e41d255814200771650";

export default node;
