/**
 * @generated SignedSource<<7c29d6af5e9a7b5dd645723514088fa2>>
 * @relayHash e2a7c3417a67c807986f9820e2195392
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 9bb5e3d365db57671bfd3f1fcdf881c4b8af594d15589807b71f8ab49b74d732

import { ConcreteRequest } from 'relay-runtime';
export type ModelBilling = "API_KEY" | "LOCAL" | "SUBSCRIPTION" | "%future added value";
export type ModelConnectBy = "ADDRESS" | "KEY" | "LOGIN" | "OPEN" | "TERMINAL" | "%future added value";
export type ModelFoundSource = "ENVIRONMENT" | "KEPT_LOGIN" | "LOCAL_SERVER" | "OWN_LOGIN" | "%future added value";
export type connectionsReadQuery$variables = Record<PropertyKey, never>;
export type connectionsReadQuery$data = {
  readonly modelConnections: {
    readonly found: ReadonlyArray<{
      readonly keptLogin: string | null | undefined;
      readonly label: string;
      readonly login: string | null | undefined;
      readonly sameLoginAs: ReadonlyArray<string>;
      readonly service: string;
      readonly source: ModelFoundSource;
      readonly variable: string | null | undefined;
    }>;
    readonly services: ReadonlyArray<{
      readonly billing: ModelBilling;
      readonly by: ModelConnectBy;
      readonly command: string | null | undefined;
      readonly connected: number;
      readonly installed: boolean | null | undefined;
      readonly label: string;
      readonly misdirectedAccounts: ReadonlyArray<string>;
      readonly offers: ReadonlyArray<{
        readonly described: boolean;
        readonly efforts: ReadonlyArray<string> | null | undefined;
        readonly makesImages: boolean | null | undefined;
        readonly model: string;
        readonly takesImages: boolean | null | undefined;
        readonly takesTools: boolean;
        readonly thinkingSwitch: boolean;
        readonly window: number | null | undefined;
      }>;
      readonly page: string | null | undefined;
      readonly service: string | null | undefined;
      readonly suggested: {
        readonly effort: string | null | undefined;
        readonly model: string;
      } | null | undefined;
      readonly takesAnother: boolean;
    }>;
  };
};
export type connectionsReadQuery = {
  response: connectionsReadQuery$data;
  variables: connectionsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "service",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "label",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "model",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "ModelConnections",
    "kind": "LinkedField",
    "name": "modelConnections",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelFoundAccount",
        "kind": "LinkedField",
        "name": "found",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "source",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keptLogin",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "variable",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "login",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sameLoginAs",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelConnectableService",
        "kind": "LinkedField",
        "name": "services",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "billing",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "by",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "command",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "installed",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "misdirectedAccounts",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "page",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "connected",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "takesAnother",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelSuggestion",
            "kind": "LinkedField",
            "name": "suggested",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "effort",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelOffer",
            "kind": "LinkedField",
            "name": "offers",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "window",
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
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "takesTools",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "takesImages",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "makesImages",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "described",
                "storageKey": null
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
    "name": "connectionsReadQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "connectionsReadQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "e2a7c3417a67c807986f9820e2195392",
    "id": "9bb5e3d365db57671bfd3f1fcdf881c4b8af594d15589807b71f8ab49b74d732",
    "metadata": {},
    "name": "connectionsReadQuery",
    "operationKind": "query",
    "text": "query connectionsReadQuery {\n  modelConnections {\n    found {\n      service\n      label\n      source\n      keptLogin\n      variable\n      login\n      sameLoginAs\n    }\n    services {\n      service\n      label\n      billing\n      by\n      command\n      installed\n      misdirectedAccounts\n      page\n      connected\n      takesAnother\n      suggested {\n        model\n        effort\n      }\n      offers {\n        model\n        window\n        efforts\n        thinkingSwitch\n        takesTools\n        takesImages\n        makesImages\n        described\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9a3bd76e30b953260541b3151961967c";

export default node;
