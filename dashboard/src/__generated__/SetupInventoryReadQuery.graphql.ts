/**
 * @generated SignedSource<<f228f933e6e33b3c8775db5c9d6f1e3c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type SetupAccountUnreadCause = "ENVIRONMENT_CREDENTIAL" | "INVALID_EMAIL" | "NOT_REPORTED" | "SOURCE_UNAVAILABLE" | "SOURCE_UNRECOGNIZED" | "%future added value";
export type SetupCredentialKind = "ENV" | "FILE" | "INLINE" | "NONE" | "%future added value";
export type SetupIntegrationOrigin = "AGENT_CORE_CATALOG" | "MASC_INTEGRATION" | "RUNTIME_CONFIG" | "%future added value";
export type SetupSupport = "EXISTING_BINDING" | "NEW_CONNECTION" | "UNSUPPORTED" | "%future added value";
export type SetupInventoryReadQuery$variables = Record<PropertyKey, never>;
export type SetupInventoryReadQuery$data = {
  readonly setupInventory: {
    readonly accountEmails: ReadonlyArray<{
      readonly account: {
        readonly __typename: "SetupAccountNotRead";
        readonly cause: SetupAccountUnreadCause;
      } | {
        readonly __typename: "SetupAccountRead";
        readonly email: string;
        readonly plan: ReadonlyArray<string>;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly integrationId: string;
    }>;
    readonly defaultRuntimeId: string | null | undefined;
    readonly integrations: ReadonlyArray<{
      readonly apiKeyWritable: boolean;
      readonly configuredRuntimeIds: ReadonlyArray<string>;
      readonly credentialKind: SetupCredentialKind | null | undefined;
      readonly displayName: string;
      readonly enabled: boolean | null | undefined;
      readonly httpCatalogModelsAvailable: boolean;
      readonly integrationId: string;
      readonly origin: SetupIntegrationOrigin;
      readonly protocol: string | null | undefined;
      readonly setupSupport: SetupSupport;
    }>;
  };
};
export type SetupInventoryReadQuery = {
  response: SetupInventoryReadQuery$data;
  variables: SetupInventoryReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "SetupInventory",
    "kind": "LinkedField",
    "name": "setupInventory",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultRuntimeId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SetupIntegration",
        "kind": "LinkedField",
        "name": "integrations",
        "plural": true,
        "selections": [
          {
            "alias": "integrationId",
            "args": null,
            "kind": "ScalarField",
            "name": "id",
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
            "name": "protocol",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "origin",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "setupSupport",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "enabled",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "credentialKind",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "configuredRuntimeIds",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "apiKeyWritable",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "httpCatalogModelsAvailable",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SetupAccountEmail",
        "kind": "LinkedField",
        "name": "accountEmails",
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
            "concreteType": null,
            "kind": "LinkedField",
            "name": "account",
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
                    "name": "email",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "plan",
                    "storageKey": null
                  }
                ],
                "type": "SetupAccountRead",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "cause",
                    "storageKey": null
                  }
                ],
                "type": "SetupAccountNotRead",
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
    "name": "SetupInventoryReadQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "SetupInventoryReadQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "57b60726d95433c561cc10ac8458c046",
    "id": null,
    "metadata": {},
    "name": "SetupInventoryReadQuery",
    "operationKind": "query",
    "text": "query SetupInventoryReadQuery {\n  setupInventory {\n    defaultRuntimeId\n    integrations {\n      integrationId: id\n      displayName\n      protocol\n      origin\n      setupSupport\n      enabled\n      credentialKind\n      configuredRuntimeIds\n      apiKeyWritable\n      httpCatalogModelsAvailable\n    }\n    accountEmails {\n      integrationId\n      account {\n        __typename\n        ... on SetupAccountRead {\n          email\n          plan\n        }\n        ... on SetupAccountNotRead {\n          cause\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7b936d498b781506792302e577334979";

export default node;
