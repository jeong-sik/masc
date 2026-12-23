/**
 * @generated SignedSource<<0baac1bf18f17e10868c28e66b32ad8f>>
 * @relayHash 3c4b912d79508a014ff6c1c2238ba737
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID df38a583ec1f3ee6caaeb1908eb41555650ec5fbb31b003b8a5a5e2be6e7ced9

import { ConcreteRequest } from 'relay-runtime';
export type dashboardRuntimeConfigRawQuery$variables = Record<PropertyKey, never>;
export type dashboardRuntimeConfigRawQuery$data = {
  readonly runtimeConfigRaw: {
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
    "name": "dashboardRuntimeConfigRawQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "dashboardRuntimeConfigRawQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "3c4b912d79508a014ff6c1c2238ba737",
    "id": "df38a583ec1f3ee6caaeb1908eb41555650ec5fbb31b003b8a5a5e2be6e7ced9",
    "metadata": {},
    "name": "dashboardRuntimeConfigRawQuery",
    "operationKind": "query",
    "text": "query dashboardRuntimeConfigRawQuery {\n  runtimeConfigRaw {\n    path\n    sourceRevision\n    sourceText\n  }\n}\n"
  }
};
})();

(node as any).hash = "4e409852006f2c95c1427e96633dde89";

export default node;
