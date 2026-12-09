/**
 * @generated SignedSource<<bbdaa715cfecb4e90dbd384fcecf516f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalMeasureDirection = "AT_LEAST" | "AT_MOST" | "%future added value";
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GoalResumablePhase = "AWAITING_CONFIRMATION" | "EXECUTING" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type InboxGoalConfirmation_goal$data = {
  readonly createdAt: string;
  readonly criterionReview: {
    readonly __typename: "GoalCriterionReviewDeferred";
    readonly detail: string | null | undefined;
  } | {
    readonly __typename: "GoalCriterionReviewDispatching";
    readonly dispatching: boolean;
  } | {
    readonly __typename: "GoalCriterionReviewExecutionUnknown";
    readonly detail: string | null | undefined;
  } | {
    readonly __typename: "GoalCriterionReviewJudgmentPending";
    readonly judgmentPending: boolean;
  } | {
    readonly __typename: "GoalCriterionReviewNeedsRevision";
    readonly reason: string;
  } | {
    readonly __typename: "GoalCriterionReviewPending";
    readonly detail: string | null | undefined;
  } | {
    readonly __typename: "GoalCriterionReviewSuperseded";
    readonly superseded: boolean;
  } | {
    readonly __typename: "GoalCriterionReviewUnavailable";
    readonly detail: string | null | undefined;
  } | {
    readonly __typename: "GoalCriterionReviewUnchecked";
    readonly unchecked: boolean;
  } | {
    readonly __typename: "GoalCriterionReviewViable";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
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
        readonly __typename: "GoalConfirmationAwaitingTiming";
        readonly creationToProofSeconds: number | null | undefined;
        readonly provenAt: string | null | undefined;
      } | {
        readonly __typename: "GoalConfirmationCompletedTiming";
        readonly creationToProofSeconds: number | null | undefined;
        readonly proofToConfirmationSeconds: number | null | undefined;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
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
        readonly evidence: {
          readonly __typename: "EvidenceArtifact";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceBoardPost";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceFusionRun";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceNote";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceTask";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceUnresolvable";
          readonly reference: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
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
        readonly __typename: "GoalConfirmationAwaitingTiming";
        readonly creationToProofSeconds: number | null | undefined;
        readonly provenAt: string | null | undefined;
      } | {
        readonly __typename: "GoalConfirmationCompletedTiming";
        readonly creationToProofSeconds: number | null | undefined;
        readonly proofToConfirmationSeconds: number | null | undefined;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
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
        readonly evidence: {
          readonly __typename: "EvidenceArtifact";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceBoardPost";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceFusionRun";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceNote";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceTask";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceUnresolvable";
          readonly reference: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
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
        readonly evidence: {
          readonly __typename: "EvidenceArtifact";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceBoardPost";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceFusionRun";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceNote";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceTask";
          readonly reference: string;
        } | {
          readonly __typename: "EvidenceUnresolvable";
          readonly reference: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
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
          readonly evidence: {
            readonly __typename: "EvidenceArtifact";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceBoardPost";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceFusionRun";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceNote";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceTask";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceUnresolvable";
            readonly reference: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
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
          readonly evidence: {
            readonly __typename: "EvidenceArtifact";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceBoardPost";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceFusionRun";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceNote";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceTask";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceUnresolvable";
            readonly reference: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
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
          readonly evidence: {
            readonly __typename: "EvidenceArtifact";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceBoardPost";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceFusionRun";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceNote";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceTask";
            readonly reference: string;
          } | {
            readonly __typename: "EvidenceUnresolvable";
            readonly reference: string;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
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

(node as any).hash = "bc82d6cc4b1ec92d6be2e0139c62d688";

export default node;
