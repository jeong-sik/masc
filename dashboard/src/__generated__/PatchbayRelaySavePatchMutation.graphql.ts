/**
 * @generated SignedSource<<9e99e4693099be28919f4273f1412996>>
 * @relayHash 7fb1b891aed6e83907854933e9e93a06
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 58f3f15c5db4a5d77aae6913368b3d8df517a92f01eb076b05b7b8a4e844872d

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PatchbayWalkLaw = "CONNECTOR_ANSWER_ELSEWHERE" | "CONNECTOR_ANSWER_TWICE" | "CONNECTOR_MESSAGE_ELSEWHERE" | "CONNECTOR_MESSAGE_TWICE" | "CONNECTOR_PATH_UNPAIRED" | "CONNECTOR_REPLY_OTHER_INPUT" | "CONNECTOR_REVIEWER_ELSEWHERE" | "CONNECTOR_TURN_OTHER_INPUT" | "DIGEST_ANSWER_ELSEWHERE" | "DIGEST_SENDS_OUTSIDE" | "DUPLICATE_WALK" | "HOST_NOT_OPERATOR" | "PRIVATE_ANSWER_ELSEWHERE" | "REVIEWER_HAS_REVIEW" | "REVIEWER_SENDS_OUTSIDE" | "REVIEWER_WIRED" | "REVIEW_MISSING" | "SITES_MISSING" | "TOOL_INPUT_ELSEWHERE" | "TOOL_INPUT_TWICE" | "TOOL_INPUT_UNJUDGED" | "TOOL_JUDGE_UNKNOWN" | "TOOL_RUN_OTHER_INPUT" | "UNKNOWN_WALK" | "%future added value";
export type PatchbayRelaySavePatchMutation$variables = {
  createOnly: boolean;
  expectedRevision?: string | null | undefined;
  id: string;
  toml: string;
};
export type PatchbayRelaySavePatchMutation$data = {
  readonly savePatch: {
    readonly __typename: "PatchAlreadyExists";
    readonly id: string;
  } | {
    readonly __typename: "PatchAuthorityDenied";
    readonly reason: string;
  } | {
    readonly __typename: "PatchRevisionConflict";
    readonly id: string;
  } | {
    readonly __typename: "PatchStorageFailure";
    readonly reason: string;
  } | {
    readonly __typename: "PatchValidationFailure";
    readonly reason: string;
  } | {
    readonly __typename: "PatchWalkLawFailure";
    readonly refusals: ReadonlyArray<{
      readonly keeper: string | null | undefined;
      readonly law: PatchbayWalkLaw;
      readonly walk: string | null | undefined;
    }>;
  } | {
    readonly __typename: "SavePatchSuccess";
    readonly patch: {
      readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayPatch_patch">;
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelaySavePatchMutation = {
  response: PatchbayRelaySavePatchMutation$data;
  variables: PatchbayRelaySavePatchMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "createOnly"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedRevision"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "id"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toml"
},
v4 = [
  {
    "kind": "Variable",
    "name": "createOnly",
    "variableName": "createOnly"
  },
  {
    "kind": "Variable",
    "name": "expectedRevision",
    "variableName": "expectedRevision"
  },
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "id"
  },
  {
    "kind": "Variable",
    "name": "toml",
    "variableName": "toml"
  }
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bayId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cableId",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "order",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "instructions",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "gate",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "whenFilter",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "review",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v19 = [
  (v6/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "revision",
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
    "name": "description",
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
    "concreteType": null,
    "kind": "LinkedField",
    "name": "authority",
    "plural": false,
    "selections": [
      (v5/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "editable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "deletable",
        "storageKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "owner",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "mine",
            "storageKey": null
          }
        ],
        "type": "PatchbayOwnedPatch",
        "abstractKey": null
      }
    ],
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
    "name": "cover",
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
    "concreteType": "PatchbayBayPin",
    "kind": "LinkedField",
    "name": "bays",
    "plural": true,
    "selections": [
      (v7/*:: as any*/),
      (v8/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "modules",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayRackLayout",
    "kind": "LinkedField",
    "name": "layout",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayStageBay",
        "kind": "LinkedField",
        "name": "bays",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "index",
            "storageKey": null
          },
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pinned",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayPlacedModule",
            "kind": "LinkedField",
            "name": "modules",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "address",
                "storageKey": null
              },
              (v9/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "slotIndex",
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
        "concreteType": "PatchbayRoutedCable",
        "kind": "LinkedField",
        "name": "cables",
        "plural": true,
        "selections": [
          (v10/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "geometry",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fromBay",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fromSlot",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "toBay",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "toSlot",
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
    "kind": "ScalarField",
    "name": "toml",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayUtility",
    "kind": "LinkedField",
    "name": "utilities",
    "plural": true,
    "selections": [
      (v6/*:: as any*/),
      (v9/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "panelPreset",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "minAnswered",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayModelSeat",
        "kind": "LinkedField",
        "name": "modelSeat",
        "plural": false,
        "selections": [
          (v11/*:: as any*/),
          (v12/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "webTools",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "maxOutputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "timeoutS",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      (v13/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbaySwitchBranch",
        "kind": "LinkedField",
        "name": "branches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "branch",
            "storageKey": null
          },
          (v14/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayOutsideTextRule",
    "kind": "LinkedField",
    "name": "outsideText",
    "plural": true,
    "selections": [
      (v15/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "writers",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "ask",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayWalk",
    "kind": "LinkedField",
    "name": "walks",
    "plural": true,
    "selections": [
      (v6/*:: as any*/),
      (v15/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "tools",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "memory",
        "storageKey": null
      },
      (v16/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "sites",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "runtime",
        "storageKey": null
      },
      (v12/*:: as any*/)
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayJudge",
    "kind": "LinkedField",
    "name": "judges",
    "plural": true,
    "selections": [
      (v6/*:: as any*/),
      (v11/*:: as any*/),
      (v12/*:: as any*/)
    ],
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
      (v6/*:: as any*/),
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
      (v14/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "excludeActor",
        "storageKey": null
      },
      (v13/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "members",
        "storageKey": null
      },
      (v16/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "judge",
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
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayCablePassage",
        "kind": "LinkedField",
        "name": "passage",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayUndelivered",
            "kind": "LinkedField",
            "name": "undelivered",
            "plural": true,
            "selections": [
              (v17/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCableDeliverySlot",
            "kind": "LinkedField",
            "name": "recentDeliveries",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "startsAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "deliveredCount",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCableWaiting",
            "kind": "LinkedField",
            "name": "waiting",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "rowCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "oldestAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayCableTurn",
                "kind": "LinkedField",
                "name": "turns",
                "plural": true,
                "selections": [
                  (v18/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "startedAt",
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
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayLoopStep",
    "kind": "LinkedField",
    "name": "selfRunningLoop",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "patchId",
        "storageKey": null
      },
      (v10/*:: as any*/),
      (v18/*:: as any*/)
    ],
    "storageKey": null
  }
],
v20 = [
  (v6/*:: as any*/)
],
v21 = {
  "kind": "InlineFragment",
  "selections": (v20/*:: as any*/),
  "type": "PatchAlreadyExists",
  "abstractKey": null
},
v22 = {
  "kind": "InlineFragment",
  "selections": (v20/*:: as any*/),
  "type": "PatchRevisionConflict",
  "abstractKey": null
},
v23 = [
  (v17/*:: as any*/)
],
v24 = {
  "kind": "InlineFragment",
  "selections": (v23/*:: as any*/),
  "type": "PatchValidationFailure",
  "abstractKey": null
},
v25 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "PatchbayWalkRefusal",
      "kind": "LinkedField",
      "name": "refusals",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "law",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "walk",
          "storageKey": null
        },
        (v15/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "PatchWalkLawFailure",
  "abstractKey": null
},
v26 = {
  "kind": "InlineFragment",
  "selections": (v23/*:: as any*/),
  "type": "PatchAuthorityDenied",
  "abstractKey": null
},
v27 = {
  "kind": "InlineFragment",
  "selections": (v23/*:: as any*/),
  "type": "PatchStorageFailure",
  "abstractKey": null
};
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
    "name": "PatchbayRelaySavePatchMutation",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "savePatch",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayPatch",
                "kind": "LinkedField",
                "name": "patch",
                "plural": false,
                "selections": [
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "PatchbayRelayPatch_patch",
                    "selections": (v19/*:: as any*/),
                    "args": null,
                    "argumentDefinitions": []
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "SavePatchSuccess",
            "abstractKey": null
          },
          (v21/*:: as any*/),
          (v22/*:: as any*/),
          (v24/*:: as any*/),
          (v25/*:: as any*/),
          (v26/*:: as any*/),
          (v27/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayRelaySavePatchMutation",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "savePatch",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayPatch",
                "kind": "LinkedField",
                "name": "patch",
                "plural": false,
                "selections": (v19/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SavePatchSuccess",
            "abstractKey": null
          },
          (v21/*:: as any*/),
          (v22/*:: as any*/),
          (v24/*:: as any*/),
          (v25/*:: as any*/),
          (v26/*:: as any*/),
          (v27/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "7fb1b891aed6e83907854933e9e93a06",
    "id": "58f3f15c5db4a5d77aae6913368b3d8df517a92f01eb076b05b7b8a4e844872d",
    "metadata": {},
    "name": "PatchbayRelaySavePatchMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelaySavePatchMutation(\n  $id: String!\n  $toml: String!\n  $createOnly: Boolean!\n  $expectedRevision: String\n) {\n  savePatch(id: $id, toml: $toml, createOnly: $createOnly, expectedRevision: $expectedRevision) {\n    __typename\n    ... on SavePatchSuccess {\n      patch {\n        ...PatchbayRelayPatch_patch\n      }\n    }\n    ... on PatchAlreadyExists {\n      id\n    }\n    ... on PatchRevisionConflict {\n      id\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n    ... on PatchWalkLawFailure {\n      refusals {\n        law\n        walk\n        keeper\n      }\n    }\n    ... on PatchAuthorityDenied {\n      reason\n    }\n    ... on PatchStorageFailure {\n      reason\n    }\n  }\n}\n\nfragment PatchbayRelayPatch_patch on PatchbayPatch {\n  id\n  revision\n  name\n  description\n  enabled\n  authority {\n    __typename\n    editable\n    deletable\n    ... on PatchbayOwnedPatch {\n      owner\n      mine\n    }\n  }\n  archetype\n  cover\n  mounted\n  bays {\n    bayId\n    title\n    modules\n  }\n  layout {\n    bays {\n      index\n      bayId\n      title\n      pinned\n      modules {\n        address\n        kind\n        slotIndex\n      }\n    }\n    cables {\n      cableId\n      geometry\n      fromBay\n      fromSlot\n      toBay\n      toSlot\n    }\n  }\n  toml\n  utilities {\n    id\n    kind\n    panelPreset\n    minAnswered\n    modelSeat {\n      order\n      instructions\n      webTools\n      maxOutputTokens\n      timeoutS\n    }\n    gate\n    branches {\n      branch\n      whenFilter\n    }\n  }\n  outsideText {\n    keeper\n    writers\n    ask\n  }\n  walks {\n    id\n    keeper\n    tools\n    memory\n    review\n    sites\n    runtime\n    instructions\n  }\n  judges {\n    id\n    order\n    instructions\n  }\n  cables {\n    id\n    fromJack\n    fromJackProduced\n    toJack\n    wake\n    whenFilter\n    excludeActor\n    gate\n    members\n    review\n    judge\n    lastSubjectKey\n    lastFiredAt\n    passage {\n      undelivered {\n        reason\n        lastAt\n      }\n      recentDeliveries {\n        startsAt\n        deliveredCount\n      }\n      waiting {\n        rowCount\n        oldestAt\n        turns {\n          keeperName\n          startedAt\n        }\n      }\n    }\n  }\n  selfRunningLoop {\n    patchId\n    cableId\n    keeperName\n  }\n}\n"
  }
};
})();

(node as any).hash = "fa97f3f71a417ce008f499732d5b8db8";

export default node;
