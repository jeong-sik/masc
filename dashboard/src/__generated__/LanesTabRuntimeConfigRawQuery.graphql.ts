/**
 * @generated SignedSource<<49033b65236761730a74d39f6bd35162>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type LanesTabRuntimeConfigRawQuery$variables = Record<PropertyKey, never>;
export type LanesTabRuntimeConfigRawQuery$data = {
  readonly runtimeConfigRaw: {
    readonly path: string;
    readonly sourceRevision: string;
    readonly sourceText: string;
  };
};
export type LanesTabRuntimeConfigRawQuery = {
  response: LanesTabRuntimeConfigRawQuery$data;
  variables: LanesTabRuntimeConfigRawQuery$variables;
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
    "name": "LanesTabRuntimeConfigRawQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "LanesTabRuntimeConfigRawQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "bda3da3c3f0ce01b576b3efe7648d8c5",
    "id": null,
    "metadata": {},
    "name": "LanesTabRuntimeConfigRawQuery",
    "operationKind": "query",
    "text": "query LanesTabRuntimeConfigRawQuery {\n  runtimeConfigRaw {\n    path\n    sourceRevision\n    sourceText\n  }\n}\n"
  }
};
})();

(node as any).hash = "4bef0fd3b4a4391e2c5ba5c9cecc4a68";

export default node;
