/**
 * @generated SignedSource<<32b5f2fe54b815f039a0acf45391391d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GoalResumablePhase = "AWAITING_CONFIRMATION" | "EXECUTING" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalsTabCoreGoal_goal$data = {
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
    readonly " $fragmentSpreads": FragmentRefs<"GoalsTabMeasure_measure">;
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
        readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
      };
    } | {
      readonly __typename: "GoalProofPending";
      readonly criterion: {
        readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCriterion_criterion">;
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
        readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
      };
    } | {
      readonly __typename: "GoalProofRefuted";
      readonly reason: string | null | undefined;
      readonly verdict: {
        readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
      };
    } | {
      readonly __typename: "GoalStaleCriterion";
      readonly historicalCompletion: {
        readonly __typename: "GoalHistoricalHumanConfirmed";
        readonly confirmedAt: string;
        readonly operatorId: string;
        readonly verdict: {
          readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
        };
      } | {
        readonly __typename: "GoalHistoricalProofProven";
        readonly verdict: {
          readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
        };
      } | {
        readonly __typename: "GoalProofPending";
        readonly criterion: {
          readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCriterion_criterion">;
        };
        readonly requestId: string;
        readonly requestedAt: string;
      } | {
        readonly __typename: "GoalProofRefuted";
        readonly reason: string | null | undefined;
        readonly verdict: {
          readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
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
  readonly " $fragmentType": "GoalsTabCoreGoal_goal";
};
export type GoalsTabCoreGoal_goal$key = {
  readonly " $data"?: GoalsTabCoreGoal_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCoreGoal_goal">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "GoalsTabCoreGoal_goal"
};

(node as any).hash = "d44036f4a2222b34144f28999ea999fa";

export default node;
