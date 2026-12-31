/**
 * @generated SignedSource<<a0e2f25cc4374e399e2649bf95c8dd4b>>
 * @relayHash a1042d33505c74f799fc579173d9b643
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 0ecb4e1c3a0018a47433dc4df02c287388c2498925bde41a826bbcf9d1499491

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PatchbayExampleInput = "APPROVAL" | "CHECK" | "FIXED" | "GOAL" | "MEMBER" | "MEMBER_APPROVAL" | "TASK" | "VERDICT" | "WORK" | "%future added value";
export type PatchbayLocalOutput = "PANEL_ALL" | "PANEL_DEGRADED" | "PANEL_SETTLED" | "WALK_ANSWERED" | "WALK_BLOCKED" | "WALK_FAILED" | "%future added value";
export type PatchbayShutGuestPathReason = "NOT_VOUCHED" | "NOT_WIRED" | "TURNED_OFF" | "WRITER_FILTERED" | "%future added value";
export type PatchbaySignalFilter = "GOAL_ID" | "TOOL_NAME" | "VERDICT_APPROVED" | "VERDICT_REJECTED" | "%future added value";
export type PatchbaySignalReference = "ADDON_OUTPUT" | "BOARD_POST" | "CHECK" | "EXACT_REQUEST" | "GOAL" | "PANEL_RUN" | "SCHEDULE_OCCURRENCE" | "TASK" | "VERIFICATION" | "WALK_RESULT" | "%future added value";
export type PatchbayTemplateCategory = "OPERATIONS" | "PIPELINE" | "STARTER" | "TOOLS_ADDONS" | "%future added value";
export type PatchbayTemplateOutputBinding = "CHOSEN_INSTALLATION" | "%future added value";
export type PatchbayToolCategory = "AGENT" | "BOARD" | "CODE" | "CONTROL" | "EXTERNAL" | "GOAL" | "INLINE" | "KEEPER" | "KEEPER_TASK" | "MCP" | "MISC" | "OPERATOR" | "PLAN" | "RUN" | "SCHEDULE" | "STATE" | "TASK" | "TIMELINE" | "TOOL" | "WIKI" | "%future added value";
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
    readonly localSignals: ReadonlyArray<{
      readonly output: PatchbayLocalOutput;
      readonly signalCases: ReadonlyArray<{
        readonly canNameActor: boolean;
        readonly filters: ReadonlyArray<PatchbaySignalFilter>;
        readonly references: ReadonlyArray<PatchbaySignalReference>;
      }>;
    }>;
    readonly outJacks: ReadonlyArray<{
      readonly exampleInput: PatchbayExampleInput | null | undefined;
      readonly jack: string;
      readonly produced: boolean;
      readonly signalCases: ReadonlyArray<{
        readonly canNameActor: boolean;
        readonly filters: ReadonlyArray<PatchbaySignalFilter>;
        readonly references: ReadonlyArray<PatchbaySignalReference>;
      }>;
    }>;
    readonly outsideTextEffects: ReadonlyArray<string>;
    readonly outsideTextProblems: ReadonlyArray<string>;
    readonly outsideTextReadable: boolean;
    readonly outsideTextWriters: ReadonlyArray<string>;
    readonly passageRecord: {
      readonly oldestAt: number | null | undefined;
      readonly readError: string | null | undefined;
      readonly unreadQueues: ReadonlyArray<string>;
      readonly unreadableLineCount: number | null | undefined;
    };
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
    readonly shutGuestPaths: ReadonlyArray<{
      readonly keeperName: string;
      readonly patchId: string | null | undefined;
      readonly reason: PatchbayShutGuestPathReason;
    }>;
    readonly templates: ReadonlyArray<{
      readonly card: {
        readonly category: PatchbayTemplateCategory;
        readonly order: number;
        readonly outputBinding: PatchbayTemplateOutputBinding | null | undefined;
        readonly shortLabel: string;
        readonly summary: string;
      } | null | undefined;
      readonly groups: ReadonlyArray<{
        readonly checks: ReadonlyArray<{
          readonly argv: ReadonlyArray<string>;
          readonly harnessSha256: string | null | undefined;
          readonly name: string;
          readonly runner: string | null | undefined;
          readonly steps: ReadonlyArray<string>;
          readonly timeoutSec: number | null | undefined;
        }>;
        readonly description: string;
        readonly goals: ReadonlyArray<string>;
        readonly id: string;
        readonly instructions: string;
        readonly name: string;
        readonly requiredIdentities: ReadonlyArray<string>;
      }>;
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
    readonly walkHostKeeperNames: ReadonlyArray<string>;
    readonly walkMemoryNames: ReadonlyArray<string>;
    readonly walkSiteToolNames: ReadonlyArray<string>;
    readonly walkToolNames: ReadonlyArray<string>;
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
  "name": "instructions",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goals",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requiredIdentities",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "jack",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "produced",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayOutJack",
  "kind": "LinkedField",
  "name": "outJacks",
  "plural": true,
  "selections": [
    (v7/*:: as any*/),
    (v8/*:: as any*/)
  ],
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runner",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "timeoutSec",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayGroupCheck",
  "kind": "LinkedField",
  "name": "checks",
  "plural": true,
  "selections": [
    (v1/*:: as any*/),
    (v10/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "harnessSha256",
      "storageKey": null
    },
    (v11/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "argv",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "steps",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "startedAt",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v17 = [
  (v0/*:: as any*/),
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  (v3/*:: as any*/),
  (v4/*:: as any*/),
  (v5/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayGroupMember",
    "kind": "LinkedField",
    "name": "members",
    "plural": true,
    "selections": [
      (v1/*:: as any*/),
      (v6/*:: as any*/)
    ],
    "storageKey": null
  },
  (v9/*:: as any*/),
  (v12/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "checkRuns",
    "plural": false,
    "selections": [
      (v13/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadableRows",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "endVerified",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCheckRun",
            "kind": "LinkedField",
            "name": "runs",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "check",
                "storageKey": null
              },
              (v14/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "task",
                "storageKey": null
              },
              (v10/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "artifacts",
                "storageKey": null
              },
              (v15/*:: as any*/),
              (v11/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "status",
                "plural": false,
                "selections": [
                  (v13/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "stopRequestedBy",
                        "storageKey": null
                      }
                    ],
                    "type": "PatchbayCheckRunRunning",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "endedAt",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "ending",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "failedSteps",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "progress",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "sentence",
                        "storageKey": null
                      }
                    ],
                    "type": "PatchbayCheckRunEnded",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "PatchbayCheckRunsListing",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v16/*:: as any*/)
        ],
        "type": "PatchbayCheckRunsUnavailable",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
],
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v19 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "idOrFile",
    "storageKey": null
  },
  (v16/*:: as any*/),
  (v18/*:: as any*/)
],
v20 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayRefusedFile",
  "kind": "LinkedField",
  "name": "refusedGroups",
  "plural": true,
  "selections": (v19/*:: as any*/),
  "storageKey": null
},
v21 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v22 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayUnresolvedKeeper",
  "kind": "LinkedField",
  "name": "unresolvedKeepers",
  "plural": true,
  "selections": [
    (v21/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "rawGroup",
      "storageKey": null
    },
    (v6/*:: as any*/),
    (v18/*:: as any*/)
  ],
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "enabled",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bayId",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v27 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cableId",
  "storageKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "order",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "gate",
  "storageKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "whenFilter",
  "storageKey": null
},
v31 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "review",
  "storageKey": null
},
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "oldestAt",
  "storageKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "patchId",
  "storageKey": null
},
v34 = [
  (v0/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "revision",
    "storageKey": null
  },
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  (v23/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "authority",
    "plural": false,
    "selections": [
      (v13/*:: as any*/),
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
      (v24/*:: as any*/),
      (v25/*:: as any*/),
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
          (v24/*:: as any*/),
          (v25/*:: as any*/),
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
              (v26/*:: as any*/),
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
          (v27/*:: as any*/),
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
      (v26/*:: as any*/),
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
          (v28/*:: as any*/),
          (v3/*:: as any*/),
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
      (v29/*:: as any*/),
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
          (v30/*:: as any*/)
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
      (v14/*:: as any*/),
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
      (v0/*:: as any*/),
      (v14/*:: as any*/),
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
      (v31/*:: as any*/),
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
      (v3/*:: as any*/)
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
      (v0/*:: as any*/),
      (v28/*:: as any*/),
      (v3/*:: as any*/)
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
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "wake",
        "storageKey": null
      },
      (v30/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "excludeActor",
        "storageKey": null
      },
      (v29/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "members",
        "storageKey": null
      },
      (v31/*:: as any*/),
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
              (v16/*:: as any*/),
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
              (v32/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayCableTurn",
                "kind": "LinkedField",
                "name": "turns",
                "plural": true,
                "selections": [
                  (v21/*:: as any*/),
                  (v15/*:: as any*/)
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
      (v33/*:: as any*/),
      (v27/*:: as any*/),
      (v21/*:: as any*/)
    ],
    "storageKey": null
  }
],
v35 = [
  {
    "kind": "InlineDataFragmentSpread",
    "name": "PatchbayRelayPatch_patch",
    "selections": (v34/*:: as any*/),
    "args": null,
    "argumentDefinitions": ([]/*:: as any*/)
  }
],
v36 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayRefusedFile",
  "kind": "LinkedField",
  "name": "refusedPatches",
  "plural": true,
  "selections": (v19/*:: as any*/),
  "storageKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayShutGuestPath",
  "kind": "LinkedField",
  "name": "shutGuestPaths",
  "plural": true,
  "selections": [
    (v21/*:: as any*/),
    (v16/*:: as any*/),
    (v33/*:: as any*/)
  ],
  "storageKey": null
},
v38 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "templateId",
  "storageKey": null
},
v39 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayTemplateGroup",
  "kind": "LinkedField",
  "name": "groups",
  "plural": true,
  "selections": [
    (v0/*:: as any*/),
    (v1/*:: as any*/),
    (v2/*:: as any*/),
    (v3/*:: as any*/),
    (v4/*:: as any*/),
    (v5/*:: as any*/),
    (v12/*:: as any*/)
  ],
  "storageKey": null
},
v40 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "category",
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayTemplateCard",
  "kind": "LinkedField",
  "name": "card",
  "plural": false,
  "selections": [
    (v28/*:: as any*/),
    (v40/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "shortLabel",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "summary",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "outputBinding",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v42 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayRefusedFile",
  "kind": "LinkedField",
  "name": "refusedTemplates",
  "plural": true,
  "selections": (v19/*:: as any*/),
  "storageKey": null
},
v43 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outPorts",
  "storageKey": null
},
v44 = {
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
    (v40/*:: as any*/),
    (v43/*:: as any*/)
  ],
  "storageKey": null
},
v45 = {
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
    (v23/*:: as any*/),
    (v25/*:: as any*/),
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
    (v43/*:: as any*/),
    (v9/*:: as any*/)
  ],
  "storageKey": null
},
v46 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbaySignalFields",
  "kind": "LinkedField",
  "name": "signalCases",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "canNameActor",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "filters",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "references",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v47 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayOutJack",
  "kind": "LinkedField",
  "name": "outJacks",
  "plural": true,
  "selections": [
    (v7/*:: as any*/),
    (v8/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "exampleInput",
      "storageKey": null
    },
    (v46/*:: as any*/)
  ],
  "storageKey": null
},
v48 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayLocalSignal",
  "kind": "LinkedField",
  "name": "localSignals",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "output",
      "storageKey": null
    },
    (v46/*:: as any*/)
  ],
  "storageKey": null
},
v49 = {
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
v50 = {
  "alias": null,
  "args": null,
  "concreteType": "PatchbayPassageRecord",
  "kind": "LinkedField",
  "name": "passageRecord",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "readError",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unreadQueues",
      "storageKey": null
    },
    (v32/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unreadableLineCount",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v51 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "configuredKeeperNames",
  "storageKey": null
},
v52 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outsideTextWriters",
  "storageKey": null
},
v53 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outsideTextEffects",
  "storageKey": null
},
v54 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outsideTextReadable",
  "storageKey": null
},
v55 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outsideTextProblems",
  "storageKey": null
},
v56 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "walkToolNames",
  "storageKey": null
},
v57 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "walkSiteToolNames",
  "storageKey": null
},
v58 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "walkMemoryNames",
  "storageKey": null
},
v59 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "walkHostKeeperNames",
  "storageKey": null
},
v60 = {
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
                "selections": (v17/*:: as any*/),
                "args": null,
                "argumentDefinitions": []
              }
            ],
            "storageKey": null
          },
          (v20/*:: as any*/),
          (v22/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayPatch",
            "kind": "LinkedField",
            "name": "patches",
            "plural": true,
            "selections": (v35/*:: as any*/),
            "storageKey": null
          },
          (v36/*:: as any*/),
          (v37/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayTemplate",
            "kind": "LinkedField",
            "name": "templates",
            "plural": true,
            "selections": [
              (v38/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayPatch",
                "kind": "LinkedField",
                "name": "patch",
                "plural": false,
                "selections": (v35/*:: as any*/),
                "storageKey": null
              },
              (v39/*:: as any*/),
              (v41/*:: as any*/)
            ],
            "storageKey": null
          },
          (v42/*:: as any*/),
          (v44/*:: as any*/),
          (v45/*:: as any*/),
          (v47/*:: as any*/),
          (v48/*:: as any*/),
          (v49/*:: as any*/),
          (v50/*:: as any*/),
          (v51/*:: as any*/),
          (v52/*:: as any*/),
          (v53/*:: as any*/),
          (v54/*:: as any*/),
          (v55/*:: as any*/),
          (v56/*:: as any*/),
          (v57/*:: as any*/),
          (v58/*:: as any*/),
          (v59/*:: as any*/),
          (v60/*:: as any*/)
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
            "selections": (v17/*:: as any*/),
            "storageKey": null
          },
          (v20/*:: as any*/),
          (v22/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayPatch",
            "kind": "LinkedField",
            "name": "patches",
            "plural": true,
            "selections": (v34/*:: as any*/),
            "storageKey": null
          },
          (v36/*:: as any*/),
          (v37/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayTemplate",
            "kind": "LinkedField",
            "name": "templates",
            "plural": true,
            "selections": [
              (v38/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayPatch",
                "kind": "LinkedField",
                "name": "patch",
                "plural": false,
                "selections": (v34/*:: as any*/),
                "storageKey": null
              },
              (v39/*:: as any*/),
              (v41/*:: as any*/)
            ],
            "storageKey": null
          },
          (v42/*:: as any*/),
          (v44/*:: as any*/),
          (v45/*:: as any*/),
          (v47/*:: as any*/),
          (v48/*:: as any*/),
          (v49/*:: as any*/),
          (v50/*:: as any*/),
          (v51/*:: as any*/),
          (v52/*:: as any*/),
          (v53/*:: as any*/),
          (v54/*:: as any*/),
          (v55/*:: as any*/),
          (v56/*:: as any*/),
          (v57/*:: as any*/),
          (v58/*:: as any*/),
          (v59/*:: as any*/),
          (v60/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "a1042d33505c74f799fc579173d9b643",
    "id": "0ecb4e1c3a0018a47433dc4df02c287388c2498925bde41a826bbcf9d1499491",
    "metadata": {},
    "name": "PatchbayRelayQuery",
    "operationKind": "query",
    "text": "query PatchbayRelayQuery {\n  patchbay {\n    groups {\n      ...PatchbayRelayGroup_group\n    }\n    refusedGroups {\n      idOrFile\n      reason\n      detail\n    }\n    unresolvedKeepers {\n      keeperName\n      rawGroup\n      status\n      detail\n    }\n    patches {\n      ...PatchbayRelayPatch_patch\n    }\n    refusedPatches {\n      idOrFile\n      reason\n      detail\n    }\n    shutGuestPaths {\n      keeperName\n      reason\n      patchId\n    }\n    templates {\n      templateId\n      patch {\n        ...PatchbayRelayPatch_patch\n      }\n      groups {\n        id\n        name\n        description\n        instructions\n        goals\n        requiredIdentities\n        checks {\n          name\n          runner\n          harnessSha256\n          timeoutSec\n          argv\n          steps\n        }\n      }\n      card {\n        order\n        category\n        shortLabel\n        summary\n        outputBinding\n      }\n    }\n    refusedTemplates {\n      idOrFile\n      reason\n      detail\n    }\n    availableTools {\n      toolName\n      category\n      outPorts\n    }\n    availableAddons {\n      runId\n      installationId\n      enabled\n      title\n      outputs\n      actions\n      inPorts\n      outPorts\n      outJacks {\n        jack\n        produced\n      }\n    }\n    outJacks {\n      jack\n      produced\n      exampleInput\n      signalCases {\n        canNameActor\n        filters\n        references\n      }\n    }\n    localSignals {\n      output\n      signalCases {\n        canNameActor\n        filters\n        references\n      }\n    }\n    goalThroughput {\n      linkedGoalIds\n    }\n    passageRecord {\n      readError\n      unreadQueues\n      oldestAt\n      unreadableLineCount\n    }\n    configuredKeeperNames\n    outsideTextWriters\n    outsideTextEffects\n    outsideTextReadable\n    outsideTextProblems\n    walkToolNames\n    walkSiteToolNames\n    walkMemoryNames\n    walkHostKeeperNames\n    aiCoverAvailable\n  }\n}\n\nfragment PatchbayRelayGroup_group on PatchbayGroup {\n  id\n  name\n  description\n  instructions\n  goals\n  requiredIdentities\n  members {\n    name\n    status\n  }\n  outJacks {\n    jack\n    produced\n  }\n  checks {\n    name\n    runner\n    harnessSha256\n    timeoutSec\n    argv\n    steps\n  }\n  checkRuns {\n    __typename\n    ... on PatchbayCheckRunsListing {\n      unreadableRows\n      endVerified\n      runs {\n        id\n        check\n        keeper\n        task\n        runner\n        artifacts\n        startedAt\n        timeoutSec\n        status {\n          __typename\n          ... on PatchbayCheckRunRunning {\n            stopRequestedBy\n          }\n          ... on PatchbayCheckRunEnded {\n            endedAt\n            ending\n            failedSteps\n            progress\n            sentence\n          }\n        }\n      }\n    }\n    ... on PatchbayCheckRunsUnavailable {\n      reason\n    }\n  }\n}\n\nfragment PatchbayRelayPatch_patch on PatchbayPatch {\n  id\n  revision\n  name\n  description\n  enabled\n  authority {\n    __typename\n    editable\n    deletable\n    ... on PatchbayOwnedPatch {\n      owner\n      mine\n    }\n  }\n  archetype\n  cover\n  mounted\n  bays {\n    bayId\n    title\n    modules\n  }\n  layout {\n    bays {\n      index\n      bayId\n      title\n      pinned\n      modules {\n        address\n        kind\n        slotIndex\n      }\n    }\n    cables {\n      cableId\n      geometry\n      fromBay\n      fromSlot\n      toBay\n      toSlot\n    }\n  }\n  toml\n  utilities {\n    id\n    kind\n    panelPreset\n    minAnswered\n    modelSeat {\n      order\n      instructions\n      webTools\n      maxOutputTokens\n      timeoutS\n    }\n    gate\n    branches {\n      branch\n      whenFilter\n    }\n  }\n  outsideText {\n    keeper\n    writers\n    ask\n  }\n  walks {\n    id\n    keeper\n    tools\n    memory\n    review\n    sites\n    runtime\n    instructions\n  }\n  judges {\n    id\n    order\n    instructions\n  }\n  cables {\n    id\n    fromJack\n    fromJackProduced\n    toJack\n    wake\n    whenFilter\n    excludeActor\n    gate\n    members\n    review\n    judge\n    lastSubjectKey\n    lastFiredAt\n    passage {\n      undelivered {\n        reason\n        lastAt\n      }\n      recentDeliveries {\n        startsAt\n        deliveredCount\n      }\n      waiting {\n        rowCount\n        oldestAt\n        turns {\n          keeperName\n          startedAt\n        }\n      }\n    }\n  }\n  selfRunningLoop {\n    patchId\n    cableId\n    keeperName\n  }\n}\n"
  }
};
})();

(node as any).hash = "ea6d45c8a8878eb3ef833c3cde0a8143";

export default node;
