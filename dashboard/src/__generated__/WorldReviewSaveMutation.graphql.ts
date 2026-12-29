/**
 * @generated SignedSource<<f3868be312f2393252b02f00ea1f2bb6>>
 * @relayHash 8aa37d8f0af8ccd197ebc463e59f0150
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d0831fbc1b34f2e4b21badd75d4e35120b56352ea32508e5943babc9e1301698

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryReviewDecision = "CHECKED" | "LATER" | "UNREVIEWED" | "%future added value";
export type WorldMemoryReviewOutcome = "CONFLICT" | "SAVED" | "STALE" | "UNAVAILABLE" | "UNCERTAIN" | "%future added value";
export type WorldMemoryReviewScope = "CURRENT" | "HISTORY" | "%future added value";
export type WorldReviewSaveMutation$variables = {
  decision: WorldMemoryReviewDecision;
  expectedChangeId?: string | null | undefined;
  scope: WorldMemoryReviewScope;
  seq: number;
  version: string;
};
export type WorldReviewSaveMutation$data = {
  readonly saveWorldMemoryReview: {
    readonly outcome: WorldMemoryReviewOutcome;
    readonly review: {
      readonly changeId: string | null | undefined;
      readonly decision: WorldMemoryReviewDecision;
      readonly generation: number;
      readonly seq: number;
      readonly version: string;
    } | null | undefined;
  };
};
export type WorldReviewSaveMutation = {
  response: WorldReviewSaveMutation$data;
  variables: WorldReviewSaveMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "decision"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedChangeId"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "scope"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "seq"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "version"
},
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "decision",
        "variableName": "decision"
      },
      {
        "kind": "Variable",
        "name": "expectedChangeId",
        "variableName": "expectedChangeId"
      },
      {
        "kind": "Variable",
        "name": "scope",
        "variableName": "scope"
      },
      {
        "kind": "Variable",
        "name": "seq",
        "variableName": "seq"
      },
      {
        "kind": "Variable",
        "name": "version",
        "variableName": "version"
      }
    ],
    "concreteType": "WorldMemoryReviewResult",
    "kind": "LinkedField",
    "name": "saveWorldMemoryReview",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "outcome",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryReview",
        "kind": "LinkedField",
        "name": "review",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "seq",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "version",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "decision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "generation",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "changeId",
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "WorldReviewSaveMutation",
    "selections": (v5/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "WorldReviewSaveMutation",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "8aa37d8f0af8ccd197ebc463e59f0150",
    "id": "d0831fbc1b34f2e4b21badd75d4e35120b56352ea32508e5943babc9e1301698",
    "metadata": {},
    "name": "WorldReviewSaveMutation",
    "operationKind": "mutation",
    "text": "mutation WorldReviewSaveMutation(\n  $scope: WorldMemoryReviewScope!\n  $seq: Int!\n  $version: String!\n  $decision: WorldMemoryReviewDecision!\n  $expectedChangeId: String\n) {\n  saveWorldMemoryReview(scope: $scope, seq: $seq, version: $version, decision: $decision, expectedChangeId: $expectedChangeId) {\n    outcome\n    review {\n      seq\n      version\n      decision\n      generation\n      changeId\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "0251c491131950853b42490cd9c6cb0b";

export default node;
