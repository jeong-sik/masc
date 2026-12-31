/**
 * @generated SignedSource<<bc7d63fbc79b8f67a1d1ac25c6959757>>
 * @relayHash 7e6dfca64ea5775c9a3dc7d591950f2d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID cf75f585df70c5b330c4e98bf7163ee7084b08074da82f6a0499836b187826ad

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PatchbayDockRefusalCode = "CABLE_NOT_FOUND" | "DUPLICATE_CABLE" | "INCOMPATIBLE_PAYLOAD_REFS" | "INVALID_LAYOUT" | "INVALID_PAIR" | "NO_COMPATIBLE_PORTS" | "OPERATOR_AUTHORITY_REQUIRED" | "OUTPUT_ONLY_TARGET" | "OUT_OF_BOUNDS" | "TURNLESS_CYCLE" | "%future added value";
export type PatchbayModuleTemplate = "ADDON" | "BOARD" | "GOAL" | "GROUP" | "KEEPER" | "PANEL" | "SCHEDULE" | "TOOL" | "UTILITY_GATE" | "UTILITY_SWITCH" | "%future added value";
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
export type PatchbayDockAnswerInput = {
  fieldId: string;
  flag?: boolean | null | undefined;
  items?: ReadonlyArray<string> | null | undefined;
  number?: number | null | undefined;
  text?: string | null | undefined;
};
export type PatchbayDockQuery$variables = {
  answers: ReadonlyArray<PatchbayDockAnswerInput>;
  patchId: string;
  subject: PatchbayDockSubjectInput;
  target: PatchbayDockTargetInput;
  toml: string;
};
export type PatchbayDockQuery$data = {
  readonly patchbayDock: {
    readonly __typename: "PatchValidationFailure";
    readonly reason: string;
  } | {
    readonly __typename: "PatchbayDockNeedsAnswers";
    readonly questions: ReadonlyArray<{
      readonly __typename: "PatchbayDockAuthorityQuestion";
      readonly detail: string;
      readonly fieldId: string;
      readonly prompt: string;
      readonly required: boolean;
    } | {
      readonly __typename: "PatchbayDockFlagQuestion";
      readonly defaultFlag: boolean;
      readonly fieldId: string;
      readonly prompt: string;
      readonly required: boolean;
    } | {
      readonly __typename: "PatchbayDockListQuestion";
      readonly defaultItems: ReadonlyArray<string>;
      readonly fieldId: string;
      readonly minItems: number;
      readonly prompt: string;
      readonly required: boolean;
    } | {
      readonly __typename: "PatchbayDockNumberQuestion";
      readonly defaultNumber: number;
      readonly fieldId: string;
      readonly minNumber: number;
      readonly prompt: string;
      readonly required: boolean;
    } | {
      readonly __typename: "PatchbayDockSelectQuestion";
      readonly defaultKey: string | null | undefined;
      readonly fieldId: string;
      readonly options: ReadonlyArray<{
        readonly key: string;
        readonly label: string;
      }>;
      readonly prompt: string;
      readonly required: boolean;
    } | {
      readonly __typename: "PatchbayDockTextQuestion";
      readonly fieldId: string;
      readonly placeholder: string;
      readonly prompt: string;
      readonly required: boolean;
      readonly slug: boolean;
      readonly suggestions: ReadonlyArray<string>;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
    readonly rejected: {
      readonly detail: string;
      readonly fieldId: string | null | undefined;
      readonly refusal: PatchbayDockRefusalCode | null | undefined;
    } | null | undefined;
  } | {
    readonly __typename: "PatchbayDockRefused";
    readonly code: PatchbayDockRefusalCode;
    readonly detail: string;
  } | {
    readonly __typename: "PatchbayDocked";
    readonly focusModule: string | null | undefined;
    readonly patch: {
      readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayPatch_patch">;
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayDockQuery = {
  response: PatchbayDockQuery$data;
  variables: PatchbayDockQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "answers"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "patchId"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "subject"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "target"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toml"
},
v5 = [
  {
    "kind": "Variable",
    "name": "answers",
    "variableName": "answers"
  },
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
    "name": "target",
    "variableName": "target"
  },
  {
    "kind": "Variable",
    "name": "toml",
    "variableName": "toml"
  }
],
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bayId",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cableId",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "order",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "instructions",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "gate",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "whenFilter",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "review",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v20 = [
  (v7/*:: as any*/),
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
      (v6/*:: as any*/),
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
      (v8/*:: as any*/),
      (v9/*:: as any*/),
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
          (v8/*:: as any*/),
          (v9/*:: as any*/),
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
              (v10/*:: as any*/),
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
          (v11/*:: as any*/),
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
      (v7/*:: as any*/),
      (v10/*:: as any*/),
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
          (v12/*:: as any*/),
          (v13/*:: as any*/),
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
      (v14/*:: as any*/),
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
          (v15/*:: as any*/)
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
      (v16/*:: as any*/),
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
      (v7/*:: as any*/),
      (v16/*:: as any*/),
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
      (v17/*:: as any*/),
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
      (v13/*:: as any*/)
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
      (v7/*:: as any*/),
      (v12/*:: as any*/),
      (v13/*:: as any*/)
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
      (v7/*:: as any*/),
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
      (v15/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "excludeActor",
        "storageKey": null
      },
      (v14/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "members",
        "storageKey": null
      },
      (v17/*:: as any*/),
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
              (v18/*:: as any*/),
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
                  (v19/*:: as any*/),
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
      (v11/*:: as any*/),
      (v19/*:: as any*/)
    ],
    "storageKey": null
  }
],
v21 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "focusModule",
  "storageKey": null
},
v22 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "fieldId",
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "prompt",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "required",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v26 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "questions",
      "plural": true,
      "selections": [
        (v6/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            (v22/*:: as any*/),
            (v23/*:: as any*/),
            (v24/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "placeholder",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "suggestions",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "slug",
              "storageKey": null
            }
          ],
          "type": "PatchbayDockTextQuestion",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v22/*:: as any*/),
            (v23/*:: as any*/),
            (v24/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "concreteType": "PatchbayDockOption",
              "kind": "LinkedField",
              "name": "options",
              "plural": true,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "key",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "label",
                  "storageKey": null
                }
              ],
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "defaultKey",
              "storageKey": null
            }
          ],
          "type": "PatchbayDockSelectQuestion",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v22/*:: as any*/),
            (v23/*:: as any*/),
            (v24/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "minNumber",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "defaultNumber",
              "storageKey": null
            }
          ],
          "type": "PatchbayDockNumberQuestion",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v22/*:: as any*/),
            (v23/*:: as any*/),
            (v24/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "minItems",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "defaultItems",
              "storageKey": null
            }
          ],
          "type": "PatchbayDockListQuestion",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v22/*:: as any*/),
            (v23/*:: as any*/),
            (v24/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "defaultFlag",
              "storageKey": null
            }
          ],
          "type": "PatchbayDockFlagQuestion",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v22/*:: as any*/),
            (v23/*:: as any*/),
            (v24/*:: as any*/),
            (v25/*:: as any*/)
          ],
          "type": "PatchbayDockAuthorityQuestion",
          "abstractKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "PatchbayDockRejected",
      "kind": "LinkedField",
      "name": "rejected",
      "plural": false,
      "selections": [
        (v22/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "refusal",
          "storageKey": null
        },
        (v25/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "PatchbayDockNeedsAnswers",
  "abstractKey": null
},
v27 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "code",
      "storageKey": null
    },
    (v25/*:: as any*/)
  ],
  "type": "PatchbayDockRefused",
  "abstractKey": null
},
v28 = {
  "kind": "InlineFragment",
  "selections": [
    (v18/*:: as any*/)
  ],
  "type": "PatchValidationFailure",
  "abstractKey": null
};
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
    "name": "PatchbayDockQuery",
    "selections": [
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "patchbayDock",
        "plural": false,
        "selections": [
          (v6/*:: as any*/),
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
                    "selections": (v20/*:: as any*/),
                    "args": null,
                    "argumentDefinitions": []
                  }
                ],
                "storageKey": null
              },
              (v21/*:: as any*/)
            ],
            "type": "PatchbayDocked",
            "abstractKey": null
          },
          (v26/*:: as any*/),
          (v27/*:: as any*/),
          (v28/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v4/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayDockQuery",
    "selections": [
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "patchbayDock",
        "plural": false,
        "selections": [
          (v6/*:: as any*/),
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
                "selections": (v20/*:: as any*/),
                "storageKey": null
              },
              (v21/*:: as any*/)
            ],
            "type": "PatchbayDocked",
            "abstractKey": null
          },
          (v26/*:: as any*/),
          (v27/*:: as any*/),
          (v28/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "7e6dfca64ea5775c9a3dc7d591950f2d",
    "id": "cf75f585df70c5b330c4e98bf7163ee7084b08074da82f6a0499836b187826ad",
    "metadata": {},
    "name": "PatchbayDockQuery",
    "operationKind": "query",
    "text": "query PatchbayDockQuery(\n  $patchId: String!\n  $toml: String!\n  $subject: PatchbayDockSubjectInput!\n  $target: PatchbayDockTargetInput!\n  $answers: [PatchbayDockAnswerInput!]!\n) {\n  patchbayDock(patchId: $patchId, toml: $toml, subject: $subject, target: $target, answers: $answers) {\n    __typename\n    ... on PatchbayDocked {\n      patch {\n        ...PatchbayRelayPatch_patch\n      }\n      focusModule\n    }\n    ... on PatchbayDockNeedsAnswers {\n      questions {\n        __typename\n        ... on PatchbayDockTextQuestion {\n          fieldId\n          prompt\n          required\n          placeholder\n          suggestions\n          slug\n        }\n        ... on PatchbayDockSelectQuestion {\n          fieldId\n          prompt\n          required\n          options {\n            key\n            label\n          }\n          defaultKey\n        }\n        ... on PatchbayDockNumberQuestion {\n          fieldId\n          prompt\n          required\n          minNumber\n          defaultNumber\n        }\n        ... on PatchbayDockListQuestion {\n          fieldId\n          prompt\n          required\n          minItems\n          defaultItems\n        }\n        ... on PatchbayDockFlagQuestion {\n          fieldId\n          prompt\n          required\n          defaultFlag\n        }\n        ... on PatchbayDockAuthorityQuestion {\n          fieldId\n          prompt\n          required\n          detail\n        }\n      }\n      rejected {\n        fieldId\n        refusal\n        detail\n      }\n    }\n    ... on PatchbayDockRefused {\n      code\n      detail\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n  }\n}\n\nfragment PatchbayRelayPatch_patch on PatchbayPatch {\n  id\n  revision\n  name\n  description\n  enabled\n  authority {\n    __typename\n    editable\n    deletable\n    ... on PatchbayOwnedPatch {\n      owner\n      mine\n    }\n  }\n  archetype\n  cover\n  mounted\n  bays {\n    bayId\n    title\n    modules\n  }\n  layout {\n    bays {\n      index\n      bayId\n      title\n      pinned\n      modules {\n        address\n        kind\n        slotIndex\n      }\n    }\n    cables {\n      cableId\n      geometry\n      fromBay\n      fromSlot\n      toBay\n      toSlot\n    }\n  }\n  toml\n  utilities {\n    id\n    kind\n    panelPreset\n    minAnswered\n    modelSeat {\n      order\n      instructions\n      webTools\n      maxOutputTokens\n      timeoutS\n    }\n    gate\n    branches {\n      branch\n      whenFilter\n    }\n  }\n  outsideText {\n    keeper\n    writers\n    ask\n  }\n  walks {\n    id\n    keeper\n    tools\n    memory\n    review\n    sites\n    runtime\n    instructions\n  }\n  judges {\n    id\n    order\n    instructions\n  }\n  cables {\n    id\n    fromJack\n    fromJackProduced\n    toJack\n    wake\n    whenFilter\n    excludeActor\n    gate\n    members\n    review\n    judge\n    lastSubjectKey\n    lastFiredAt\n    passage {\n      undelivered {\n        reason\n        lastAt\n      }\n      recentDeliveries {\n        startsAt\n        deliveredCount\n      }\n      waiting {\n        rowCount\n        oldestAt\n        turns {\n          keeperName\n          startedAt\n        }\n      }\n    }\n  }\n  selfRunningLoop {\n    patchId\n    cableId\n    keeperName\n  }\n}\n"
  }
};
})();

(node as any).hash = "58769af15cf0a8b912c8809d87782c2b";

export default node;
