/**
 * @generated SignedSource<<4fde512c8779417fb36ef8b9b1043e79>>
 * @relayHash 1569a2432454dc4537528d908b6cd435
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 73e3049426825eff236b4af6afe3f73b01b73f7a158e38096bb5edf5e8619cee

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
    "id": "73e3049426825eff236b4af6afe3f73b01b73f7a158e38096bb5edf5e8619cee",
    "metadata": {},
    "name": "PersonalKeepersWireListQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "70cf3017dc4dd7a0a7a9e9c7fffb9c7a";

export default node;
