/**
 * @generated SignedSource<<d10804d7a8e8b9075c1592d08128c475>>
 * @relayHash 54fd71528b2d685e1458092f5095d76c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 431aad9c76b0d58af3d7eeb5d0a396abf5396cab8579e8dd62c67f94dfca03ba

import { ConcreteRequest } from 'relay-runtime';
export type HarnessSubmissionQuery$variables = {
  key: string;
};
export type HarnessSubmissionQuery$data = {
  readonly harnessCorrections: {
    readonly submittedNote: string | null | undefined;
  };
};
export type HarnessSubmissionQuery = {
  response: HarnessSubmissionQuery$data;
  variables: HarnessSubmissionQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "key"
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "HarnessCorrections",
    "kind": "LinkedField",
    "name": "harnessCorrections",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": [
          {
            "kind": "Variable",
            "name": "notesHash",
            "variableName": "key"
          }
        ],
        "kind": "ScalarField",
        "name": "submittedNote",
        "storageKey": null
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
    "name": "HarnessSubmissionQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "HarnessSubmissionQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "54fd71528b2d685e1458092f5095d76c",
    "id": "431aad9c76b0d58af3d7eeb5d0a396abf5396cab8579e8dd62c67f94dfca03ba",
    "metadata": {},
    "name": "HarnessSubmissionQuery",
    "operationKind": "query",
    "text": "query HarnessSubmissionQuery(\n  $key: String!\n) {\n  harnessCorrections {\n    submittedNote(notesHash: $key)\n  }\n}\n"
  }
};
})();

(node as any).hash = "d8cab92a48abee2509032f33800f2d6f";

export default node;
