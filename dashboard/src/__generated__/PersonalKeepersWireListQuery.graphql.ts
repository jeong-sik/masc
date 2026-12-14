/**
 * @generated SignedSource<<5d68333d2b659c5a74033bdc225dcd96>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PersonalKeeperReaders = "OWNER_ONLY" | "SHARED_POOL" | "%future added value";
export type PersonalKeepersWireListQuery$variables = Record<PropertyKey, never>;
export type PersonalKeepersWireListQuery$data = {
  readonly personalKeepers: ReadonlyArray<{
    readonly engineName: string;
    readonly keeperId: string;
    readonly readers: PersonalKeeperReaders;
    readonly runtimeId: string | null | undefined;
  }>;
};
export type PersonalKeepersWireListQuery = {
  response: PersonalKeepersWireListQuery$data;
  variables: PersonalKeepersWireListQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "PersonalKeeper",
    "kind": "LinkedField",
    "name": "personalKeepers",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "keeperId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "engineName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "runtimeId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "readers",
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
    "name": "PersonalKeepersWireListQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PersonalKeepersWireListQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "1569a2432454dc4537528d908b6cd435",
    "id": null,
    "metadata": {},
    "name": "PersonalKeepersWireListQuery",
    "operationKind": "query",
    "text": "query PersonalKeepersWireListQuery {\n  personalKeepers {\n    keeperId\n    engineName\n    runtimeId\n    readers\n  }\n}\n"
  }
};
})();

(node as any).hash = "70cf3017dc4dd7a0a7a9e9c7fffb9c7a";

export default node;
