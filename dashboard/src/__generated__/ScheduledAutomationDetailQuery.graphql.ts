/**
 * @generated SignedSource<<8fa7cf4a5f3d1d196e01f64a692f9e9c>>
 * @relayHash fdd08152127e2c626484fc6779396837
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d000c509e5ffdf990da1381facf61b1d37eeeeb305a951deb5bb8830df2ce026

import { ConcreteRequest } from 'relay-runtime';
export type ScheduleActorKind = "AUTOMATED_ACTOR" | "HUMAN_OPERATOR" | "SYSTEM" | "%future added value";
export type ScheduleDispatchReceiptKind = "KEEPER_RECEIPT_DELIVERED" | "KEEPER_WAKE_ENQUEUED" | "LANE_ACT_HANDED_OVER" | "PATCHBAY_TICK_EMITTED" | "UNRECOGNIZED" | "%future added value";
export type ScheduleHoldConsumptionSource = "KEEPER_QUEUE" | "SCHEDULE_LEDGER" | "%future added value";
export type ScheduleHoldStartWait = "IN_QUEUE" | "NO_WORKER" | "TARGET_UNREAD" | "%future added value";
export type ScheduleKeeperWakeDelivery = "PATCHBAY" | "QUEUE" | "RECEIPT" | "%future added value";
export type ScheduleKeeperWakeUrgency = "IMMEDIATE" | "LOW" | "NORMAL" | "%future added value";
export type ScheduleQueueStatus = "EVIDENCE_INVALID" | "MATCHED_PENDING" | "MATCHED_TERMINAL_CANCELLED" | "MATCHED_TERMINAL_COMPLETED" | "NOT_FOUND" | "READ_ERROR" | "RETAINED_TERMINAL_WAKE" | "TERMINAL_PROJECTION_PENDING" | "TRANSFER_PROJECTION_PENDING" | "UNRECOGNIZED_RECEIPT" | "WITHDRAWN_AT_CANCEL" | "%future added value";
export type ScheduleReactionStatus = "CONFLICTING_TERMINAL_EVIDENCE" | "INVALID_STIMULUS_ID" | "MATCHED_CONSUMED_ACK" | "MATCHED_STIMULUS" | "MATCHED_TERMINAL_CANCELLED" | "MATCHED_TURN_FINISHED" | "MATCHED_TURN_STARTED" | "MISSING_STIMULUS_ID" | "NOT_FOUND" | "QUARANTINED" | "READ_ERROR" | "UNRECOGNIZED_RECEIPT" | "%future added value";
export type ScheduleStatus = "CANCELLED" | "DUE" | "EXPIRED" | "FAILED" | "RUNNING" | "SCHEDULED" | "SUCCEEDED" | "%future added value";
export type ScheduleTurnDisposition = "CANCELLED" | "CHECKPOINTED" | "COMPLETED" | "FAILED" | "INPUT_REQUIRED" | "RESTED" | "SKIPPED" | "%future added value";
export type ScheduleWakeSettlementKind = "ACCEPTED" | "CANCELLED_SCHEDULE" | "OCCURRENCE_REJECTED" | "ORPHANED_ATTEMPT" | "PROCESS_INTERRUPTED" | "RETRYABLE_FAILURE" | "SCHEDULE_REJECTED" | "UNSUPPORTED_PAYLOAD" | "%future added value";
export type ScheduleWakeStatus = "FAILED" | "RUNNING" | "SUCCEEDED" | "%future added value";
export type ScheduledAutomationDetailQuery$variables = {
  scheduleId: string;
};
export type ScheduledAutomationDetailQuery$data = {
  readonly scheduledAutomation: {
    readonly __typename: "ScheduledAutomationDetail";
    readonly priorWakes: ReadonlyArray<{
      readonly attemptId: string | null | undefined;
      readonly dispatchReceipt: {
        readonly kind: ScheduleDispatchReceiptKind;
        readonly rawKind: string | null | undefined;
      } | null | undefined;
      readonly dueAtIso: string;
      readonly error: string | null | undefined;
      readonly finishedAtIso: string | null | undefined;
      readonly keeperReactionEvidence: {
        readonly eventQueueAckRecordedAtIso: string | null | undefined;
        readonly eventQueueCancelledRecordedAtIso: string | null | undefined;
        readonly reason: string | null | undefined;
        readonly status: ScheduleReactionStatus;
        readonly turnFinishedDisposition: ScheduleTurnDisposition | null | undefined;
        readonly turnFinishedRecordedAtIso: string | null | undefined;
        readonly turnStartedRecordedAtIso: string | null | undefined;
      } | null | undefined;
      readonly scheduleId: string;
      readonly scheduleInstanceId: string;
      readonly settlementKind: ScheduleWakeSettlementKind | null | undefined;
      readonly startedAtIso: string;
      readonly status: ScheduleWakeStatus;
    }>;
    readonly request: {
      readonly cancellation: {
        readonly cancelledBy: {
          readonly actorId: string;
        };
        readonly reason: string;
      } | null | undefined;
      readonly cancelledAtIso: string | null | undefined;
      readonly createdAtIso: string | null | undefined;
      readonly definition: {
        readonly __typename: "ScheduleKeeperWakeDefinition";
        readonly delivery: ScheduleKeeperWakeDelivery | null | undefined;
        readonly keeperName: string;
        readonly message: string;
        readonly title: string | null | undefined;
        readonly urgency: ScheduleKeeperWakeUrgency | null | undefined;
        readonly watch: {
          readonly __typename: "ScheduleGithubChecksWatch";
          readonly url: string;
        } | {
          readonly __typename: "ScheduleGithubRunWatch";
          readonly url: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        } | null | undefined;
      } | {
        readonly __typename: "ScheduleLaneActDefinition";
        readonly actionJson: string;
        readonly installationId: string;
      } | {
        readonly __typename: "ScheduleOpaquePayloadDefinition";
        readonly kind: string | null | undefined;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly dueAtIso: string;
      readonly editedAtIso: string | null | undefined;
      readonly expiresAt: number | null | undefined;
      readonly expiresAtIso: string | null | undefined;
      readonly keeperQueueEvidence: {
        readonly status: ScheduleQueueStatus;
      } | null | undefined;
      readonly lastWake: {
        readonly attemptId: string | null | undefined;
        readonly dispatchReceipt: {
          readonly kind: ScheduleDispatchReceiptKind;
          readonly rawKind: string | null | undefined;
        } | null | undefined;
        readonly dueAtIso: string;
        readonly error: string | null | undefined;
        readonly finishedAtIso: string | null | undefined;
        readonly keeperReactionEvidence: {
          readonly eventQueueAckRecordedAtIso: string | null | undefined;
          readonly eventQueueCancelledRecordedAtIso: string | null | undefined;
          readonly reason: string | null | undefined;
          readonly status: ScheduleReactionStatus;
          readonly turnFinishedDisposition: ScheduleTurnDisposition | null | undefined;
          readonly turnFinishedRecordedAtIso: string | null | undefined;
          readonly turnStartedRecordedAtIso: string | null | undefined;
        } | null | undefined;
        readonly settlementKind: ScheduleWakeSettlementKind | null | undefined;
        readonly startedAtIso: string;
        readonly status: ScheduleWakeStatus;
      } | null | undefined;
      readonly nextDueAt: number | null | undefined;
      readonly nextDueAtIso: string | null | undefined;
      readonly payloadKeeperName: string | null | undefined;
      readonly payloadKind: string | null | undefined;
      readonly payloadSummary: string | null | undefined;
      readonly payloadTarget: string | null | undefined;
      readonly recurrence: {
        readonly __typename: "ScheduleRecurrenceCron";
        readonly expression: string;
        readonly timezone: string;
      } | {
        readonly __typename: "ScheduleRecurrenceDaily";
        readonly hour: number;
        readonly minute: number;
        readonly second: number;
        readonly timezone: string;
      } | {
        readonly __typename: "ScheduleRecurrenceInterval";
        readonly intervalSec: number;
      } | {
        readonly __typename: "ScheduleRecurrenceOneShot";
        readonly oneShot: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly recurrenceKind: string;
      readonly recurrenceSummary: string;
      readonly requestedAtIso: string;
      readonly requestedBy: {
        readonly actorId: string;
        readonly kind: ScheduleActorKind;
      };
      readonly runnerHold: {
        readonly observedAtIso: string;
        readonly reason: {
          readonly __typename: "ScheduleHoldConsumptionUnavailable";
          readonly source: ScheduleHoldConsumptionSource;
        } | {
          readonly __typename: "ScheduleHoldPreviousOccurrenceUnconsumed";
          readonly previousOccurrenceUnconsumed: boolean;
        } | {
          readonly __typename: "ScheduleHoldTargetIntakeFenced";
          readonly target: string;
        } | {
          readonly __typename: "ScheduleHoldTargetNotStarted";
          readonly wait: ScheduleHoldStartWait;
        } | {
          readonly __typename: "ScheduleHoldWaitingUntil";
          readonly untilIso: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
      } | null | undefined;
      readonly scheduleId: string;
      readonly scheduleInstanceId: string;
      readonly status: ScheduleStatus;
    };
    readonly scheduleId: string;
    readonly wakeRetentionPerSchedule: number;
    readonly wakes: ReadonlyArray<{
      readonly attemptId: string | null | undefined;
      readonly dispatchReceipt: {
        readonly kind: ScheduleDispatchReceiptKind;
        readonly rawKind: string | null | undefined;
      } | null | undefined;
      readonly dueAtIso: string;
      readonly error: string | null | undefined;
      readonly finishedAtIso: string | null | undefined;
      readonly keeperReactionEvidence: {
        readonly eventQueueAckRecordedAtIso: string | null | undefined;
        readonly eventQueueCancelledRecordedAtIso: string | null | undefined;
        readonly reason: string | null | undefined;
        readonly status: ScheduleReactionStatus;
        readonly turnFinishedDisposition: ScheduleTurnDisposition | null | undefined;
        readonly turnFinishedRecordedAtIso: string | null | undefined;
        readonly turnStartedRecordedAtIso: string | null | undefined;
      } | null | undefined;
      readonly scheduleId: string;
      readonly scheduleInstanceId: string;
      readonly settlementKind: ScheduleWakeSettlementKind | null | undefined;
      readonly startedAtIso: string;
      readonly status: ScheduleWakeStatus;
    }>;
  } | {
    readonly __typename: "ScheduledAutomationInvalidCursor";
    readonly detail: string;
  } | {
    readonly __typename: "ScheduledAutomationInvalidId";
    readonly detail: string;
  } | {
    readonly __typename: "ScheduledAutomationNotFound";
    readonly scheduleId: string;
  } | {
    readonly __typename: "ScheduledAutomationPage";
    readonly requestCount: number;
  } | {
    readonly __typename: "ScheduledAutomationUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type ScheduledAutomationDetailQuery = {
  response: ScheduledAutomationDetailQuery$data;
  variables: ScheduledAutomationDetailQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "scheduleId"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "scheduleId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "scheduleInstanceId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "dueAtIso",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "actorId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "timezone",
  "storageKey": null
},
v10 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "url",
    "storageKey": null
  }
],
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "attemptId",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "settlementKind",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "startedAtIso",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "finishedAtIso",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "error",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "concreteType": "ScheduleDispatchReceipt",
  "kind": "LinkedField",
  "name": "dispatchReceipt",
  "plural": false,
  "selections": [
    (v7/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "rawKind",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "concreteType": "ScheduleReactionEvidence",
  "kind": "LinkedField",
  "name": "keeperReactionEvidence",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnStartedRecordedAtIso",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnFinishedRecordedAtIso",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "eventQueueAckRecordedAtIso",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "eventQueueCancelledRecordedAtIso",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnFinishedDisposition",
      "storageKey": null
    },
    (v8/*:: as any*/)
  ],
  "storageKey": null
},
v18 = [
  (v2/*:: as any*/),
  (v3/*:: as any*/),
  (v11/*:: as any*/),
  (v4/*:: as any*/),
  (v12/*:: as any*/),
  (v5/*:: as any*/),
  (v13/*:: as any*/),
  (v14/*:: as any*/),
  (v15/*:: as any*/),
  (v16/*:: as any*/),
  (v17/*:: as any*/)
],
v19 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v20 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "scheduleId",
        "variableName": "scheduleId"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "scheduledAutomation",
    "plural": false,
    "selections": [
      (v1/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "wakeRetentionPerSchedule",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ScheduleRequest",
            "kind": "LinkedField",
            "name": "request",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "nextDueAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "nextDueAtIso",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "requestedAtIso",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "ScheduleActor",
                "kind": "LinkedField",
                "name": "requestedBy",
                "plural": false,
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "createdAtIso",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "editedAtIso",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "expiresAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "expiresAtIso",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cancelledAtIso",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "ScheduleCancellation",
                "kind": "LinkedField",
                "name": "cancellation",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "ScheduleActor",
                    "kind": "LinkedField",
                    "name": "cancelledBy",
                    "plural": false,
                    "selections": [
                      (v6/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  (v8/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "recurrenceKind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "recurrenceSummary",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "recurrence",
                "plural": false,
                "selections": [
                  (v1/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "oneShot",
                        "storageKey": null
                      }
                    ],
                    "type": "ScheduleRecurrenceOneShot",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "intervalSec",
                        "storageKey": null
                      }
                    ],
                    "type": "ScheduleRecurrenceInterval",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "hour",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "minute",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "second",
                        "storageKey": null
                      },
                      (v9/*:: as any*/)
                    ],
                    "type": "ScheduleRecurrenceDaily",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "expression",
                        "storageKey": null
                      },
                      (v9/*:: as any*/)
                    ],
                    "type": "ScheduleRecurrenceCron",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "payloadKind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "payloadKeeperName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "payloadTarget",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "payloadSummary",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "definition",
                "plural": false,
                "selections": [
                  (v1/*:: as any*/),
                  {
                    "kind": "InlineFragment",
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
                        "name": "message",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "title",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "urgency",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "delivery",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": null,
                        "kind": "LinkedField",
                        "name": "watch",
                        "plural": false,
                        "selections": [
                          (v1/*:: as any*/),
                          {
                            "kind": "InlineFragment",
                            "selections": (v10/*:: as any*/),
                            "type": "ScheduleGithubRunWatch",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": (v10/*:: as any*/),
                            "type": "ScheduleGithubChecksWatch",
                            "abstractKey": null
                          }
                        ],
                        "storageKey": null
                      }
                    ],
                    "type": "ScheduleKeeperWakeDefinition",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "installationId",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "actionJson",
                        "storageKey": null
                      }
                    ],
                    "type": "ScheduleLaneActDefinition",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v7/*:: as any*/)
                    ],
                    "type": "ScheduleOpaquePayloadDefinition",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "ScheduleWake",
                "kind": "LinkedField",
                "name": "lastWake",
                "plural": false,
                "selections": [
                  (v11/*:: as any*/),
                  (v4/*:: as any*/),
                  (v12/*:: as any*/),
                  (v5/*:: as any*/),
                  (v13/*:: as any*/),
                  (v14/*:: as any*/),
                  (v15/*:: as any*/),
                  (v16/*:: as any*/),
                  (v17/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "ScheduleQueueEvidence",
                "kind": "LinkedField",
                "name": "keeperQueueEvidence",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "ScheduleRunnerHold",
                "kind": "LinkedField",
                "name": "runnerHold",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observedAtIso",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "reason",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "source",
                            "storageKey": null
                          }
                        ],
                        "type": "ScheduleHoldConsumptionUnavailable",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "previousOccurrenceUnconsumed",
                            "storageKey": null
                          }
                        ],
                        "type": "ScheduleHoldPreviousOccurrenceUnconsumed",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "target",
                            "storageKey": null
                          }
                        ],
                        "type": "ScheduleHoldTargetIntakeFenced",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "wait",
                            "storageKey": null
                          }
                        ],
                        "type": "ScheduleHoldTargetNotStarted",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "untilIso",
                            "storageKey": null
                          }
                        ],
                        "type": "ScheduleHoldWaitingUntil",
                        "abstractKey": null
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
            "concreteType": "ScheduleWake",
            "kind": "LinkedField",
            "name": "wakes",
            "plural": true,
            "selections": (v18/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ScheduleWake",
            "kind": "LinkedField",
            "name": "priorWakes",
            "plural": true,
            "selections": (v18/*:: as any*/),
            "storageKey": null
          }
        ],
        "type": "ScheduledAutomationDetail",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requestCount",
            "storageKey": null
          }
        ],
        "type": "ScheduledAutomationPage",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v19/*:: as any*/),
        "type": "ScheduledAutomationInvalidCursor",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v19/*:: as any*/),
        "type": "ScheduledAutomationInvalidId",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v2/*:: as any*/)
        ],
        "type": "ScheduledAutomationNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v19/*:: as any*/),
        "type": "ScheduledAutomationUnavailable",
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
    "name": "ScheduledAutomationDetailQuery",
    "selections": (v20/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "ScheduledAutomationDetailQuery",
    "selections": (v20/*:: as any*/)
  },
  "params": {
    "cacheID": "fdd08152127e2c626484fc6779396837",
    "id": "d000c509e5ffdf990da1381facf61b1d37eeeeb305a951deb5bb8830df2ce026",
    "metadata": {},
    "name": "ScheduledAutomationDetailQuery",
    "operationKind": "query",
    "text": "query ScheduledAutomationDetailQuery(\n  $scheduleId: String!\n) {\n  scheduledAutomation(scheduleId: $scheduleId) {\n    __typename\n    ... on ScheduledAutomationDetail {\n      scheduleId\n      wakeRetentionPerSchedule\n      request {\n        scheduleId\n        scheduleInstanceId\n        status\n        dueAtIso\n        nextDueAt\n        nextDueAtIso\n        requestedAtIso\n        requestedBy {\n          actorId\n          kind\n        }\n        createdAtIso\n        editedAtIso\n        expiresAt\n        expiresAtIso\n        cancelledAtIso\n        cancellation {\n          cancelledBy {\n            actorId\n          }\n          reason\n        }\n        recurrenceKind\n        recurrenceSummary\n        recurrence {\n          __typename\n          ... on ScheduleRecurrenceOneShot {\n            oneShot\n          }\n          ... on ScheduleRecurrenceInterval {\n            intervalSec\n          }\n          ... on ScheduleRecurrenceDaily {\n            hour\n            minute\n            second\n            timezone\n          }\n          ... on ScheduleRecurrenceCron {\n            expression\n            timezone\n          }\n        }\n        payloadKind\n        payloadKeeperName\n        payloadTarget\n        payloadSummary\n        definition {\n          __typename\n          ... on ScheduleKeeperWakeDefinition {\n            keeperName\n            message\n            title\n            urgency\n            delivery\n            watch {\n              __typename\n              ... on ScheduleGithubRunWatch {\n                url\n              }\n              ... on ScheduleGithubChecksWatch {\n                url\n              }\n            }\n          }\n          ... on ScheduleLaneActDefinition {\n            installationId\n            actionJson\n          }\n          ... on ScheduleOpaquePayloadDefinition {\n            kind\n          }\n        }\n        lastWake {\n          attemptId\n          status\n          settlementKind\n          dueAtIso\n          startedAtIso\n          finishedAtIso\n          error\n          dispatchReceipt {\n            kind\n            rawKind\n          }\n          keeperReactionEvidence {\n            status\n            turnStartedRecordedAtIso\n            turnFinishedRecordedAtIso\n            eventQueueAckRecordedAtIso\n            eventQueueCancelledRecordedAtIso\n            turnFinishedDisposition\n            reason\n          }\n        }\n        keeperQueueEvidence {\n          status\n        }\n        runnerHold {\n          observedAtIso\n          reason {\n            __typename\n            ... on ScheduleHoldConsumptionUnavailable {\n              source\n            }\n            ... on ScheduleHoldPreviousOccurrenceUnconsumed {\n              previousOccurrenceUnconsumed\n            }\n            ... on ScheduleHoldTargetIntakeFenced {\n              target\n            }\n            ... on ScheduleHoldTargetNotStarted {\n              wait\n            }\n            ... on ScheduleHoldWaitingUntil {\n              untilIso\n            }\n          }\n        }\n      }\n      wakes {\n        scheduleId\n        scheduleInstanceId\n        attemptId\n        status\n        settlementKind\n        dueAtIso\n        startedAtIso\n        finishedAtIso\n        error\n        dispatchReceipt {\n          kind\n          rawKind\n        }\n        keeperReactionEvidence {\n          status\n          turnStartedRecordedAtIso\n          turnFinishedRecordedAtIso\n          eventQueueAckRecordedAtIso\n          eventQueueCancelledRecordedAtIso\n          turnFinishedDisposition\n          reason\n        }\n      }\n      priorWakes {\n        scheduleId\n        scheduleInstanceId\n        attemptId\n        status\n        settlementKind\n        dueAtIso\n        startedAtIso\n        finishedAtIso\n        error\n        dispatchReceipt {\n          kind\n          rawKind\n        }\n        keeperReactionEvidence {\n          status\n          turnStartedRecordedAtIso\n          turnFinishedRecordedAtIso\n          eventQueueAckRecordedAtIso\n          eventQueueCancelledRecordedAtIso\n          turnFinishedDisposition\n          reason\n        }\n      }\n    }\n    ... on ScheduledAutomationPage {\n      requestCount\n    }\n    ... on ScheduledAutomationInvalidCursor {\n      detail\n    }\n    ... on ScheduledAutomationInvalidId {\n      detail\n    }\n    ... on ScheduledAutomationNotFound {\n      scheduleId\n    }\n    ... on ScheduledAutomationUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "40534c90c49b581586ab8a571d6f04a5";

export default node;
