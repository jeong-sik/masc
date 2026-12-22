/**
 * @generated SignedSource<<6e0a38b90e836239ae5178e91e714ff4>>
 * @relayHash 4068cf5833519cb8215b4b14e18aa4e6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 777bb0ab1c21a22b8f893a6525efd5c2d89742ab189fd018f026296535bf7f51

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayDockRefusalCode = "CABLE_NOT_FOUND" | "DUPLICATE_CABLE" | "INCOMPATIBLE_PAYLOAD_REFS" | "INVALID_LAYOUT" | "INVALID_PAIR" | "NO_COMPATIBLE_PORTS" | "OPERATOR_AUTHORITY_REQUIRED" | "OUTPUT_ONLY_TARGET" | "OUT_OF_BOUNDS" | "TURNLESS_CYCLE" | "%future added value";
export type PatchbayModuleTemplate = "ADDON" | "BOARD" | "FUSION" | "GOAL" | "GROUP" | "KEEPER" | "SCHEDULE" | "TOOL" | "UTILITY_GATE" | "UTILITY_SWITCH" | "%future added value";
export type PatchbayDockSubjectInput = {
  cableFromCard?: string | null | undefined;
  cableFromJack?: string | null | undefined;
  module?: string | null | undefined;
  template?: PatchbayModuleTemplate | null | undefined;
};
export type PatchbayDockTargetInput = {
  bayGap?: number | null | undefined;
  baySlot?: PatchbayDockBaySlotInput | null | undefined;
  cableSplice?: string | null | undefined;
  inCard?: string | null | undefined;
  inJack?: string | null | undefined;
};
export type PatchbayDockBaySlotInput = {
  bayIndex: number;
  slotIndex: number;
};
export type PatchbayDockTargetsQuery$variables = {
  patchId: string;
  subject: PatchbayDockSubjectInput;
  targets: ReadonlyArray<PatchbayDockTargetInput>;
  toml: string;
};
export type PatchbayDockTargetsQuery$data = {
  readonly patchbayDockTargets: {
    readonly __typename: "PatchValidationFailure";
    readonly reason: string;
  } | {
    readonly __typename: "PatchbayDockTargets";
    readonly checks: ReadonlyArray<{
      readonly detail: string | null | undefined;
      readonly refusal: PatchbayDockRefusalCode | null | undefined;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayDockTargetsQuery = {
  response: PatchbayDockTargetsQuery$data;
  variables: PatchbayDockTargetsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "patchId"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "subject"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "targets"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toml"
},
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "patchId",
        "variableName": "patchId"
      },
      {
        "kind": "Variable",
        "name": "subject",
        "variableName": "subject"
      },
      {
        "kind": "Variable",
        "name": "targets",
        "variableName": "targets"
      },
      {
        "kind": "Variable",
        "name": "toml",
        "variableName": "toml"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "patchbayDockTargets",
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
            "concreteType": "PatchbayDockTargetCheck",
            "kind": "LinkedField",
            "name": "checks",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "refusal",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "detail",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "PatchbayDockTargets",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "type": "PatchValidationFailure",
        "abstractKey": null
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
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayDockTargetsQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayDockTargetsQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "4068cf5833519cb8215b4b14e18aa4e6",
    "id": "777bb0ab1c21a22b8f893a6525efd5c2d89742ab189fd018f026296535bf7f51",
    "metadata": {},
    "name": "PatchbayDockTargetsQuery",
    "operationKind": "query",
    "text": "query PatchbayDockTargetsQuery(\n  $patchId: String!\n  $toml: String!\n  $subject: PatchbayDockSubjectInput!\n  $targets: [PatchbayDockTargetInput!]!\n) {\n  patchbayDockTargets(patchId: $patchId, toml: $toml, subject: $subject, targets: $targets) {\n    __typename\n    ... on PatchbayDockTargets {\n      checks {\n        refusal\n        detail\n      }\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d60f99cfbd9fd81626ed5b0597550a63";

export default node;
