/**
 * @generated SignedSource<<9e9f8f9d4b6200b371ddadbe788b311f>>
 * @relayHash cbe9e2bccfc06513c03a390f0969dbe9
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d66c69f053033576d5b5a0f76ee768bd8a74cac50fe63c1a71c802af0fde20ba

import { ConcreteRequest } from 'relay-runtime';
export type ProviderAccountBlocked = "REMOVAL_HOME_NOT_REMOVED" | "REMOVAL_KEY_NOT_REMOVED" | "REMOVAL_START_GIVEN_UP" | "REPLACEMENT_START_GIVEN_UP" | "%future added value";
export type ProviderAccountKind = "KEY_MISSING" | "KEY_NOT_LOOKED_AT" | "KEY_READABLE" | "KEY_UNREADABLE" | "LOGIN" | "%future added value";
export type ProviderRuntimeUnread = "CONFIGURATION_UNAVAILABLE" | "NOT_MATERIALIZED" | "TEMPLATE_NOT_DECLARED" | "%future added value";
export type PersonalKeepersWireProviderAccountsQuery$variables = Record<PropertyKey, never>;
export type PersonalKeepersWireProviderAccountsQuery$data = {
  readonly providerAccounts: {
    readonly accounts: ReadonlyArray<{
      readonly blocked: ProviderAccountBlocked | null | undefined;
      readonly integrationId: string;
      readonly kind: ProviderAccountKind;
      readonly providerAccountId: string;
    }>;
    readonly runtimes: ReadonlyArray<{
      readonly effort: string | null | undefined;
      readonly model: string;
      readonly providerAccountId: string;
      readonly runtimeId: string;
      readonly thinking: boolean | null | undefined;
      readonly unread: ProviderRuntimeUnread | null | undefined;
    }>;
  };
};
export type PersonalKeepersWireProviderAccountsQuery = {
  response: PersonalKeepersWireProviderAccountsQuery$data;
  variables: PersonalKeepersWireProviderAccountsQuery$variables;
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
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "model",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "effort",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "thinking",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unread",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PersonalKeepersWireProviderAccountsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PersonalKeepersWireProviderAccountsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "cbe9e2bccfc06513c03a390f0969dbe9",
    "id": "d66c69f053033576d5b5a0f76ee768bd8a74cac50fe63c1a71c802af0fde20ba",
    "metadata": {},
    "name": "PersonalKeepersWireProviderAccountsQuery",
    "operationKind": "query",
    "text": "query PersonalKeepersWireProviderAccountsQuery {\n  providerAccounts {\n    accounts {\n      providerAccountId\n      integrationId\n      kind\n      blocked\n    }\n    runtimes {\n      runtimeId\n      providerAccountId\n      model\n      effort\n      thinking\n      unread\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "b6daf87a6bb5ba54192f10eb280c64ed";

export default node;
