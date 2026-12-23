/**
 * @generated SignedSource<<c7ae04e065892092939badb59c0ea56c>>
 * @relayHash d0836c5323a0fc6d5b0ab03bb6ef7f9b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 3a328e06c36d6887e5d50bec955674060080a3ac547c6ab8dd7cd8fb473674b5

import { ConcreteRequest } from 'relay-runtime';
export type dashboardRuntimeConfigRawQuery$variables = {
  checkLoaded: boolean;
};
export type dashboardRuntimeConfigRawQuery$data = {
  readonly runtimeConfigRaw: {
    readonly matchesLoadedConfig?: boolean;
    readonly path: string;
    readonly sourceRevision: string;
    readonly sourceText: string;
  };
};
export type dashboardRuntimeConfigRawQuery = {
  response: dashboardRuntimeConfigRawQuery$data;
  variables: dashboardRuntimeConfigRawQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "checkLoaded"
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeConfigRaw",
    "kind": "LinkedField",
    "name": "runtimeConfigRaw",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "path",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "sourceRevision",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "sourceText",
        "storageKey": null
      },
      {
        "condition": "checkLoaded",
        "kind": "Condition",
        "passingValue": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "matchesLoadedConfig",
            "storageKey": null
          }
        ]
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "dashboardRuntimeConfigRawQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "dashboardRuntimeConfigRawQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "d0836c5323a0fc6d5b0ab03bb6ef7f9b",
    "id": "3a328e06c36d6887e5d50bec955674060080a3ac547c6ab8dd7cd8fb473674b5",
    "metadata": {},
    "name": "dashboardRuntimeConfigRawQuery",
    "operationKind": "query",
    "text": "query dashboardRuntimeConfigRawQuery(\n  $checkLoaded: Boolean!\n) {\n  runtimeConfigRaw {\n    path\n    sourceRevision\n    sourceText\n    matchesLoadedConfig @include(if: $checkLoaded)\n  }\n}\n"
  }
};
})();

(node as any).hash = "00b903b75a8dcd512b4cbd874763c6bd";

export default node;
