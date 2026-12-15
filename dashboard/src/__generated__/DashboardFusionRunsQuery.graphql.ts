/**
 * @generated SignedSource<<b81097fe422bc71da95fa41614ab7195>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type FusionRunReplayStatus = "ABSENT" | "COMPLETE" | "INCOMPLETE" | "NOT_REPLAYED" | "%future added value";
export type FusionRunStage = "ACCEPTED" | "COMPLETED" | "COMPUTED" | "FAILED" | "JUDGE" | "PANEL" | "RECORDING_EVIDENCE" | "%future added value";
export type FusionRunStatus = "COMPLETED" | "FAILED" | "RUNNING" | "%future added value";
export type FusionRunTopology = "CONDITIONAL" | "JUDGE_OF_JUDGES" | "REFINE" | "SIMPLE" | "STAGED_JUDGE_OF_JUDGES" | "%future added value";
export type DashboardFusionRunsQuery$variables = Record<PropertyKey, never>;
export type DashboardFusionRunsQuery$data = {
  readonly fusionRuns: {
    readonly count: number;
    readonly generatedAt: string;
    readonly historicalEvidence: ReadonlyArray<{
      readonly createdAt: number;
      readonly postId: string;
      readonly runId: string;
      readonly title: string;
    }>;
    readonly replay: {
      readonly droppedRunning: number | null | undefined;
      readonly linesRead: number | null | undefined;
      readonly malformedLines: number | null | undefined;
      readonly status: FusionRunReplayStatus;
    };
    readonly runs: ReadonlyArray<{
      readonly error: string | null | undefined;
      readonly failureCode: string | null | undefined;
      readonly finishedAt: number | null | undefined;
      readonly keeper: string;
      readonly preset: string;
      readonly runId: string;
      readonly stage: FusionRunStage;
      readonly startedAt: number;
      readonly status: FusionRunStatus;
      readonly topology: FusionRunTopology;
    }>;
  };
};
export type DashboardFusionRunsQuery = {
  response: DashboardFusionRunsQuery$data;
  variables: DashboardFusionRunsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runId",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "FusionRunsSnapshot",
    "kind": "LinkedField",
    "name": "fusionRuns",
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
        "concreteType": "FusionRunReplay",
        "kind": "LinkedField",
        "name": "replay",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "linesRead",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "malformedLines",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "droppedRunning",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "FusionRunHistoricalEvidence",
        "kind": "LinkedField",
        "name": "historicalEvidence",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "postId",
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
            "name": "createdAt",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "FusionRun",
        "kind": "LinkedField",
        "name": "runs",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeper",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "preset",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "topology",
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
            "name": "finishedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "stage",
            "storageKey": null
          },
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "error",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "failureCode",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "DashboardFusionRunsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardFusionRunsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "a9b4073a28864a5f0ff08b72da93ccbf",
    "id": null,
    "metadata": {},
    "name": "DashboardFusionRunsQuery",
    "operationKind": "query",
    "text": "query DashboardFusionRunsQuery {\n  fusionRuns {\n    generatedAt\n    count\n    replay {\n      status\n      linesRead\n      malformedLines\n      droppedRunning\n    }\n    historicalEvidence {\n      runId\n      postId\n      title\n      createdAt\n    }\n    runs {\n      runId\n      keeper\n      preset\n      topology\n      startedAt\n      finishedAt\n      stage\n      status\n      error\n      failureCode\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d63c76f3e5fd3592e441ea9124489596";

export default node;
