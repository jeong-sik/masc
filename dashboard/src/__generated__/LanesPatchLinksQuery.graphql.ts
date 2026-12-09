/**
 * @generated SignedSource<<415befae6f466362613fe06b92592a9a>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type LanesPatchLinksQuery$variables = Record<PropertyKey, never>;
export type LanesPatchLinksQuery$data = {
  readonly patchbay: {
    readonly aiCoverAvailable: boolean;
    readonly patches: ReadonlyArray<{
      readonly archetype: PatchbayLaneArchetype | null | undefined;
      readonly cables: ReadonlyArray<{
        readonly fromJack: string;
        readonly toJack: string;
      }>;
      readonly enabled: boolean;
      readonly id: string;
      readonly mounted: ReadonlyArray<string>;
      readonly name: string;
    }>;
    readonly refusedPatches: ReadonlyArray<{
      readonly idOrFile: string;
      readonly reason: string;
    }>;
  };
};
export type LanesPatchLinksQuery = {
  response: LanesPatchLinksQuery$data;
  variables: LanesPatchLinksQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbaySnapshot",
    "kind": "LinkedField",
    "name": "patchbay",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "aiCoverAvailable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayRefusedFile",
        "kind": "LinkedField",
        "name": "refusedPatches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "idOrFile",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayPatch",
        "kind": "LinkedField",
        "name": "patches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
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
            "name": "enabled",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "archetype",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "mounted",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCable",
            "kind": "LinkedField",
            "name": "cables",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "fromJack",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "toJack",
                "storageKey": null
              }
            ],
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
    "name": "LanesPatchLinksQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "LanesPatchLinksQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "f0b50299014f27e4dda355ccdba97498",
    "id": null,
    "metadata": {},
    "name": "LanesPatchLinksQuery",
    "operationKind": "query",
    "text": "query LanesPatchLinksQuery {\n  patchbay {\n    aiCoverAvailable\n    refusedPatches {\n      idOrFile\n      reason\n    }\n    patches {\n      id\n      name\n      enabled\n      archetype\n      mounted\n      cables {\n        fromJack\n        toJack\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "5b623fdeb25d50235d24f51f6d36080f";

export default node;
