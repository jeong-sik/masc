/**
 * @generated SignedSource<<6ac40db7802848f9d094eadfa33bbe2b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type ProviderAccountBlocked = "REMOVAL_HOME_NOT_REMOVED" | "REMOVAL_KEY_NOT_REMOVED" | "REMOVAL_START_GIVEN_UP" | "REPLACEMENT_START_GIVEN_UP" | "%future added value";
export type ProviderAccountKind = "KEY_MISSING" | "KEY_NOT_LOOKED_AT" | "KEY_READABLE" | "KEY_UNREADABLE" | "LOGIN" | "%future added value";
export type ProviderAccountsReadQuery$variables = Record<PropertyKey, never>;
export type ProviderAccountsReadQuery$data = {
  readonly providerAccounts: {
    readonly accounts: ReadonlyArray<{
      readonly blocked: ProviderAccountBlocked | null | undefined;
      readonly integrationId: string;
      readonly kind: ProviderAccountKind;
      readonly providerAccountId: string;
    }>;
    readonly runtimes: ReadonlyArray<{
      readonly providerAccountId: string;
      readonly runtimeId: string;
    }>;
  };
};
export type ProviderAccountsReadQuery = {
  response: ProviderAccountsReadQuery$data;
  variables: ProviderAccountsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "providerAccountId",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "ProviderAccounts",
    "kind": "LinkedField",
    "name": "providerAccounts",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "ProviderAccount",
        "kind": "LinkedField",
        "name": "accounts",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "integrationId",
            "storageKey": null
          },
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
            "name": "blocked",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ProviderRuntime",
        "kind": "LinkedField",
        "name": "runtimes",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "runtimeId",
            "storageKey": null
          },
          (v0/*:: as any*/)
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
    "name": "ProviderAccountsReadQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ProviderAccountsReadQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "b97d7397262f9982735936b634440de4",
    "id": null,
    "metadata": {},
    "name": "ProviderAccountsReadQuery",
    "operationKind": "query",
    "text": "query ProviderAccountsReadQuery {\n  providerAccounts {\n    accounts {\n      providerAccountId\n      integrationId\n      kind\n      blocked\n    }\n    runtimes {\n      runtimeId\n      providerAccountId\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7da947966ce2f1a9fdaa043786f0951d";

export default node;
