/**
 * @generated SignedSource<<0bb4be9f59395420c4211e390aa0c148>>
 * @relayHash bf15f0065a4f39ef24cca864ab2d0334
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b92b84482a4a2cd30594a72e05d1dcbac00c9ef6f766db98e14b77d42a10d3a7

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type PulseDataWorldMemoryQuery$variables = Record<PropertyKey, never>;
export type PulseDataWorldMemoryQuery$data = {
  readonly worldMemory: {
    readonly claims: ReadonlyArray<{
      readonly claimId: string;
    }>;
    readonly conflicts: ReadonlyArray<{
      readonly fromFactId: string;
    }>;
    readonly digest: {
      readonly artifactCount: number;
      readonly text: string;
      readonly wikiCount: number;
    } | null | undefined;
    readonly state: WorldMemoryState;
  };
};
export type PulseDataWorldMemoryQuery = {
  response: PulseDataWorldMemoryQuery$data;
  variables: PulseDataWorldMemoryQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorldMemory",
    "kind": "LinkedField",
    "name": "worldMemory",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "state",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryDigest",
        "kind": "LinkedField",
        "name": "digest",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "text",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "wikiCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "artifactCount",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryClaim",
        "kind": "LinkedField",
        "name": "claims",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "claimId",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryConflict",
        "kind": "LinkedField",
        "name": "conflicts",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fromFactId",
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
    "name": "PulseDataWorldMemoryQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseDataWorldMemoryQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "id": "b92b84482a4a2cd30594a72e05d1dcbac00c9ef6f766db98e14b77d42a10d3a7",
    "metadata": {},
    "name": "PulseDataWorldMemoryQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "2e4a7ae753a9e51fd4c61b3229ba3576";

export default node;
