/**
 * @generated SignedSource<<8a00837ac01092a9f2ee2c3342fa7bab>>
 * @relayHash c53eacbe58bf6e8b5aabc68ce83b4a9c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID c1100917d8bb9bd32a9b639bf6624fde7782d7893d4d8ce34461be28ffd52251

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageEntriesQuery$variables = {
  directory?: ReadonlyArray<string> | null | undefined;
  keeperName: string;
  storage: string;
};
export type SharedStorageEntriesQuery$data = {
  readonly sharedStorageEntries: {
    readonly directories: ReadonlyArray<string>;
    readonly directory: ReadonlyArray<string>;
    readonly files: ReadonlyArray<{
      readonly bytes: number;
      readonly name: string;
    }>;
    readonly storage: string;
    readonly unavailable: ReadonlyArray<string>;
  };
};
export type SharedStorageEntriesQuery = {
  response: SharedStorageEntriesQuery$data;
  variables: SharedStorageEntriesQuery$variables;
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
        "name": "storage",
        "variableName": "storage"
      }
    ],
    "concreteType": "SharedStorageDirectoryListing",
    "kind": "LinkedField",
    "name": "sharedStorageEntries",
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
        "name": "directories",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SharedStorageFileEntry",
        "kind": "LinkedField",
        "name": "files",
        "plural": true,
        "selections": [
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
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unavailable",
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
    "name": "SharedStorageEntriesQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "SharedStorageEntriesQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "c53eacbe58bf6e8b5aabc68ce83b4a9c",
    "id": "c1100917d8bb9bd32a9b639bf6624fde7782d7893d4d8ce34461be28ffd52251",
    "metadata": {},
    "name": "SharedStorageEntriesQuery",
    "operationKind": "query",
    "text": "query SharedStorageEntriesQuery(\n  $directory: [String!]\n  $keeperName: String!\n  $storage: String!\n) {\n  sharedStorageEntries(directory: $directory, keeperName: $keeperName, storage: $storage) {\n    storage\n    directory\n    directories\n    files {\n      name\n      bytes\n    }\n    unavailable\n  }\n}\n"
  }
};
})();

(node as any).hash = "670e12792e7d17b22694e7bb0de498f9";

export default node;
