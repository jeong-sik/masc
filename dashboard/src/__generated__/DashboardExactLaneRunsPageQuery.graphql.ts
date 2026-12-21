/**
 * @generated SignedSource<<046d1b5317f879add1797cc9e3d15309>>
 * @relayHash 8f3770b5b2722cbbfa9a792624dd3dd1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 384625bceec75d99c86ebd30c1f1cce62229041f8e6495a73e4b5dd79ec94ca4

import { ConcreteRequest } from 'relay-runtime';
export type LaneRunCompletionOrigin = "PRODUCER" | "RESTART_REPLAY" | "%future added value";
export type LaneRunIntendedStatus = "CANCELLED" | "FAILED" | "SUCCEEDED" | "%future added value";
export type LaneRunKind = "EXACT_OUTPUT" | "GOAL_VERIFICATION" | "TASK_VERIFICATION" | "%future added value";
export type LaneRunPersistenceState = "DURABILITY_UNKNOWN" | "NOT_PERSISTED" | "%future added value";
export type LaneRunSlotObservationState = "AVAILABLE" | "UNAVAILABLE" | "UNOBSERVED" | "%future added value";
export type LaneRunStatus = "APPROVED" | "CANCELLED" | "COMMITTED" | "COMMIT_FAILED" | "COMPLETION_DURABILITY_UNKNOWN" | "COMPLETION_PERSISTENCE_FAILED" | "DEFERRED" | "EXECUTION_PENDING" | "EXECUTION_REPAIR_REQUIRED" | "FAILED" | "INFRASTRUCTURE_UNAVAILABLE" | "NOT_REVIEWED" | "RAISED" | "REJECTED" | "REVIEWED" | "REVIEW_CANCELLED" | "RUNNING" | "SUCCEEDED" | "SUPERSEDED" | "SUPERSEDED_BY" | "%future added value";
export type LaneRunStatusFilter = "RUNNING" | "%future added value";
export type DashboardExactLaneRunsPageQuery$variables = {
  cursor?: string | null | undefined;
  laneId?: string | null | undefined;
  limit?: number | null | undefined;
  runKind?: LaneRunKind | null | undefined;
  status?: LaneRunStatusFilter | null | undefined;
};
export type DashboardExactLaneRunsPageQuery$data = {
  readonly laneRunsPage: {
    readonly count: number;
    readonly generatedAt: string;
    readonly hasMore: boolean;
    readonly nextCursor: string | null | undefined;
    readonly runs: ReadonlyArray<{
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
    }>;
    readonly total: number;
  };
};
export type DashboardExactLaneRunsPageQuery = {
  response: DashboardExactLaneRunsPageQuery$data;
  variables: DashboardExactLaneRunsPageQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "cursor"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "laneId"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "runKind"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "status"
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "code",
    "storageKey": null
  },
  (v5/*:: as any*/)
],
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v8 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "cursor",
        "variableName": "cursor"
      },
      {
        "kind": "Variable",
        "name": "laneId",
        "variableName": "laneId"
      },
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      },
      {
        "kind": "Variable",
        "name": "runKind",
        "variableName": "runKind"
      },
      {
        "kind": "Variable",
        "name": "status",
        "variableName": "status"
      }
    ],
    "concreteType": "LaneRunPage",
    "kind": "LinkedField",
    "name": "laneRunsPage",
    "plural": false,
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
        "kind": "ScalarField",
        "name": "count",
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
        "name": "hasMore",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "nextCursor",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "LaneRun",
        "kind": "LinkedField",
        "name": "runs",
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
            "selections": (v6/*:: as any*/),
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
                "selections": (v6/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              },
              (v7/*:: as any*/)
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
              (v7/*:: as any*/),
              (v5/*:: as any*/),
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
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "DashboardExactLaneRunsPageQuery",
    "selections": (v8/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v2/*:: as any*/),
      (v1/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "DashboardExactLaneRunsPageQuery",
    "selections": (v8/*:: as any*/)
  },
  "params": {
    "id": "384625bceec75d99c86ebd30c1f1cce62229041f8e6495a73e4b5dd79ec94ca4",
    "metadata": {},
    "name": "DashboardExactLaneRunsPageQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "e85dc57a003689de3f5e06f6dc660470";

export default node;
