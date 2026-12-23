/**
 * @generated SignedSource<<ea7cbf4ad60561042155e9b084a7defd>>
 * @relayHash cc5361e7f29a16ad2b12262e148ce999
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b01caac848cfed00549aa5f7e9526ee54a4589f82936d17d1a94b6fdabfe0c67

import { ConcreteRequest } from 'relay-runtime';
export type PresetsPanelListingQuery$variables = Record<PropertyKey, never>;
export type PresetsPanelListingQuery$data = {
  readonly presets: {
    readonly presets: ReadonlyArray<{
      readonly assignmentCount: number;
      readonly createdAt: string;
      readonly description: string;
      readonly keepers: ReadonlyArray<string>;
      readonly laneCount: number;
      readonly name: string;
      readonly overrideCount: number;
      readonly overrideKeys: ReadonlyArray<string>;
    }>;
    readonly unreadable: ReadonlyArray<{
      readonly name: string;
      readonly reason: string;
    }>;
  };
};
export type PresetsPanelListingQuery = {
  response: PresetsPanelListingQuery$data;
  variables: PresetsPanelListingQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "PresetsListing",
    "kind": "LinkedField",
    "name": "presets",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "PresetManifest",
        "kind": "LinkedField",
        "name": "presets",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "description",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "createdAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "overrideCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "overrideKeys",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keepers",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "assignmentCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "laneCount",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PresetUnreadable",
        "kind": "LinkedField",
        "name": "unreadable",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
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
    "name": "PresetsPanelListingQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PresetsPanelListingQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "cc5361e7f29a16ad2b12262e148ce999",
    "id": "b01caac848cfed00549aa5f7e9526ee54a4589f82936d17d1a94b6fdabfe0c67",
    "metadata": {},
    "name": "PresetsPanelListingQuery",
    "operationKind": "query",
    "text": "query PresetsPanelListingQuery {\n  presets {\n    presets {\n      name\n      description\n      createdAt\n      overrideCount\n      overrideKeys\n      keepers\n      assignmentCount\n      laneCount\n    }\n    unreadable {\n      name\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "49c9e6721f0c7406d2d04390f36f1283";

export default node;
