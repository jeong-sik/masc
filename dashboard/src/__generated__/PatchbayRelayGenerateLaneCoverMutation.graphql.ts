/**
 * @generated SignedSource<<f058de99bc5345a7cd1032fec8b20b7d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type PatchbayRelayGenerateLaneCoverMutation$variables = {
  archetype?: PatchbayLaneArchetype | null | undefined;
  title: string;
  topic?: string | null | undefined;
};
export type PatchbayRelayGenerateLaneCoverMutation$data = {
  readonly generateLaneCover: {
    readonly __typename: "GenerateLaneCoverSuccess";
    readonly coverUrl: string;
    readonly runtimeId: string;
  } | {
    readonly __typename: "LaneCoverGeneratorUnavailable";
    readonly reason: string;
  } | {
    readonly __typename: "LaneCoverValidationFailure";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelayGenerateLaneCoverMutation = {
  response: PatchbayRelayGenerateLaneCoverMutation$data;
  variables: PatchbayRelayGenerateLaneCoverMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "archetype"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "title"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "topic"
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "archetype",
        "variableName": "archetype"
      },
      {
        "kind": "Variable",
        "name": "title",
        "variableName": "title"
      },
      {
        "kind": "Variable",
        "name": "topic",
        "variableName": "topic"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "generateLaneCover",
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
            "name": "coverUrl",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "runtimeId",
            "storageKey": null
          }
        ],
        "type": "GenerateLaneCoverSuccess",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "LaneCoverGeneratorUnavailable",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "LaneCoverValidationFailure",
        "abstractKey": null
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
    "name": "PatchbayRelayGenerateLaneCoverMutation",
    "selections": (v2/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayRelayGenerateLaneCoverMutation",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "4a700033fed54bd8b7ede6095633d9ef",
    "id": null,
    "metadata": {},
    "name": "PatchbayRelayGenerateLaneCoverMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayGenerateLaneCoverMutation(\n  $archetype: PatchbayLaneArchetype\n  $title: String!\n  $topic: String\n) {\n  generateLaneCover(archetype: $archetype, title: $title, topic: $topic) {\n    __typename\n    ... on GenerateLaneCoverSuccess {\n      coverUrl\n      runtimeId\n    }\n    ... on LaneCoverGeneratorUnavailable {\n      reason\n    }\n    ... on LaneCoverValidationFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "de1996fb175e68ce4d50c6249e6d5945";

export default node;
