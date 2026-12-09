/**
 * @generated SignedSource<<a950b5f15b720af35bb9427a03acc286>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalConfirmationStage = "AWAITING_OPERATOR" | "CONFIRMED" | "%future added value";
export type GoalCriterionReviewState = "DEFERRED" | "DISPATCHING" | "EXECUTION_UNKNOWN" | "JUDGMENT_PENDING" | "NEEDS_REVISION" | "PENDING" | "SUPERSEDED" | "UNAVAILABLE" | "UNCHECKED" | "VIABLE" | "%future added value";
export type GoalMeasureDirection = "AT_LEAST" | "AT_MOST" | "%future added value";
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GoalResumablePhase = "AWAITING_CONFIRMATION" | "EXECUTING" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type InboxGoalConfirmation_goal$data = {
  readonly createdAt: string;
  readonly criterionReview: {
    readonly detail: string | null | undefined;
    readonly reason: string | null | undefined;
    readonly state: GoalCriterionReviewState;
  };
  readonly criterionRevision: string;
  readonly dueDate: string | null | undefined;
  readonly goalId: string;
  readonly lastReviewNote: string | null | undefined;
  readonly measure: {
    readonly __typename: "GoalCountMeasure";
    readonly noun: string;
    readonly total: number;
  } | {
    readonly __typename: "GoalDoneWhenMeasure";
    readonly condition: string;
  } | {
    readonly __typename: "GoalQuantityMeasure";
    readonly direction: GoalMeasureDirection;
    readonly target: number;
    readonly unit: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly phase: {
    readonly kind: GoalPhaseKind;
    readonly resumePhase: GoalResumablePhase | null | undefined;
  };
  readonly priority: number;
  readonly procedure: string;
  readonly title: string;
  readonly updatedAt: string;
  readonly verification: {
    readonly __typename: "GoalVerificationLedgerError";
    readonly detail: string;
  } | {
    readonly __typename: "GoalVerificationRecord";
    readonly completion: {
      readonly __typename: "GoalCompletionIdle";
      readonly idle: boolean;
    } | {
      readonly __typename: "GoalHumanConfirmed";
      readonly confirmedAt: string;
      readonly operatorId: string;
      readonly timing: {
        readonly creationToProofSeconds: number | null | undefined;
        readonly proofToConfirmationSeconds: number | null | undefined;
        readonly provenAt: string | null | undefined;
        readonly stage: GoalConfirmationStage;
      } | null | undefined;
      readonly verdict: {
        readonly actor: string;
        readonly criterion: {
          readonly measure: {
            readonly __typename: "GoalCountMeasure";
            readonly noun: string;
            readonly total: number;
          } | {
            readonly __typename: "GoalDoneWhenMeasure";
            readonly condition: string;
          } | {
            readonly __typename: "GoalQuantityMeasure";
            readonly direction: GoalMeasureDirection;
            readonly target: number;
            readonly unit: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly procedure: string;
          readonly revision: string;
          readonly title: string;
        };
        readonly evidence: string;
        readonly recordedAt: string;
        readonly requestId: string;
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalProofPending";
      readonly criterion: {
        readonly measure: {
          readonly __typename: "GoalCountMeasure";
          readonly noun: string;
          readonly total: number;
        } | {
          readonly __typename: "GoalDoneWhenMeasure";
          readonly condition: string;
        } | {
          readonly __typename: "GoalQuantityMeasure";
          readonly direction: GoalMeasureDirection;
          readonly target: number;
          readonly unit: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly procedure: string;
        readonly revision: string;
        readonly title: string;
      };
      readonly requestId: string;
      readonly requestedAt: string;
    } | {
      readonly __typename: "GoalProofProven";
      readonly timing: {
        readonly creationToProofSeconds: number | null | undefined;
        readonly proofToConfirmationSeconds: number | null | undefined;
        readonly provenAt: string | null | undefined;
        readonly stage: GoalConfirmationStage;
      } | null | undefined;
      readonly verdict: {
        readonly actor: string;
        readonly criterion: {
          readonly measure: {
            readonly __typename: "GoalCountMeasure";
            readonly noun: string;
            readonly total: number;
          } | {
            readonly __typename: "GoalDoneWhenMeasure";
            readonly condition: string;
          } | {
            readonly __typename: "GoalQuantityMeasure";
            readonly direction: GoalMeasureDirection;
            readonly target: number;
            readonly unit: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly procedure: string;
          readonly revision: string;
          readonly title: string;
        };
        readonly evidence: string;
        readonly recordedAt: string;
        readonly requestId: string;
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalProofRefuted";
      readonly reason: string | null | undefined;
      readonly verdict: {
        readonly actor: string;
        readonly criterion: {
          readonly measure: {
            readonly __typename: "GoalCountMeasure";
            readonly noun: string;
            readonly total: number;
          } | {
            readonly __typename: "GoalDoneWhenMeasure";
            readonly condition: string;
          } | {
            readonly __typename: "GoalQuantityMeasure";
            readonly direction: GoalMeasureDirection;
            readonly target: number;
            readonly unit: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly procedure: string;
          readonly revision: string;
          readonly title: string;
        };
        readonly evidence: string;
        readonly recordedAt: string;
        readonly requestId: string;
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalStaleCriterion";
      readonly historicalCompletion: {
        readonly __typename: "GoalHistoricalHumanConfirmed";
        readonly confirmedAt: string;
        readonly operatorId: string;
        readonly verdict: {
          readonly actor: string;
          readonly criterion: {
            readonly measure: {
              readonly __typename: "GoalCountMeasure";
              readonly noun: string;
              readonly total: number;
            } | {
              readonly __typename: "GoalDoneWhenMeasure";
              readonly condition: string;
            } | {
              readonly __typename: "GoalQuantityMeasure";
              readonly direction: GoalMeasureDirection;
              readonly target: number;
              readonly unit: string;
            } | {
              // This will never be '%other', but we need some
              // value in case none of the concrete values match.
              readonly __typename: "%other";
            };
            readonly procedure: string;
            readonly revision: string;
            readonly title: string;
          };
          readonly evidence: string;
          readonly recordedAt: string;
          readonly requestId: string;
          readonly verificationRunId: string;
        };
      } | {
        readonly __typename: "GoalHistoricalProofProven";
        readonly verdict: {
          readonly actor: string;
          readonly criterion: {
            readonly measure: {
              readonly __typename: "GoalCountMeasure";
              readonly noun: string;
              readonly total: number;
            } | {
              readonly __typename: "GoalDoneWhenMeasure";
              readonly condition: string;
            } | {
              readonly __typename: "GoalQuantityMeasure";
              readonly direction: GoalMeasureDirection;
              readonly target: number;
              readonly unit: string;
            } | {
              // This will never be '%other', but we need some
              // value in case none of the concrete values match.
              readonly __typename: "%other";
            };
            readonly procedure: string;
            readonly revision: string;
            readonly title: string;
          };
          readonly evidence: string;
          readonly recordedAt: string;
          readonly requestId: string;
          readonly verificationRunId: string;
        };
      } | {
        readonly __typename: "GoalProofPending";
        readonly criterion: {
          readonly measure: {
            readonly __typename: "GoalCountMeasure";
            readonly noun: string;
            readonly total: number;
          } | {
            readonly __typename: "GoalDoneWhenMeasure";
            readonly condition: string;
          } | {
            readonly __typename: "GoalQuantityMeasure";
            readonly direction: GoalMeasureDirection;
            readonly target: number;
            readonly unit: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly procedure: string;
          readonly revision: string;
          readonly title: string;
        };
        readonly requestId: string;
        readonly requestedAt: string;
      } | {
        readonly __typename: "GoalProofRefuted";
        readonly reason: string | null | undefined;
        readonly verdict: {
          readonly actor: string;
          readonly criterion: {
            readonly measure: {
              readonly __typename: "GoalCountMeasure";
              readonly noun: string;
              readonly total: number;
            } | {
              readonly __typename: "GoalDoneWhenMeasure";
              readonly condition: string;
            } | {
              readonly __typename: "GoalQuantityMeasure";
              readonly direction: GoalMeasureDirection;
              readonly target: number;
              readonly unit: string;
            } | {
              // This will never be '%other', but we need some
              // value in case none of the concrete values match.
              readonly __typename: "%other";
            };
            readonly procedure: string;
            readonly revision: string;
            readonly title: string;
          };
          readonly evidence: string;
          readonly recordedAt: string;
          readonly requestId: string;
          readonly verificationRunId: string;
        };
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "InboxGoalConfirmation_goal";
};
export type InboxGoalConfirmation_goal$key = {
  readonly " $data"?: InboxGoalConfirmation_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"InboxGoalConfirmation_goal">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "InboxGoalConfirmation_goal"
};

(node as any).hash = "356bf2f2f6eebd4afe3e626f9414e3cb";

export default node;
