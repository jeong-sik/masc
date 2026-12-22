/**
 * @generated SignedSource<<e63813f605072988faa75ffb83edec98>>
 * @relayHash 5664ecdf5e9ac7310da0db434f34c7a3
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f5e507794bfbe4a2e41d8c562c068a0203ab12315c498f101bdfa19131e9b48a

import { ConcreteRequest } from 'relay-runtime';
export type ProviderAccountBlocked = "REMOVAL_HOME_NOT_REMOVED" | "REMOVAL_KEY_NOT_REMOVED" | "REMOVAL_START_GIVEN_UP" | "REPLACEMENT_START_GIVEN_UP" | "%future added value";
export type ProviderAccountKind = "KEY_MISSING" | "KEY_NOT_LOOKED_AT" | "KEY_READABLE" | "KEY_UNREADABLE" | "LOGIN" | "%future added value";
export type ProviderRuntimeUnread = "CONFIGURATION_UNAVAILABLE" | "KEY_MISSING" | "KEY_UNREADABLE" | "MODEL_NOT_BOUND" | "NOT_MATERIALIZED" | "RUNTIME_NOT_BOUND" | "TEMPLATE_NOT_DECLARED" | "%future added value";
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
      readonly model: {
        readonly __typename: "ProviderRuntimeModelKnown";
        readonly model: string;
      } | {
        readonly __typename: "ProviderRuntimeModelUnread";
        readonly reason: ProviderRuntimeUnread;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly providerAccountId: string;
      readonly runtimeId: string;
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
            "concreteType": null,
            "kind": "LinkedField",
            "name": "model",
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
                    "kind": "ScalarField",
                    "name": "model",
                    "storageKey": null
                  }
                ],
                "type": "ProviderRuntimeModelKnown",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "reason",
                    "storageKey": null
                  }
                ],
                "type": "ProviderRuntimeModelUnread",
                "abstractKey": null
              }
            ],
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
    "cacheID": "5664ecdf5e9ac7310da0db434f34c7a3",
    "id": "f5e507794bfbe4a2e41d8c562c068a0203ab12315c498f101bdfa19131e9b48a",
    "metadata": {},
    "name": "PersonalKeepersWireProviderAccountsQuery",
    "operationKind": "query",
    "text": "query PersonalKeepersWireProviderAccountsQuery {\n  providerAccounts {\n    accounts {\n      providerAccountId\n      integrationId\n      kind\n      blocked\n    }\n    runtimes {\n      runtimeId\n      providerAccountId\n      model {\n        __typename\n        ... on ProviderRuntimeModelKnown {\n          model\n        }\n        ... on ProviderRuntimeModelUnread {\n          reason\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "84a8d7868a4b39a52adc2633dfa32db7";

export default node;
