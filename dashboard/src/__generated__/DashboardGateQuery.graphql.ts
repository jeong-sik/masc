/**
 * @generated SignedSource<<09d894944eb75fbfee6cea07cd4bd658>>
 * @relayHash 2b9897fd3f6e7aeaac9788e72374b710
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b9a68a0c0cfd565e5259b22bfec003ccec4042b18fee42147f0f0961c83ae256

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type DashboardGateApprovalQueuePhase = "BLOCKED" | "HUMAN_REQUIRED" | "JUDGING" | "QUEUED" | "%future added value";
export type DashboardGateAuditReadStage = "LIST_RECENT_RESOLVED" | "READ_RECENT" | "%future added value";
export type DashboardGateDecisionKind = "APPROVE" | "REJECT" | "%future added value";
export type DashboardGateDecisionSource = "ALWAYS_ALLOWED" | "AUTO_JUDGE" | "HUMAN_OPERATOR" | "%future added value";
export type DashboardGatePreWorkerUnavailableCode = "AUTO_JUDGE_UNAVAILABLE" | "MODE_STATE_INVALID" | "START_RESERVED" | "%future added value";
export type DashboardGateQuery$variables = {
  force?: boolean | null | undefined;
  limit?: number | null | undefined;
  windowMinutes?: number | null | undefined;
};
export type DashboardGateQuery$data = {
  readonly dashboardGate: {
    readonly approvalQueue: {
      readonly __typename: "DashboardGateApprovalQueueReady";
      readonly items: ReadonlyArray<{
        readonly approvalId: string;
        readonly cableHandover: {
          readonly __typename: "DashboardGateCableHandoverJudgeAsks";
          readonly judgeId: string;
          readonly note: string;
          readonly patchId: string;
        } | {
          readonly __typename: "DashboardGateCableHandoverPatchesUnread";
          readonly patchesUnread: boolean;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        } | null | undefined;
        readonly continuationChannel: {
          readonly __typename: "DashboardGateChannelDashboard";
          readonly dashboardThreadId: string;
        } | {
          readonly __typename: "DashboardGateChannelDiscord";
          readonly channelId: string;
          readonly guildId: string | null | undefined;
          readonly parentChannelId: string | null | undefined;
          readonly replyToMessageId: string | null | undefined;
          readonly threadId: string | null | undefined;
          readonly userId: string;
        } | {
          readonly __typename: "DashboardGateChannelGate";
          readonly channel: string;
          readonly conversationId: string | null | undefined;
          readonly userId: string;
          readonly workspaceId: string | null | undefined;
        } | {
          readonly __typename: "DashboardGateChannelImessage";
          readonly chatGuid: string | null | undefined;
          readonly chatIdentifier: string;
          readonly userId: string;
        } | {
          readonly __typename: "DashboardGateChannelKeeper";
          readonly keeperName: string;
        } | {
          readonly __typename: "DashboardGateChannelSlack";
          readonly channelId: string;
          readonly directMessagesTeamId: string | null | undefined;
          readonly senderTeamId: string | null | undefined;
          readonly teamId: string | null | undefined;
          readonly threadTs: string | null | undefined;
          readonly userId: string;
        } | {
          readonly __typename: "DashboardGateChannelTelegram";
          readonly botUserId: string;
          readonly chatId: string;
          readonly directMessagesTopicId: string | null | undefined;
          readonly messageThreadId: number | null | undefined;
          readonly telegramReplyToMessageId: number | null | undefined;
          readonly userId: string;
        } | {
          readonly __typename: "DashboardGateChannelUnrouted";
          readonly reason: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly exactAttempt: {
          readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadExactAttempt_attempt">;
        };
        readonly goalId: string | null | undefined;
        readonly inputHash: string;
        readonly inputJson: string;
        readonly inputMasked: boolean;
        readonly inputPreview: string;
        readonly keeperName: string;
        readonly origin: {
          readonly source: {
            readonly __typename: "DashboardGateOriginAdmittedSources";
            readonly sources: ReadonlyArray<{
              readonly admittedRevision: string;
              readonly boardPostId: string | null | undefined;
              readonly snapshotRef: string;
            }>;
          } | {
            readonly __typename: "DashboardGateOriginDirectOperation";
            readonly operationId: string;
          } | {
            readonly __typename: "DashboardGateOriginNoAdmittedSource";
            readonly noAdmittedSource: boolean;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly turnRef: string | null | undefined;
        };
        readonly originalInputJson: string | null | undefined;
        readonly phase: DashboardGateApprovalQueuePhase;
        readonly requestedAt: number;
        readonly sequence: number;
        readonly summaryAttemptDisposition: {
          readonly __typename: "DashboardGateDispositionIdentityUnbound";
          readonly operatorDetail: string;
        } | {
          readonly __typename: "DashboardGateDispositionInFlight";
          readonly inFlight: boolean;
        } | {
          readonly __typename: "DashboardGateDispositionPersistenceUncertain";
          readonly operatorDetail: string;
        } | {
          readonly __typename: "DashboardGateDispositionPreWorkerUnavailable";
          readonly operatorDetail: string;
          readonly reasonCode: DashboardGatePreWorkerUnavailableCode;
        } | {
          readonly __typename: "DashboardGateDispositionReady";
          readonly ready: boolean;
        } | {
          readonly __typename: "DashboardGateDispositionSettled";
          readonly settled: boolean;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly summaryStatus: {
          readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadSummaryStatus_status">;
        };
        readonly taskId: string | null | undefined;
        readonly toolName: string;
        readonly turnId: number | null | undefined;
        readonly waitingSec: number;
        readonly waitsForPerson: boolean;
      }>;
    } | {
      readonly __typename: "DashboardGateApprovalQueueUnavailable";
      readonly code: string;
      readonly icon: string;
      readonly operatorDetail: string;
      readonly severity: string;
      readonly title: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly approvalRules: {
      readonly __typename: "DashboardGateApprovalRulesReady";
      readonly rules: ReadonlyArray<{
        readonly createdAt: number;
        readonly createdBy: string | null | undefined;
        readonly expiresAt: number | null | undefined;
        readonly keeperName: string;
        readonly requestFingerprint: string;
        readonly ruleId: string;
        readonly sourceApprovalId: string | null | undefined;
        readonly toolName: string;
      }>;
    } | {
      readonly __typename: "DashboardGateApprovalRulesUnavailable";
      readonly error: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly generatedAt: string;
    readonly hitl: {
      readonly externalGateMode: {
        readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadModeStatus_mode">;
      };
      readonly gateMode: {
        readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadModeStatus_mode">;
      };
      readonly judgeLane: {
        readonly __typename: "DashboardGateJudgeLaneAvailable";
        readonly laneId: string;
        readonly slots: ReadonlyArray<string>;
      } | {
        readonly __typename: "DashboardGateJudgeLaneUnavailable";
        readonly laneId: string;
        readonly reason: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    };
    readonly note: string;
    readonly recentResolved: {
      readonly __typename: "DashboardGateRecentResolvedReady";
      readonly items: ReadonlyArray<{
        readonly actor: string | null | undefined;
        readonly approvalId: string;
        readonly decision: string;
        readonly decisionKind: DashboardGateDecisionKind;
        readonly decisionReason: string | null | undefined;
        readonly decisionSource: DashboardGateDecisionSource;
        readonly event: string;
        readonly exactAttempt: {
          readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadExactAttempt_attempt">;
        };
        readonly goalId: string | null | undefined;
        readonly heldTool: string | null | undefined;
        readonly keeperName: string;
        readonly resolvedAt: number;
        readonly summaryStatus: {
          readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadSummaryStatus_status">;
        };
        readonly taskId: string | null | undefined;
        readonly toolName: string;
        readonly turnId: number | null | undefined;
      }>;
      readonly page: {
        readonly limit: number;
        readonly matched: number;
        readonly returned: number;
        readonly scanExhausted: boolean;
        readonly truncated: boolean;
        readonly windowMinutes: number;
      };
    } | {
      readonly __typename: "DashboardGateRecentResolvedUnavailable";
      readonly error: string;
      readonly stage: DashboardGateAuditReadStage;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type DashboardGateQuery = {
  response: DashboardGateQuery$data;
  variables: DashboardGateQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "force"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "limit"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "windowMinutes"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "force",
    "variableName": "force"
  },
  {
    "kind": "Variable",
    "name": "limit",
    "variableName": "limit"
  },
  {
    "kind": "Variable",
    "name": "windowMinutes",
    "variableName": "windowMinutes"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "note",
  "storageKey": null
},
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
  "name": "approvalId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "toolName",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "inputHash",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sequence",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requestedAt",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "waitingSec",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "turnId",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goalId",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "concreteType": "DashboardGateApprovalOrigin",
  "kind": "LinkedField",
  "name": "origin",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnRef",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "source",
      "plural": false,
      "selections": [
        (v4/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "concreteType": "DashboardGateOriginAdmittedSource",
              "kind": "LinkedField",
              "name": "sources",
              "plural": true,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "snapshotRef",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "admittedRevision",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "boardPostId",
                  "storageKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "type": "DashboardGateOriginAdmittedSources",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "operationId",
              "storageKey": null
            }
          ],
          "type": "DashboardGateOriginDirectOperation",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "noAdmittedSource",
              "storageKey": null
            }
          ],
          "type": "DashboardGateOriginNoAdmittedSource",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "channelId",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "userId",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v19 = [
  (v18/*:: as any*/)
],
v20 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "continuationChannel",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "dashboardThreadId",
          "storageKey": null
        }
      ],
      "type": "DashboardGateChannelDashboard",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "guildId",
          "storageKey": null
        },
        (v16/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "parentChannelId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "threadId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "replyToMessageId",
          "storageKey": null
        },
        (v17/*:: as any*/)
      ],
      "type": "DashboardGateChannelDiscord",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "channel",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "workspaceId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "conversationId",
          "storageKey": null
        },
        (v17/*:: as any*/)
      ],
      "type": "DashboardGateChannelGate",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "chatIdentifier",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "chatGuid",
          "storageKey": null
        },
        (v17/*:: as any*/)
      ],
      "type": "DashboardGateChannelImessage",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v6/*:: as any*/)
      ],
      "type": "DashboardGateChannelKeeper",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "teamId",
          "storageKey": null
        },
        (v16/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "threadTs",
          "storageKey": null
        },
        (v17/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "senderTeamId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "directMessagesTeamId",
          "storageKey": null
        }
      ],
      "type": "DashboardGateChannelSlack",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "botUserId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "chatId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "directMessagesTopicId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "messageThreadId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "telegramReplyToMessageId",
          "storageKey": null
        },
        (v17/*:: as any*/)
      ],
      "type": "DashboardGateChannelTelegram",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v19/*:: as any*/),
      "type": "DashboardGateChannelUnrouted",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v21 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "cableHandover",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "patchesUnread",
          "storageKey": null
        }
      ],
      "type": "DashboardGateCableHandoverPatchesUnread",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "patchId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "judgeId",
          "storageKey": null
        },
        (v3/*:: as any*/)
      ],
      "type": "DashboardGateCableHandoverJudgeAsks",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v22 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "inputJson",
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "inputMasked",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "originalInputJson",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "inputPreview",
  "storageKey": null
},
v26 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "notRequested",
      "storageKey": null
    }
  ],
  "type": "DashboardGateSummaryNotRequested",
  "abstractKey": null
},
v27 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "pending",
      "storageKey": null
    }
  ],
  "type": "DashboardGateSummaryPending",
  "abstractKey": null
},
v28 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "DashboardGateContextSummary",
      "kind": "LinkedField",
      "name": "summary",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "summaryVersion",
          "storageKey": null
        },
        (v2/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "modelRunId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "contextSummary",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "keyQuestions",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "judgment",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "rationale",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "DashboardGateSummaryAvailable",
  "abstractKey": null
},
v29 = {
  "kind": "InlineFragment",
  "selections": (v19/*:: as any*/),
  "type": "DashboardGateSummaryFailed",
  "abstractKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "summaryStatus",
  "plural": false,
  "selections": [
    {
      "kind": "InlineDataFragmentSpread",
      "name": "DashboardGateReadSummaryStatus_status",
      "selections": [
        (v4/*:: as any*/),
        (v26/*:: as any*/),
        (v27/*:: as any*/),
        (v28/*:: as any*/),
        (v29/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v31 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unbound",
      "storageKey": null
    }
  ],
  "type": "DashboardGateExactAttemptUnbound",
  "abstractKey": null
},
v32 = {
  "kind": "InlineFragment",
  "selections": [
    (v5/*:: as any*/),
    (v8/*:: as any*/),
    (v9/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "slotId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "callId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "planFingerprint",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "requestBodySha256",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "status",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "quarantineCause",
      "storageKey": null
    }
  ],
  "type": "DashboardGateExactAttemptBound",
  "abstractKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "exactAttempt",
  "plural": false,
  "selections": [
    {
      "kind": "InlineDataFragmentSpread",
      "name": "DashboardGateReadExactAttempt_attempt",
      "selections": [
        (v4/*:: as any*/),
        (v31/*:: as any*/),
        (v32/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorDetail",
  "storageKey": null
},
v35 = [
  (v34/*:: as any*/)
],
v36 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "summaryAttemptDisposition",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": (v35/*:: as any*/),
      "type": "DashboardGateDispositionIdentityUnbound",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "inFlight",
          "storageKey": null
        }
      ],
      "type": "DashboardGateDispositionInFlight",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v35/*:: as any*/),
      "type": "DashboardGateDispositionPersistenceUncertain",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "reasonCode",
          "storageKey": null
        },
        (v34/*:: as any*/)
      ],
      "type": "DashboardGateDispositionPreWorkerUnavailable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "ready",
          "storageKey": null
        }
      ],
      "type": "DashboardGateDispositionReady",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "settled",
          "storageKey": null
        }
      ],
      "type": "DashboardGateDispositionSettled",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "phase",
  "storageKey": null
},
v38 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "waitsForPerson",
  "storageKey": null
},
v39 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "code",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "title",
      "storageKey": null
    },
    (v34/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "severity",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "icon",
      "storageKey": null
    }
  ],
  "type": "DashboardGateApprovalQueueUnavailable",
  "abstractKey": null
},
v40 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "event",
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "heldTool",
  "storageKey": null
},
v42 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "decision",
  "storageKey": null
},
v43 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "decisionKind",
  "storageKey": null
},
v44 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "decisionReason",
  "storageKey": null
},
v45 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "resolvedAt",
  "storageKey": null
},
v46 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "actor",
  "storageKey": null
},
v47 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "decisionSource",
  "storageKey": null
},
v48 = {
  "alias": null,
  "args": null,
  "concreteType": "DashboardGateResolvedPage",
  "kind": "LinkedField",
  "name": "page",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "returned",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "matched",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "limit",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "windowMinutes",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "truncated",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "scanExhausted",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v49 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "error",
  "storageKey": null
},
v50 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "stage",
      "storageKey": null
    },
    (v49/*:: as any*/)
  ],
  "type": "DashboardGateRecentResolvedUnavailable",
  "abstractKey": null
},
v51 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "approvalRules",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "DashboardGateApprovalRule",
          "kind": "LinkedField",
          "name": "rules",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "ruleId",
              "storageKey": null
            },
            (v6/*:: as any*/),
            (v7/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "requestFingerprint",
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
              "name": "createdBy",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "sourceApprovalId",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "expiresAt",
              "storageKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "type": "DashboardGateApprovalRulesReady",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v49/*:: as any*/)
      ],
      "type": "DashboardGateApprovalRulesUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v52 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "mode",
  "storageKey": null
},
v53 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "configured",
  "storageKey": null
},
v54 = {
  "kind": "InlineFragment",
  "selections": [
    (v52/*:: as any*/),
    (v53/*:: as any*/)
  ],
  "type": "DashboardGateModeReady",
  "abstractKey": null
},
v55 = [
  (v52/*:: as any*/),
  (v53/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "readError",
    "storageKey": null
  }
],
v56 = {
  "kind": "InlineFragment",
  "selections": (v55/*:: as any*/),
  "type": "DashboardGateModeUnavailable",
  "abstractKey": null
},
v57 = {
  "kind": "InlineFragment",
  "selections": (v55/*:: as any*/),
  "type": "DashboardGateModeInvalid",
  "abstractKey": null
},
v58 = [
  {
    "kind": "InlineDataFragmentSpread",
    "name": "DashboardGateReadModeStatus_mode",
    "selections": [
      (v4/*:: as any*/),
      (v54/*:: as any*/),
      (v56/*:: as any*/),
      (v57/*:: as any*/)
    ],
    "args": null,
    "argumentDefinitions": ([]/*:: as any*/)
  }
],
v59 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "laneId",
  "storageKey": null
},
v60 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "judgeLane",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v59/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "slots",
          "storageKey": null
        }
      ],
      "type": "DashboardGateJudgeLaneAvailable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v59/*:: as any*/),
        (v18/*:: as any*/)
      ],
      "type": "DashboardGateJudgeLaneUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v61 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "summaryStatus",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "TypeDiscriminator",
      "abstractKey": "__isDashboardGateSummaryStatus"
    },
    (v26/*:: as any*/),
    (v27/*:: as any*/),
    (v28/*:: as any*/),
    (v29/*:: as any*/)
  ],
  "storageKey": null
},
v62 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "exactAttempt",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "kind": "TypeDiscriminator",
      "abstractKey": "__isDashboardGateExactAttempt"
    },
    (v31/*:: as any*/),
    (v32/*:: as any*/)
  ],
  "storageKey": null
},
v63 = [
  (v4/*:: as any*/),
  {
    "kind": "TypeDiscriminator",
    "abstractKey": "__isDashboardGateModeStatus"
  },
  (v54/*:: as any*/),
  (v56/*:: as any*/),
  (v57/*:: as any*/)
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "DashboardGateQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "DashboardGate",
        "kind": "LinkedField",
        "name": "dashboardGate",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "approvalQueue",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "DashboardGatePendingApproval",
                    "kind": "LinkedField",
                    "name": "items",
                    "plural": true,
                    "selections": [
                      (v5/*:: as any*/),
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v8/*:: as any*/),
                      (v9/*:: as any*/),
                      (v10/*:: as any*/),
                      (v11/*:: as any*/),
                      (v12/*:: as any*/),
                      (v13/*:: as any*/),
                      (v14/*:: as any*/),
                      (v15/*:: as any*/),
                      (v20/*:: as any*/),
                      (v21/*:: as any*/),
                      (v22/*:: as any*/),
                      (v23/*:: as any*/),
                      (v24/*:: as any*/),
                      (v25/*:: as any*/),
                      (v30/*:: as any*/),
                      (v33/*:: as any*/),
                      (v36/*:: as any*/),
                      (v37/*:: as any*/),
                      (v38/*:: as any*/)
                    ],
                    "storageKey": null
                  }
                ],
                "type": "DashboardGateApprovalQueueReady",
                "abstractKey": null
              },
              (v39/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "recentResolved",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "DashboardGateResolvedApproval",
                    "kind": "LinkedField",
                    "name": "items",
                    "plural": true,
                    "selections": [
                      (v5/*:: as any*/),
                      (v40/*:: as any*/),
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v41/*:: as any*/),
                      (v42/*:: as any*/),
                      (v43/*:: as any*/),
                      (v44/*:: as any*/),
                      (v45/*:: as any*/),
                      (v12/*:: as any*/),
                      (v13/*:: as any*/),
                      (v14/*:: as any*/),
                      (v46/*:: as any*/),
                      (v47/*:: as any*/),
                      (v30/*:: as any*/),
                      (v33/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  (v48/*:: as any*/)
                ],
                "type": "DashboardGateRecentResolvedReady",
                "abstractKey": null
              },
              (v50/*:: as any*/)
            ],
            "storageKey": null
          },
          (v51/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "DashboardGateHitlStatus",
            "kind": "LinkedField",
            "name": "hitl",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "gateMode",
                "plural": false,
                "selections": (v58/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "externalGateMode",
                "plural": false,
                "selections": (v58/*:: as any*/),
                "storageKey": null
              },
              (v60/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "DashboardGateQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "DashboardGate",
        "kind": "LinkedField",
        "name": "dashboardGate",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "approvalQueue",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "DashboardGatePendingApproval",
                    "kind": "LinkedField",
                    "name": "items",
                    "plural": true,
                    "selections": [
                      (v5/*:: as any*/),
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v8/*:: as any*/),
                      (v9/*:: as any*/),
                      (v10/*:: as any*/),
                      (v11/*:: as any*/),
                      (v12/*:: as any*/),
                      (v13/*:: as any*/),
                      (v14/*:: as any*/),
                      (v15/*:: as any*/),
                      (v20/*:: as any*/),
                      (v21/*:: as any*/),
                      (v22/*:: as any*/),
                      (v23/*:: as any*/),
                      (v24/*:: as any*/),
                      (v25/*:: as any*/),
                      (v61/*:: as any*/),
                      (v62/*:: as any*/),
                      (v36/*:: as any*/),
                      (v37/*:: as any*/),
                      (v38/*:: as any*/)
                    ],
                    "storageKey": null
                  }
                ],
                "type": "DashboardGateApprovalQueueReady",
                "abstractKey": null
              },
              (v39/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "recentResolved",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "DashboardGateResolvedApproval",
                    "kind": "LinkedField",
                    "name": "items",
                    "plural": true,
                    "selections": [
                      (v5/*:: as any*/),
                      (v40/*:: as any*/),
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v41/*:: as any*/),
                      (v42/*:: as any*/),
                      (v43/*:: as any*/),
                      (v44/*:: as any*/),
                      (v45/*:: as any*/),
                      (v12/*:: as any*/),
                      (v13/*:: as any*/),
                      (v14/*:: as any*/),
                      (v46/*:: as any*/),
                      (v47/*:: as any*/),
                      (v61/*:: as any*/),
                      (v62/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  (v48/*:: as any*/)
                ],
                "type": "DashboardGateRecentResolvedReady",
                "abstractKey": null
              },
              (v50/*:: as any*/)
            ],
            "storageKey": null
          },
          (v51/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "DashboardGateHitlStatus",
            "kind": "LinkedField",
            "name": "hitl",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "gateMode",
                "plural": false,
                "selections": (v63/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "externalGateMode",
                "plural": false,
                "selections": (v63/*:: as any*/),
                "storageKey": null
              },
              (v60/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "2b9897fd3f6e7aeaac9788e72374b710",
    "id": "b9a68a0c0cfd565e5259b22bfec003ccec4042b18fee42147f0f0961c83ae256",
    "metadata": {},
    "name": "DashboardGateQuery",
    "operationKind": "query",
    "text": "query DashboardGateQuery(\n  $force: Boolean\n  $limit: Int\n  $windowMinutes: Int\n) {\n  dashboardGate(force: $force, limit: $limit, windowMinutes: $windowMinutes) {\n    generatedAt\n    note\n    approvalQueue {\n      __typename\n      ... on DashboardGateApprovalQueueReady {\n        items {\n          approvalId\n          keeperName\n          toolName\n          inputHash\n          sequence\n          requestedAt\n          waitingSec\n          turnId\n          taskId\n          goalId\n          origin {\n            turnRef\n            source {\n              __typename\n              ... on DashboardGateOriginAdmittedSources {\n                sources {\n                  snapshotRef\n                  admittedRevision\n                  boardPostId\n                }\n              }\n              ... on DashboardGateOriginDirectOperation {\n                operationId\n              }\n              ... on DashboardGateOriginNoAdmittedSource {\n                noAdmittedSource\n              }\n            }\n          }\n          continuationChannel {\n            __typename\n            ... on DashboardGateChannelDashboard {\n              dashboardThreadId\n            }\n            ... on DashboardGateChannelDiscord {\n              guildId\n              channelId\n              parentChannelId\n              threadId\n              replyToMessageId\n              userId\n            }\n            ... on DashboardGateChannelGate {\n              channel\n              workspaceId\n              conversationId\n              userId\n            }\n            ... on DashboardGateChannelImessage {\n              chatIdentifier\n              chatGuid\n              userId\n            }\n            ... on DashboardGateChannelKeeper {\n              keeperName\n            }\n            ... on DashboardGateChannelSlack {\n              teamId\n              channelId\n              threadTs\n              userId\n              senderTeamId\n              directMessagesTeamId\n            }\n            ... on DashboardGateChannelTelegram {\n              botUserId\n              chatId\n              directMessagesTopicId\n              messageThreadId\n              telegramReplyToMessageId\n              userId\n            }\n            ... on DashboardGateChannelUnrouted {\n              reason\n            }\n          }\n          cableHandover {\n            __typename\n            ... on DashboardGateCableHandoverPatchesUnread {\n              patchesUnread\n            }\n            ... on DashboardGateCableHandoverJudgeAsks {\n              patchId\n              judgeId\n              note\n            }\n          }\n          inputJson\n          inputMasked\n          originalInputJson\n          inputPreview\n          summaryStatus {\n            __typename\n            ...DashboardGateReadSummaryStatus_status\n          }\n          exactAttempt {\n            __typename\n            ...DashboardGateReadExactAttempt_attempt\n          }\n          summaryAttemptDisposition {\n            __typename\n            ... on DashboardGateDispositionIdentityUnbound {\n              operatorDetail\n            }\n            ... on DashboardGateDispositionInFlight {\n              inFlight\n            }\n            ... on DashboardGateDispositionPersistenceUncertain {\n              operatorDetail\n            }\n            ... on DashboardGateDispositionPreWorkerUnavailable {\n              reasonCode\n              operatorDetail\n            }\n            ... on DashboardGateDispositionReady {\n              ready\n            }\n            ... on DashboardGateDispositionSettled {\n              settled\n            }\n          }\n          phase\n          waitsForPerson\n        }\n      }\n      ... on DashboardGateApprovalQueueUnavailable {\n        code\n        title\n        operatorDetail\n        severity\n        icon\n      }\n    }\n    recentResolved {\n      __typename\n      ... on DashboardGateRecentResolvedReady {\n        items {\n          approvalId\n          event\n          keeperName\n          toolName\n          heldTool\n          decision\n          decisionKind\n          decisionReason\n          resolvedAt\n          turnId\n          taskId\n          goalId\n          actor\n          decisionSource\n          summaryStatus {\n            __typename\n            ...DashboardGateReadSummaryStatus_status\n          }\n          exactAttempt {\n            __typename\n            ...DashboardGateReadExactAttempt_attempt\n          }\n        }\n        page {\n          returned\n          matched\n          limit\n          windowMinutes\n          truncated\n          scanExhausted\n        }\n      }\n      ... on DashboardGateRecentResolvedUnavailable {\n        stage\n        error\n      }\n    }\n    approvalRules {\n      __typename\n      ... on DashboardGateApprovalRulesReady {\n        rules {\n          ruleId\n          keeperName\n          toolName\n          requestFingerprint\n          createdAt\n          createdBy\n          sourceApprovalId\n          expiresAt\n        }\n      }\n      ... on DashboardGateApprovalRulesUnavailable {\n        error\n      }\n    }\n    hitl {\n      gateMode {\n        __typename\n        ...DashboardGateReadModeStatus_mode\n      }\n      externalGateMode {\n        __typename\n        ...DashboardGateReadModeStatus_mode\n      }\n      judgeLane {\n        __typename\n        ... on DashboardGateJudgeLaneAvailable {\n          laneId\n          slots\n        }\n        ... on DashboardGateJudgeLaneUnavailable {\n          laneId\n          reason\n        }\n      }\n    }\n  }\n}\n\nfragment DashboardGateReadExactAttempt_attempt on DashboardGateExactAttempt {\n  __isDashboardGateExactAttempt: __typename\n  __typename\n  ... on DashboardGateExactAttemptUnbound {\n    unbound\n  }\n  ... on DashboardGateExactAttemptBound {\n    approvalId\n    inputHash\n    sequence\n    slotId\n    callId\n    planFingerprint\n    requestBodySha256\n    status\n    quarantineCause\n  }\n}\n\nfragment DashboardGateReadModeStatus_mode on DashboardGateModeStatus {\n  __isDashboardGateModeStatus: __typename\n  __typename\n  ... on DashboardGateModeReady {\n    mode\n    configured\n  }\n  ... on DashboardGateModeUnavailable {\n    mode\n    configured\n    readError\n  }\n  ... on DashboardGateModeInvalid {\n    mode\n    configured\n    readError\n  }\n}\n\nfragment DashboardGateReadSummaryStatus_status on DashboardGateSummaryStatus {\n  __isDashboardGateSummaryStatus: __typename\n  __typename\n  ... on DashboardGateSummaryNotRequested {\n    notRequested\n  }\n  ... on DashboardGateSummaryPending {\n    pending\n  }\n  ... on DashboardGateSummaryAvailable {\n    summary {\n      summaryVersion\n      generatedAt\n      modelRunId\n      contextSummary\n      keyQuestions\n      judgment\n      rationale\n    }\n  }\n  ... on DashboardGateSummaryFailed {\n    reason\n  }\n}\n"
  }
};
})();

(node as any).hash = "6774e33c12fc03eb011e7b0fdfb28887";

export default node;
