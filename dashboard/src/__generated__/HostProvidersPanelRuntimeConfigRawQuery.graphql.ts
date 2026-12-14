/**
 * @generated SignedSource<<0b869b456150da461621564616c38ef3>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type HostProvidersPanelRuntimeConfigRawQuery$variables = Record<PropertyKey, never>;
export type HostProvidersPanelRuntimeConfigRawQuery$data = {
  readonly runtimeConfigRaw: {
    readonly sourceRevision: string;
  };
};
export type HostProvidersPanelRuntimeConfigRawQuery = {
  response: HostProvidersPanelRuntimeConfigRawQuery$data;
  variables: HostProvidersPanelRuntimeConfigRawQuery$variables;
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
        "name": "sourceRevision",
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
    "name": "HostProvidersPanelRuntimeConfigRawQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "HostProvidersPanelRuntimeConfigRawQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "6a2a27485512c8c20ac134a35da24ae1",
    "id": null,
    "metadata": {},
    "name": "HostProvidersPanelRuntimeConfigRawQuery",
    "operationKind": "query",
    "text": "query HostProvidersPanelRuntimeConfigRawQuery {\n  runtimeConfigRaw {\n    sourceRevision\n  }\n}\n"
  }
};
})();

(node as any).hash = "9edb75951342a86da8051f693533bd83";

export default node;
