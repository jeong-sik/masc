/**
 * @generated SignedSource<<36964c0afb6ad86f2838abca3b07fd1a>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type ExactSlotKind = "CLI" | "HTTP" | "%future added value";
export type RuntimeAdmissionScope = "ADMISSION_ACCOUNT" | "ENDPOINT_CREDENTIAL" | "%future added value";
export type RuntimeAttemptFailure = "NETWORK_TRANSIENT" | "PROVIDER_CAPACITY" | "PROVIDER_TIMEOUT" | "SERVER_ERROR" | "%future added value";
export type RuntimeCredentialState = "CLIENT_MANAGED" | "CONFIGURED" | "MISSING" | "NOT_REQUIRED" | "PERSON_SCOPED" | "UNCONFIGURED" | "%future added value";
export type RuntimeQuotaRestCause = "PAYMENT_REFUSED" | "PROVIDER_QUOTA_REFUSED" | "USAGE_READ" | "%future added value";
export type RuntimeReviewModelStatus = "EFFORT_INVALID" | "ELIGIBLE" | "MODEL_UNSPECIFIED" | "MODEL_UNSUPPORTED" | "%future added value";
export type RuntimeStandingCause = "CONNECTION" | "CREDENTIAL" | "KEY_MISSING" | "PAYMENT" | "PROGRAM_MISSING" | "PROVIDER" | "RATE" | "REQUEST" | "WINDOW" | "%future added value";
export type RuntimeStandingState = "BLOCKED" | "BLOCKED_ACCOUNT" | "DEFERRED" | "UNVERIFIED" | "VERIFIED" | "%future added value";
export type RuntimeStandingUntilBy = "MASC" | "PROVIDER" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type RuntimeResolvedRuntime_runtime$data = {
  readonly accountFactNotedAt: number | null | undefined;
  readonly admission: {
    readonly declaredMax: number | null | undefined;
    readonly enforcedForRuntime: boolean;
    readonly scope: RuntimeAdmissionScope;
    readonly slots: {
      readonly active: number;
      readonly available: number;
      readonly maxSlots: number;
      readonly queueLength: number;
    } | null | undefined;
  } | null | undefined;
  readonly bindingTableKey: string | null | undefined;
  readonly credentialReady: boolean;
  readonly credentialState: RuntimeCredentialState;
  readonly declaredReasoningEffort: string | null | undefined;
  readonly effectiveMaxContext: number;
  readonly exactBodyDeadlineMissing: boolean;
  readonly exactSlotKind: ExactSlotKind;
  readonly failedAttempt: {
    readonly failure: RuntimeAttemptFailure;
    readonly notedAt: number;
    readonly recordedBy: string;
  } | null | undefined;
  readonly isDefault: boolean;
  readonly isLocal: boolean;
  readonly lastAnsweredAt: number | null | undefined;
  readonly maxContextSource: string;
  readonly maxOutputTokens: number | null | undefined;
  readonly model: string;
  readonly modelTableId: string;
  readonly provider: string;
  readonly providerId: string;
  readonly quotaRest: {
    readonly cause: RuntimeQuotaRestCause;
    readonly resetStated: boolean;
    readonly until: number;
  } | null | undefined;
  readonly reviewModel: {
    readonly displayLabel: string;
    readonly effectiveEffort: string | null | undefined;
    readonly isAntigravity: boolean;
    readonly modelIdentity: string;
    readonly status: RuntimeReviewModelStatus;
  };
  readonly runtimeId: string;
  readonly standing: {
    readonly cause: RuntimeStandingCause | null | undefined;
    readonly state: RuntimeStandingState;
    readonly until: {
      readonly at: number;
      readonly by: RuntimeStandingUntilBy;
    } | null | undefined;
  };
  readonly supportsImageInput: boolean;
  readonly supportsImageOutput: boolean;
  readonly " $fragmentType": "RuntimeResolvedRuntime_runtime";
};
export type RuntimeResolvedRuntime_runtime$key = {
  readonly " $data"?: RuntimeResolvedRuntime_runtime$data;
  readonly " $fragmentSpreads": FragmentRefs<"RuntimeResolvedRuntime_runtime">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "RuntimeResolvedRuntime_runtime"
};

(node as any).hash = "114916b684b8159bca3c1d3f870d272b";

export default node;
