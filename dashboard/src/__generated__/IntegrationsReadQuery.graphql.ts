/**
 * @generated SignedSource<<1db2863246518b937f56345aa211c671>>
 * @relayHash 945823c83ffee3da26f5059d3017abb7
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 83963aea8ac2ff41f5bf1f6638407aa3b71d95ad57a8648db97dd781fc762ed9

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
    readonly models: ReadonlyArray<{
      readonly efforts: ReadonlyArray<string> | null | undefined;
      readonly model: string;
      readonly thinkingSwitch: boolean;
    }>;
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
        "concreteType": "PersonModel",
        "kind": "LinkedField",
        "name": "models",
        "plural": true,
        "selections": [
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
            "name": "efforts",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "thinkingSwitch",
            "storageKey": null
          }
        ],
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
    "cacheID": "945823c83ffee3da26f5059d3017abb7",
    "id": "83963aea8ac2ff41f5bf1f6638407aa3b71d95ad57a8648db97dd781fc762ed9",
    "metadata": {},
    "name": "IntegrationsReadQuery",
    "operationKind": "query",
    "text": "query IntegrationsReadQuery {\n  personIntegrations {\n    integrationId\n    displayName\n    connect\n    models {\n      model\n      efforts\n      thinkingSwitch\n    }\n    calls {\n      __typename\n      ... on PersonIntegrationCallsAllowed {\n        allowed\n      }\n      ... on PersonIntegrationCallsRefused {\n        refusal\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6cc36d8fbca00a9ef9332d6f477d94eb";

export default node;
