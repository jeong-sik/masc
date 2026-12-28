/**
 * @generated SignedSource<<74e81481a4eb64c3cd9ca338baac9ad5>>
 * @relayHash 1fb8def0e99cebaad5fa124f4966d0be
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 35d2f3ea2c3ee9de7d3d312dc2e469c31bc4dcf7535a503fc7677c75bc079f86

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryEdgeKind = "CONTRADICTS" | "REFINES" | "SUPERSEDES" | "%future added value";
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type PulseDataWorldMemoryQuery$variables = Record<PropertyKey, never>;
export type PulseDataWorldMemoryQuery$data = {
  readonly worldMemory: {
    readonly claims: ReadonlyArray<{
      readonly claimId: string;
    }>;
    readonly digest: {
      readonly wikiCount: number;
    } | null | undefined;
    readonly edges: ReadonlyArray<{
      readonly kind: WorldMemoryEdgeKind;
    }>;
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
            "name": "wikiCount",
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
        "concreteType": "WorldMemoryEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "kind",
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
    "cacheID": "1fb8def0e99cebaad5fa124f4966d0be",
    "id": "35d2f3ea2c3ee9de7d3d312dc2e469c31bc4dcf7535a503fc7677c75bc079f86",
    "metadata": {},
    "name": "PulseDataWorldMemoryQuery",
    "operationKind": "query",
    "text": "query PulseDataWorldMemoryQuery {\n  worldMemory {\n    state\n    digest {\n      wikiCount\n    }\n    claims {\n      claimId\n    }\n    edges {\n      kind\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "1f6593650328df1022e6a223a1da6a5f";

export default node;
