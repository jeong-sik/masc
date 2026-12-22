/**
 * @generated SignedSource<<72b972b57d39098dc534fe8aa9c2cd20>>
 * @relayHash 9ca3987aea11d3b392751e4ced601536
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 253e0ca0c21b935db3c5834979d8522bda9aec8205cd3a5f705fe862f71a299a

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageFileQuery$variables = {
  directory?: ReadonlyArray<string> | null | undefined;
  keeperName: string;
  name: string;
  storage: string;
};
export type SharedStorageFileQuery$data = {
  readonly sharedStorageFile: {
    readonly binary: boolean;
    readonly bytes: number;
    readonly content: string | null | undefined;
    readonly directory: ReadonlyArray<string>;
    readonly name: string;
    readonly sha256: string;
    readonly storage: string;
  };
};
export type SharedStorageFileQuery = {
  response: SharedStorageFileQuery$data;
  variables: SharedStorageFileQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "directory"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeperName"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "name"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "storage"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "directory",
        "variableName": "directory"
      },
      {
        "kind": "Variable",
        "name": "keeperName",
        "variableName": "keeperName"
      },
      {
        "kind": "Variable",
        "name": "name",
        "variableName": "name"
      },
      {
        "kind": "Variable",
        "name": "storage",
        "variableName": "storage"
      }
    ],
    "concreteType": "SharedStorageFileRead",
    "kind": "LinkedField",
    "name": "sharedStorageFile",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "storage",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "directory",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "name",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "bytes",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "sha256",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "binary",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "content",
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
    "name": "SharedStorageFileQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "SharedStorageFileQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "9ca3987aea11d3b392751e4ced601536",
    "id": "253e0ca0c21b935db3c5834979d8522bda9aec8205cd3a5f705fe862f71a299a",
    "metadata": {},
    "name": "SharedStorageFileQuery",
    "operationKind": "query",
    "text": "query SharedStorageFileQuery(\n  $directory: [String!]\n  $keeperName: String!\n  $name: String!\n  $storage: String!\n) {\n  sharedStorageFile(directory: $directory, keeperName: $keeperName, name: $name, storage: $storage) {\n    storage\n    directory\n    name\n    bytes\n    sha256\n    binary\n    content\n  }\n}\n"
  }
};
})();

(node as any).hash = "129b6ba50070157fd93cd8fcf6efc7d2";

export default node;
