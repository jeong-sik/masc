/**
 * @generated SignedSource<<7e23ecac21220f6e11cc10540ac1995e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type CompletionAuthorityKind = "HUMAN_OPERATOR" | "SYSTEM_LLM_AGENT" | "%future added value";
export type TaskRejectionDelivery = "AWAITING_DELIVERY" | "DELIVERED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type TaskSourcesTask_task$data = {
  readonly contract: {
    readonly completionContract: ReadonlyArray<string>;
    readonly requiredEvidence: ReadonlyArray<string>;
  } | null | undefined;
  readonly createdAt: string;
  readonly description: string;
  readonly flawRejections: ReadonlyArray<{
    readonly authorityActor: string;
    readonly authorityKind: CompletionAuthorityKind;
    readonly flaws: ReadonlyArray<{
      readonly description: string;
      readonly flawId: string;
    }>;
    readonly progress: {
      readonly __typename: "TaskFlawProgressFirst";
      readonly first: boolean;
    } | {
      readonly __typename: "TaskFlawProgressNotShrinking";
      readonly previous: ReadonlyArray<{
        readonly description: string;
        readonly flawId: string;
      }>;
    } | {
      readonly __typename: "TaskFlawProgressShrunk";
      readonly shrunk: boolean;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly rejectedAt: string;
    readonly verificationId: string;
  }>;
  readonly goalId: string | null | undefined;
  readonly handoff: {
    readonly __typename: "TaskHandoffDecoded";
    readonly evidenceRefs: ReadonlyArray<string>;
    readonly failureMode: string | null | undefined;
    readonly nextStep: string | null | undefined;
    readonly reason: string | null | undefined;
    readonly summary: string;
    readonly updatedAt: string | null | undefined;
    readonly updatedBy: string | null | undefined;
  } | {
    readonly __typename: "TaskHandoffUnreadable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  } | null | undefined;
  readonly lastTransitionAt: string;
  readonly lifecycle: {
    readonly __typename: "TaskAwaitingVerification";
    readonly assigneeName: string;
    readonly verificationId: string;
  } | {
    readonly __typename: "TaskCancelled";
    readonly cancelledBy: string;
    readonly reason: string | null | undefined;
  } | {
    readonly __typename: "TaskClaimed";
    readonly assigneeName: string;
  } | {
    readonly __typename: "TaskDone";
    readonly assigneeName: string;
  } | {
    readonly __typename: "TaskInProgress";
    readonly assigneeName: string;
  } | {
    readonly __typename: "TaskTodo";
    readonly todo: boolean;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly priority: number;
  readonly taskId: string;
  readonly title: string;
  readonly unansweredRejection: {
    readonly committedAt: string;
    readonly delivery: TaskRejectionDelivery;
  } | null | undefined;
  readonly " $fragmentType": "TaskSourcesTask_task";
};
export type TaskSourcesTask_task$key = {
  readonly " $data"?: TaskSourcesTask_task$data;
  readonly " $fragmentSpreads": FragmentRefs<"TaskSourcesTask_task">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "TaskSourcesTask_task"
};

(node as any).hash = "70bf6c44bd1a5ec8affe37eeeb091002";

export default node;
