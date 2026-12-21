/**
 * @generated SignedSource<<620cfaa053e155fbd871c3401ece176a>>
 * @relayHash 23dfcf664a49618d3ceaea032fa9c56d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 9d9ea9813abdcba2b80bc98dae1345425f651741e4643bc4902ea9564de325e4

import { ConcreteRequest } from 'relay-runtime';
export type LaneRunCompletionOrigin = "PRODUCER" | "RESTART_REPLAY" | "%future added value";
export type LaneRunIntendedStatus = "CANCELLED" | "FAILED" | "SUCCEEDED" | "%future added value";
export type LaneRunKind = "EXACT_OUTPUT" | "GOAL_VERIFICATION" | "TASK_VERIFICATION" | "%future added value";
export type LaneRunPayloadAvailabilityState = "AVAILABLE" | "NOT_LOADED" | "UNAVAILABLE" | "%future added value";
export type LaneRunPayloadErrorCode = "INVALID_PAYLOAD" | "MISSING_COMPLETION" | "MISSING_REGISTRATION" | "SNAPSHOT_CHANGED" | "SOURCE_UNAVAILABLE" | "%future added value";
export type LaneRunPersistenceState = "DURABILITY_UNKNOWN" | "NOT_PERSISTED" | "%future added value";
export type LaneRunSkillEvidenceState = "NO_KEEPER_SKILLS" | "%future added value";
export type LaneRunSlotObservationState = "AVAILABLE" | "UNAVAILABLE" | "UNOBSERVED" | "%future added value";
export type LaneRunStatus = "APPROVED" | "CANCELLED" | "COMMITTED" | "COMMIT_FAILED" | "COMPLETION_DURABILITY_UNKNOWN" | "COMPLETION_PERSISTENCE_FAILED" | "DEFERRED" | "EXECUTION_PENDING" | "EXECUTION_REPAIR_REQUIRED" | "FAILED" | "INFRASTRUCTURE_UNAVAILABLE" | "NOT_REVIEWED" | "RAISED" | "REJECTED" | "REVIEWED" | "REVIEW_CANCELLED" | "RUNNING" | "SUCCEEDED" | "SUPERSEDED" | "SUPERSEDED_BY" | "%future added value";
export type DashboardExactLaneRunDetailQuery$variables = {
  runId: string;
};
export type DashboardExactLaneRunDetailQuery$data = {
  readonly laneRun: {
    readonly __typename: "LaneRunDetailAmbiguous";
    readonly reason: string;
    readonly runId: string;
  } | {
    readonly __typename: "LaneRunDetailFound";
    readonly generatedAt: string;
    readonly inputAvailability: {
      readonly error: {
        readonly code: LaneRunPayloadErrorCode;
        readonly message: string;
      } | null | undefined;
      readonly state: LaneRunPayloadAvailabilityState;
    };
    readonly inputJson: string;
    readonly outputAvailability: {
      readonly error: {
        readonly code: LaneRunPayloadErrorCode;
        readonly message: string;
      } | null | undefined;
      readonly state: LaneRunPayloadAvailabilityState;
    } | null | undefined;
    readonly outputJson: string | null | undefined;
    readonly run: {
      readonly actor: string;
      readonly completionOrigin: LaneRunCompletionOrigin | null | undefined;
      readonly cursor: string;
      readonly elapsedSeconds: number | null | undefined;
      readonly failure: {
        readonly code: string;
        readonly detail: string;
      } | null | undefined;
      readonly lane: string;
      readonly persistenceFailure: {
        readonly error: string;
        readonly intendedFailure: {
          readonly code: string;
          readonly detail: string;
        } | null | undefined;
        readonly intendedStatus: LaneRunIntendedStatus;
        readonly state: LaneRunPersistenceState;
      } | null | undefined;
      readonly runId: string;
      readonly runKind: LaneRunKind;
      readonly selectedSlot: string | null | undefined;
      readonly slotObservations: {
        readonly detail: string | null | undefined;
        readonly observationsJson: string | null | undefined;
        readonly state: LaneRunSlotObservationState;
      } | null | undefined;
      readonly startedAt: number;
      readonly status: LaneRunStatus;
      readonly subjectId: string | null | undefined;
      readonly usage: {
        readonly cacheCreationInputTokens: number;
        readonly cacheReadInputTokens: number;
        readonly costUsd: number | null | undefined;
        readonly inputTokens: number;
        readonly outputTokens: number;
      } | null | undefined;
    };
    readonly skillEvidenceState: LaneRunSkillEvidenceState;
  } | {
    readonly __typename: "LaneRunDetailNotFound";
    readonly runId: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type DashboardExactLaneRunDetailQuery = {
  response: DashboardExactLaneRunDetailQuery$data;
  variables: DashboardExactLaneRunDetailQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "runId"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "code",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v4 = [
  (v2/*:: as any*/),
  (v3/*:: as any*/)
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v6 = [
  (v5/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "LaneRunPayloadError",
    "kind": "LinkedField",
    "name": "error",
    "plural": false,
    "selections": [
      (v2/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "message",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
],
v7 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "runId",
        "variableName": "runId"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "laneRun",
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
            "name": "generatedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "LaneRun",
            "kind": "LinkedField",
            "name": "run",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "runKind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lane",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "subjectId",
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
                "concreteType": "LaneRunFailure",
                "kind": "LinkedField",
                "name": "failure",
                "plural": false,
                "selections": (v4/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "startedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "actor",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cursor",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "elapsedSeconds",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "selectedSlot",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "completionOrigin",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneRunUsage",
                "kind": "LinkedField",
                "name": "usage",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "inputTokens",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "outputTokens",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "cacheCreationInputTokens",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "cacheReadInputTokens",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "costUsd",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneRunPersistenceFailure",
                "kind": "LinkedField",
                "name": "persistenceFailure",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "intendedStatus",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "LaneRunFailure",
                    "kind": "LinkedField",
                    "name": "intendedFailure",
                    "plural": false,
                    "selections": (v4/*:: as any*/),
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "error",
                    "storageKey": null
                  },
                  (v5/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneRunSlotObservations",
                "kind": "LinkedField",
                "name": "slotObservations",
                "plural": false,
                "selections": [
                  (v5/*:: as any*/),
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observationsJson",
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
            "name": "inputJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outputJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "LaneRunPayloadAvailability",
            "kind": "LinkedField",
            "name": "inputAvailability",
            "plural": false,
            "selections": (v6/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "LaneRunPayloadAvailability",
            "kind": "LinkedField",
            "name": "outputAvailability",
            "plural": false,
            "selections": (v6/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "skillEvidenceState",
            "storageKey": null
          }
        ],
        "type": "LaneRunDetailFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "LaneRunDetailNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "type": "LaneRunDetailAmbiguous",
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
    "name": "DashboardExactLaneRunDetailQuery",
    "selections": (v7/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "DashboardExactLaneRunDetailQuery",
    "selections": (v7/*:: as any*/)
  },
  "params": {
    "cacheID": "23dfcf664a49618d3ceaea032fa9c56d",
    "id": "9d9ea9813abdcba2b80bc98dae1345425f651741e4643bc4902ea9564de325e4",
    "metadata": {},
    "name": "DashboardExactLaneRunDetailQuery",
    "operationKind": "query",
    "text": "query DashboardExactLaneRunDetailQuery(\n  $runId: String!\n) {\n  laneRun(runId: $runId) {\n    __typename\n    ... on LaneRunDetailFound {\n      generatedAt\n      run {\n        runId\n        runKind\n        lane\n        subjectId\n        status\n        failure {\n          code\n          detail\n        }\n        startedAt\n        actor\n        cursor\n        elapsedSeconds\n        selectedSlot\n        completionOrigin\n        usage {\n          inputTokens\n          outputTokens\n          cacheCreationInputTokens\n          cacheReadInputTokens\n          costUsd\n        }\n        persistenceFailure {\n          intendedStatus\n          intendedFailure {\n            code\n            detail\n          }\n          error\n          state\n        }\n        slotObservations {\n          state\n          detail\n          observationsJson\n        }\n      }\n      inputJson\n      outputJson\n      inputAvailability {\n        state\n        error {\n          code\n          message\n        }\n      }\n      outputAvailability {\n        state\n        error {\n          code\n          message\n        }\n      }\n      skillEvidenceState\n    }\n    ... on LaneRunDetailNotFound {\n      runId\n    }\n    ... on LaneRunDetailAmbiguous {\n      runId\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9f3993c9e7115756663cbe6b5d35eaba";

export default node;
