/**
 * @generated SignedSource<<eca507a8ecb9a26ea29628dbc7f7454f>>
 * @relayHash 11afb04c5dc4ed8c0cb495f40132ebc3
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 19ffe2540fccd2ab47550a5bf642ca03b6b0c7ad4d15c1a84c15c237bdd9bcac

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PatchbayWalkLaw = "CONNECTOR_ANSWER_ELSEWHERE" | "CONNECTOR_ANSWER_TWICE" | "CONNECTOR_MESSAGE_ELSEWHERE" | "CONNECTOR_MESSAGE_TWICE" | "CONNECTOR_PATH_UNPAIRED" | "CONNECTOR_REPLY_OTHER_INPUT" | "CONNECTOR_REVIEWER_ELSEWHERE" | "CONNECTOR_TURN_OTHER_INPUT" | "DIGEST_ANSWER_ELSEWHERE" | "DIGEST_SENDS_OUTSIDE" | "DUPLICATE_WALK" | "HOST_NOT_OPERATOR" | "REVIEWER_HAS_REVIEW" | "REVIEWER_SENDS_OUTSIDE" | "REVIEWER_WIRED" | "REVIEW_MISSING" | "UNKNOWN_WALK" | "%future added value";
export type PatchbayRelaySavePatchMutation$variables = {
  createOnly: boolean;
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
  "name": "id"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toml"
},
v3 = [
  {
    "kind": "Variable",
    "name": "createOnly",
    "variableName": "createOnly"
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
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bayId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cableId",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "gate",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "whenFilter",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "review",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v15 = [
  (v5/*:: as any*/),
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
      (v4/*:: as any*/)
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
      (v6/*:: as any*/),
      (v7/*:: as any*/),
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
          (v6/*:: as any*/),
          (v7/*:: as any*/),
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
              (v8/*:: as any*/),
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
          (v9/*:: as any*/),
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
      (v5/*:: as any*/),
      (v8/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "fusionPreset",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "fusionMember",
        "storageKey": null
      },
      (v10/*:: as any*/),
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
          (v11/*:: as any*/)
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
      (v12/*:: as any*/),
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
      (v5/*:: as any*/),
      (v12/*:: as any*/),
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
      (v13/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "instructions",
        "storageKey": null
      }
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
      (v5/*:: as any*/),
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
      (v11/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "excludeActor",
        "storageKey": null
      },
      (v10/*:: as any*/),
      (v13/*:: as any*/),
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
              (v14/*:: as any*/),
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
      (v9/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "keeperName",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
],
v16 = {
  "kind": "InlineFragment",
  "selections": [
    (v5/*:: as any*/)
  ],
  "type": "PatchAlreadyExists",
  "abstractKey": null
},
v17 = [
  (v14/*:: as any*/)
],
v18 = {
  "kind": "InlineFragment",
  "selections": (v17/*:: as any*/),
  "type": "PatchValidationFailure",
  "abstractKey": null
},
v19 = {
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
        (v12/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "PatchWalkLawFailure",
  "abstractKey": null
},
v20 = {
  "kind": "InlineFragment",
  "selections": (v17/*:: as any*/),
  "type": "PatchAuthorityDenied",
  "abstractKey": null
},
v21 = {
  "kind": "InlineFragment",
  "selections": (v17/*:: as any*/),
  "type": "PatchStorageFailure",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayRelaySavePatchMutation",
    "selections": [
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "savePatch",
        "plural": false,
        "selections": [
          (v4/*:: as any*/),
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
                    "selections": (v15/*:: as any*/),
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
          (v16/*:: as any*/),
          (v18/*:: as any*/),
          (v19/*:: as any*/),
          (v20/*:: as any*/),
          (v21/*:: as any*/)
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
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayRelaySavePatchMutation",
    "selections": [
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "savePatch",
        "plural": false,
        "selections": [
          (v4/*:: as any*/),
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
                "selections": (v15/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SavePatchSuccess",
            "abstractKey": null
          },
          (v16/*:: as any*/),
          (v18/*:: as any*/),
          (v19/*:: as any*/),
          (v20/*:: as any*/),
          (v21/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "11afb04c5dc4ed8c0cb495f40132ebc3",
    "id": "19ffe2540fccd2ab47550a5bf642ca03b6b0c7ad4d15c1a84c15c237bdd9bcac",
    "metadata": {},
    "name": "PatchbayRelaySavePatchMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelaySavePatchMutation(\n  $id: String!\n  $toml: String!\n  $createOnly: Boolean!\n) {\n  savePatch(id: $id, toml: $toml, createOnly: $createOnly) {\n    __typename\n    ... on SavePatchSuccess {\n      patch {\n        ...PatchbayRelayPatch_patch\n      }\n    }\n    ... on PatchAlreadyExists {\n      id\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n    ... on PatchWalkLawFailure {\n      refusals {\n        law\n        walk\n        keeper\n      }\n    }\n    ... on PatchAuthorityDenied {\n      reason\n    }\n    ... on PatchStorageFailure {\n      reason\n    }\n  }\n}\n\nfragment PatchbayRelayPatch_patch on PatchbayPatch {\n  id\n  name\n  description\n  enabled\n  authority {\n    __typename\n  }\n  archetype\n  cover\n  mounted\n  bays {\n    bayId\n    title\n    modules\n  }\n  layout {\n    bays {\n      index\n      bayId\n      title\n      pinned\n      modules {\n        address\n        kind\n        slotIndex\n      }\n    }\n    cables {\n      cableId\n      geometry\n      fromBay\n      fromSlot\n      toBay\n      toSlot\n    }\n  }\n  toml\n  utilities {\n    id\n    kind\n    fusionPreset\n    fusionMember\n    gate\n    branches {\n      branch\n      whenFilter\n    }\n  }\n  outsideText {\n    keeper\n    writers\n    ask\n  }\n  walks {\n    id\n    keeper\n    tools\n    memory\n    review\n    instructions\n  }\n  cables {\n    id\n    fromJack\n    fromJackProduced\n    toJack\n    wake\n    whenFilter\n    excludeActor\n    gate\n    review\n    lastSubjectKey\n    lastFiredAt\n    passage {\n      undelivered {\n        reason\n        lastAt\n      }\n      waiting {\n        rowCount\n        oldestAt\n      }\n    }\n  }\n  selfRunningLoop {\n    patchId\n    cableId\n    keeperName\n  }\n}\n"
  }
};
})();

(node as any).hash = "138fe8c18ffc50e27662ffe0c8626889";

export default node;
