/**
 * @generated SignedSource<<1b3e85707c1f4cf5e2165b7eef4b3285>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PatchbayToolCategory = "AGENT" | "BOARD" | "CODE" | "CONTROL" | "EXTERNAL" | "GOAL" | "INLINE" | "KEEPER" | "KEEPER_TASK" | "MCP" | "MISC" | "OPERATOR" | "PLAN" | "RUN" | "RUNTIME" | "SCHEDULE" | "STATE" | "TASK" | "TIMELINE" | "TOOL" | "WIKI" | "%future added value";
export type PatchbayUnresolvedStatus = "INVALID_REFERENCE" | "MISSING_GROUP" | "UNREADABLE_GROUP" | "%future added value";
export type PatchbayRelayQuery$variables = Record<PropertyKey, never>;
export type PatchbayRelayQuery$data = {
  readonly patchbay: {
    readonly aiCoverAvailable: boolean;
    readonly availableAddons: ReadonlyArray<{
      readonly actions: ReadonlyArray<string>;
      readonly enabled: boolean;
      readonly inPorts: ReadonlyArray<string>;
      readonly installationId: string;
      readonly outJacks: ReadonlyArray<{
        readonly jack: string;
        readonly produced: boolean;
      }>;
      readonly outPorts: ReadonlyArray<string>;
      readonly outputs: ReadonlyArray<string>;
      readonly runId: string;
      readonly title: string;
    }>;
    readonly availableTools: ReadonlyArray<{
      readonly category: PatchbayToolCategory;
      readonly outPorts: ReadonlyArray<string>;
      readonly toolName: string;
    }>;
    readonly configuredKeeperNames: ReadonlyArray<string>;
    readonly goalThroughput: {
      readonly linkedGoalIds: ReadonlyArray<string>;
    };
    readonly groups: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayGroup_group">;
    }>;
    readonly outJacks: ReadonlyArray<{
      readonly jack: string;
      readonly produced: boolean;
    }>;
    readonly patches: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayPatch_patch">;
    }>;
    readonly refusedGroups: ReadonlyArray<{
      readonly detail: string;
      readonly idOrFile: string;
      readonly reason: string;
    }>;
    readonly refusedPatches: ReadonlyArray<{
      readonly detail: string;
      readonly idOrFile: string;
      readonly reason: string;
    }>;
    readonly refusedTemplates: ReadonlyArray<{
      readonly detail: string;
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
    readonly templates: ReadonlyArray<{
      readonly patch: {
        readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayPatch_patch">;
      };
      readonly templateId: string;
    }>;
    readonly unresolvedKeepers: ReadonlyArray<{
      readonly detail: string | null | undefined;
      readonly keeperName: string;
      readonly rawGroup: string;
      readonly status: PatchbayUnresolvedStatus;
    }>;
  };
};
export type PatchbayRelayQuery = {
  response: PatchbayRelayQuery$data;
  variables: PatchbayRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "description",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "subjectKey",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "wake",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "excludeActor",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cableId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayOutJack",
  "kind": "LinkedField",
  "name": "outJacks",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "jack",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "produced",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v9 = [
  (v0/*:: as any*/),
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "instructions",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "goals",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayGroupMember",
    "kind": "LinkedField",
    "name": "members",
    "plural": true,
    "selections": [
      (v1/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "inboxDepth",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayInboxItem",
    "kind": "LinkedField",
    "name": "inboxItems",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "itemId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "eventId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "source",
        "storageKey": null
      },
      (v4/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "fact",
        "storageKey": null
      },
      (v5/*:: as any*/),
      (v6/*:: as any*/),
      (v7/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "patchId",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  (v8/*:: as any*/)
],
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v11 = [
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
  },
  (v10/*:: as any*/)
],
v12 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayRefusedFile",
  "kind": "LinkedField",
  "name": "refusedGroups",
  "plural": true,
  "selections": (v11/*:: as any*/),
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayUnresolvedKeeper",
  "kind": "LinkedField",
  "name": "unresolvedKeepers",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "keeperName",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "rawGroup",
      "storageKey": null
    },
    (v3/*:: as any*/),
    (v10/*:: as any*/)
  ],
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "enabled",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bayId",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "gate",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "whenFilter",
  "storageKey": null
},
v20 = [
  (v0/*:: as any*/),
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  (v14/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "operatorAuthority",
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
      (v15/*:: as any*/),
      (v16/*:: as any*/),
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
          (v15/*:: as any*/),
          (v16/*:: as any*/),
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
              (v17/*:: as any*/),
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
          (v7/*:: as any*/),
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
      (v0/*:: as any*/),
      (v17/*:: as any*/),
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
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "slots",
        "storageKey": null
      },
      (v18/*:: as any*/),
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
          (v19/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayJoinProgress",
        "kind": "LinkedField",
        "name": "joinProgress",
        "plural": true,
        "selections": [
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "arrived",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "total",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "arrivedSlots",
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
      (v5/*:: as any*/),
      (v19/*:: as any*/),
      (v6/*:: as any*/),
      (v18/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "lastDigest",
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
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayInsert",
    "kind": "LinkedField",
    "name": "inserts",
    "plural": true,
    "selections": [
      (v0/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "targetScope",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "point",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "handlerAddon",
        "storageKey": null
      },
      (v18/*:: as any*/)
    ],
    "storageKey": null
  }
],
v21 = [
  {
    "kind": "InlineDataFragmentSpread",
    "name": "PatchbayRelayPatch_patch",
    "selections": (v20/*:: as any*/),
    "args": null,
    "argumentDefinitions": ([]/*:: as any*/)
  }
],
v22 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayRefusedFile",
  "kind": "LinkedField",
  "name": "refusedPatches",
  "plural": true,
  "selections": (v11/*:: as any*/),
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "templateId",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayRefusedFile",
  "kind": "LinkedField",
  "name": "refusedTemplates",
  "plural": true,
  "selections": (v11/*:: as any*/),
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outPorts",
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayToolPort",
  "kind": "LinkedField",
  "name": "availableTools",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "toolName",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "category",
      "storageKey": null
    },
    (v25/*:: as any*/)
  ],
  "storageKey": null
},
v27 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayAddonPort",
  "kind": "LinkedField",
  "name": "availableAddons",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "runId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "installationId",
      "storageKey": null
    },
    (v14/*:: as any*/),
    (v16/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "outputs",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "actions",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "inPorts",
      "storageKey": null
    },
    (v25/*:: as any*/),
    (v8/*:: as any*/)
  ],
  "storageKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayGoalThroughput",
  "kind": "LinkedField",
  "name": "goalThroughput",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "linkedGoalIds",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v29 = [
  (v10/*:: as any*/)
],
v30 = {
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
      "selections": (v29/*:: as any*/),
      "type": "PatchbayStateMalformed",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v29/*:: as any*/),
      "type": "PatchbayStateUnreadable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v31 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "configuredKeeperNames",
  "storageKey": null
},
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "aiCoverAvailable",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayRelayQuery",
    "selections": [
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
            "concreteType": "PatchbayGroup",
            "kind": "LinkedField",
            "name": "groups",
            "plural": true,
            "selections": [
              {
                "kind": "InlineDataFragmentSpread",
                "name": "PatchbayRelayGroup_group",
                "selections": (v9/*:: as any*/),
                "args": null,
                "argumentDefinitions": []
              }
            ],
            "storageKey": null
          },
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayPatch",
            "kind": "LinkedField",
            "name": "patches",
            "plural": true,
            "selections": (v21/*:: as any*/),
            "storageKey": null
          },
          (v22/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayTemplate",
            "kind": "LinkedField",
            "name": "templates",
            "plural": true,
            "selections": [
              (v23/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayPatch",
                "kind": "LinkedField",
                "name": "patch",
                "plural": false,
                "selections": (v21/*:: as any*/),
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          (v24/*:: as any*/),
          (v26/*:: as any*/),
          (v27/*:: as any*/),
          (v8/*:: as any*/),
          (v28/*:: as any*/),
          (v30/*:: as any*/),
          (v31/*:: as any*/),
          (v32/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PatchbayRelayQuery",
    "selections": [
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
            "concreteType": "PatchbayGroup",
            "kind": "LinkedField",
            "name": "groups",
            "plural": true,
            "selections": (v9/*:: as any*/),
            "storageKey": null
          },
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayPatch",
            "kind": "LinkedField",
            "name": "patches",
            "plural": true,
            "selections": (v20/*:: as any*/),
            "storageKey": null
          },
          (v22/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayTemplate",
            "kind": "LinkedField",
            "name": "templates",
            "plural": true,
            "selections": [
              (v23/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayPatch",
                "kind": "LinkedField",
                "name": "patch",
                "plural": false,
                "selections": (v20/*:: as any*/),
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          (v24/*:: as any*/),
          (v26/*:: as any*/),
          (v27/*:: as any*/),
          (v8/*:: as any*/),
          (v28/*:: as any*/),
          (v30/*:: as any*/),
          (v31/*:: as any*/),
          (v32/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "7cde1c2afdc25c4fdde507256293d1d1",
    "id": null,
    "metadata": {},
    "name": "PatchbayRelayQuery",
    "operationKind": "query",
    "text": "query PatchbayRelayQuery {\n  patchbay {\n    groups {\n      ...PatchbayRelayGroup_group\n    }\n    refusedGroups {\n      idOrFile\n      reason\n      detail\n    }\n    unresolvedKeepers {\n      keeperName\n      rawGroup\n      status\n      detail\n    }\n    patches {\n      ...PatchbayRelayPatch_patch\n    }\n    refusedPatches {\n      idOrFile\n      reason\n      detail\n    }\n    templates {\n      templateId\n      patch {\n        ...PatchbayRelayPatch_patch\n      }\n    }\n    refusedTemplates {\n      idOrFile\n      reason\n      detail\n    }\n    availableTools {\n      toolName\n      category\n      outPorts\n    }\n    availableAddons {\n      runId\n      installationId\n      enabled\n      title\n      outputs\n      actions\n      inPorts\n      outPorts\n      outJacks {\n        jack\n        produced\n      }\n    }\n    outJacks {\n      jack\n      produced\n    }\n    goalThroughput {\n      linkedGoalIds\n    }\n    state {\n      __typename\n      ... on PatchbayStateAbsent {\n        absent\n      }\n      ... on PatchbayStateLoaded {\n        loaded\n      }\n      ... on PatchbayStateMalformed {\n        detail\n      }\n      ... on PatchbayStateUnreadable {\n        detail\n      }\n    }\n    configuredKeeperNames\n    aiCoverAvailable\n  }\n}\n\nfragment PatchbayRelayGroup_group on PatchbayGroup {\n  id\n  name\n  description\n  instructions\n  goals\n  members {\n    name\n    status\n  }\n  inboxDepth\n  inboxItems {\n    itemId\n    eventId\n    source\n    subjectKey\n    fact\n    wake\n    excludeActor\n    cableId\n    patchId\n  }\n  outJacks {\n    jack\n    produced\n  }\n}\n\nfragment PatchbayRelayPatch_patch on PatchbayPatch {\n  id\n  name\n  description\n  enabled\n  operatorAuthority\n  archetype\n  cover\n  mounted\n  bays {\n    bayId\n    title\n    modules\n  }\n  layout {\n    bays {\n      index\n      bayId\n      title\n      pinned\n      modules {\n        address\n        kind\n        slotIndex\n      }\n    }\n    cables {\n      cableId\n      geometry\n      fromBay\n      fromSlot\n      toBay\n      toSlot\n    }\n  }\n  toml\n  utilities {\n    id\n    kind\n    fusionPreset\n    fusionMember\n    slots\n    gate\n    branches {\n      branch\n      whenFilter\n    }\n    joinProgress {\n      subjectKey\n      arrived\n      total\n      arrivedSlots\n    }\n  }\n  cables {\n    id\n    fromJack\n    fromJackProduced\n    toJack\n    wake\n    whenFilter\n    excludeActor\n    gate\n    lastDigest\n    lastSubjectKey\n    lastFiredAt\n  }\n  inserts {\n    id\n    targetScope\n    point\n    handlerAddon\n    gate\n  }\n}\n"
  }
};
})();

(node as any).hash = "e46f71913765875d432105d203f3f9ff";

export default node;
