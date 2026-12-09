/**
 * @generated SignedSource<<e323f2423b2e78fde71e341b9b118278>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "%future added value";
export type LanesPatchLinksQuery$variables = Record<PropertyKey, never>;
export type LanesPatchLinksQuery$data = {
  readonly patchbay: {
    readonly aiCoverAvailable: boolean;
    readonly patches: ReadonlyArray<{
      readonly archetype: PatchbayLaneArchetype | null | undefined;
      readonly cables: ReadonlyArray<{
        readonly fromJack: string;
        readonly fromJackProduced: boolean;
        readonly id: string;
        readonly lastFiredAt: number | null | undefined;
        readonly lastSubjectKey: string | null | undefined;
        readonly toJack: string;
        readonly wake: PatchbayWakeMode;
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
    readonly state: {
      readonly __typename: "PatchbayStateAbsent";
      readonly absent: boolean;
    } | {
      readonly __typename: "PatchbayStateLoaded";
      readonly loaded: boolean;
    } | {
      readonly __typename: "PatchbayStateMalformed";
      readonly detail: string;
    } | {
      readonly __typename: "PatchbayStateUnreadable";
      readonly detail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type LanesPatchLinksQuery = {
  response: LanesPatchLinksQuery$data;
  variables: LanesPatchLinksQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v2 = [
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
          (v0/*:: as any*/),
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
              (v0/*:: as any*/),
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
                "name": "fromJackProduced",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "toJack",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "wake",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastSubjectKey",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastFiredAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "state",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "absent",
                "storageKey": null
              }
            ],
            "type": "PatchbayStateAbsent",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "loaded",
                "storageKey": null
              }
            ],
            "type": "PatchbayStateLoaded",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v1/*:: as any*/),
            "type": "PatchbayStateMalformed",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v1/*:: as any*/),
            "type": "PatchbayStateUnreadable",
            "abstractKey": null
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
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "LanesPatchLinksQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "e9f52ac720f04f55c93fa528707fc3b8",
    "id": null,
    "metadata": {},
    "name": "LanesPatchLinksQuery",
    "operationKind": "query",
    "text": "query LanesPatchLinksQuery {\n  patchbay {\n    aiCoverAvailable\n    refusedPatches {\n      idOrFile\n      reason\n    }\n    patches {\n      id\n      name\n      enabled\n      archetype\n      mounted\n      cables {\n        id\n        fromJack\n        fromJackProduced\n        toJack\n        wake\n        lastSubjectKey\n        lastFiredAt\n      }\n    }\n    state {\n      __typename\n      ... on PatchbayStateAbsent {\n        absent\n      }\n      ... on PatchbayStateLoaded {\n        loaded\n      }\n      ... on PatchbayStateMalformed {\n        detail\n      }\n      ... on PatchbayStateUnreadable {\n        detail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "05c6446e522f53470bd39ae099008d7f";

export default node;
