/**
 * @generated SignedSource<<ae697d155827051bc214d1d535e14d00>>
 * @relayHash e7b2d8ac4e43ee8e73ebd902e1b7cdd9
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID baa9e680f7f1f4002d2853ff71229d2dbd47d7fdf56b61e68cf1a2e1fc23a7c3

import { ConcreteRequest } from 'relay-runtime';
export type PersonConnectMethod = "KEY" | "LOGIN" | "%future added value";
export type PersonIntegrationRefusal = "NATIVE_TOOLS_REACH_OTHER_HOMES" | "NATIVE_TOOLS_REACH_PERSON_HOMES" | "NATIVE_UNPUBLISHED" | "PERSON_HOMES_UNREAD" | "%future added value";
export type IntegrationsReadQuery$variables = Record<PropertyKey, never>;
export type IntegrationsReadQuery$data = {
  readonly personIntegrations: ReadonlyArray<{
    readonly calls: {
      readonly __typename: "PersonIntegrationCallsAllowed";
      readonly allowed: boolean;
    } | {
      readonly __typename: "PersonIntegrationCallsRefused";
      readonly refusal: PersonIntegrationRefusal;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly connect: ReadonlyArray<PersonConnectMethod>;
    readonly displayName: string;
    readonly integrationId: string;
    readonly models: ReadonlyArray<string>;
  }>;
};
export type IntegrationsReadQuery = {
  response: IntegrationsReadQuery$data;
  variables: IntegrationsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "PersonIntegration",
    "kind": "LinkedField",
    "name": "personIntegrations",
    "plural": true,
    "selections": [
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
        "name": "displayName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "connect",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "models",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "calls",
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
                "name": "allowed",
                "storageKey": null
              }
            ],
            "type": "PersonIntegrationCallsAllowed",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "refusal",
                "storageKey": null
              }
            ],
            "type": "PersonIntegrationCallsRefused",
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
    "name": "IntegrationsReadQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "IntegrationsReadQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "e7b2d8ac4e43ee8e73ebd902e1b7cdd9",
    "id": "baa9e680f7f1f4002d2853ff71229d2dbd47d7fdf56b61e68cf1a2e1fc23a7c3",
    "metadata": {},
    "name": "IntegrationsReadQuery",
    "operationKind": "query",
    "text": "query IntegrationsReadQuery {\n  personIntegrations {\n    integrationId\n    displayName\n    connect\n    models\n    calls {\n      __typename\n      ... on PersonIntegrationCallsAllowed {\n        allowed\n      }\n      ... on PersonIntegrationCallsRefused {\n        refusal\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "2066e4b29caaf49c6842f3bc47f55065";

export default node;
