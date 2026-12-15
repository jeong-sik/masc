/**
 * @generated SignedSource<<eef32c7ee26bb1eb0cf0af22770ea2da>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type FusionRunEvidenceAudienceKind = "BROADCAST" | "DISCOVERABLE" | "TARGETS" | "THREAD_PARTICIPANTS" | "%future added value";
export type FusionRunEvidencePostKind = "AUTOMATION" | "HUMAN" | "SYSTEM" | "%future added value";
export type FusionRunEvidenceStatus = "ABSENT" | "PENDING" | "RECORDED" | "%future added value";
export type FusionRunEvidenceVisibility = "DIRECT" | "INTERNAL" | "PUBLIC" | "UNLISTED" | "%future added value";
export type FusionRunStage = "ACCEPTED" | "COMPLETED" | "COMPUTED" | "FAILED" | "JUDGE" | "PANEL" | "RECORDING_EVIDENCE" | "%future added value";
export type FusionRunStatus = "COMPLETED" | "FAILED" | "RUNNING" | "%future added value";
export type FusionRunTopology = "CONDITIONAL" | "JUDGE_OF_JUDGES" | "REFINE" | "SIMPLE" | "STAGED_JUDGE_OF_JUDGES" | "%future added value";
export type DashboardFusionRunDetailQuery$variables = {
  runId: string;
};
export type DashboardFusionRunDetailQuery$data = {
  readonly fusionRun: {
    readonly __typename: "FusionRunDetailFound";
    readonly evidence: {
      readonly post: {
        readonly attachmentIds: ReadonlyArray<string>;
        readonly audience: {
          readonly kind: FusionRunEvidenceAudienceKind;
          readonly targets: ReadonlyArray<string>;
        } | null | undefined;
        readonly author: string;
        readonly body: string;
        readonly classificationReason: string | null | undefined;
        readonly closed: {
          readonly closedAt: number;
          readonly closedBy: string;
          readonly successorId: string | null | undefined;
          readonly summary: string | null | undefined;
        } | null | undefined;
        readonly contentUpdatedAt: number;
        readonly createdAt: number;
        readonly expiresAt: number;
        readonly hearth: string | null | undefined;
        readonly metaJson: string | null | undefined;
        readonly origin: {
          readonly fusionProducer: string | null | undefined;
          readonly fusionRunId: string | null | undefined;
          readonly source: string | null | undefined;
          readonly turnRef: string | null | undefined;
        } | null | undefined;
        readonly pinned: boolean;
        readonly postId: string;
        readonly postKind: FusionRunEvidencePostKind;
        readonly replyCount: number;
        readonly threadId: string | null | undefined;
        readonly title: string;
        readonly updatedAt: number;
        readonly visibility: FusionRunEvidenceVisibility;
        readonly votesDown: number;
        readonly votesUp: number;
      } | null | undefined;
      readonly status: FusionRunEvidenceStatus;
    };
    readonly generatedAt: string;
    readonly run: {
      readonly decision: string | null | undefined;
      readonly error: string | null | undefined;
      readonly failureCode: string | null | undefined;
      readonly finishedAt: number | null | undefined;
      readonly keeper: string;
      readonly preset: string;
      readonly progress: {
        readonly panelAnswered: number | null | undefined;
        readonly panelExpected: number | null | undefined;
        readonly panelFailed: number | null | undefined;
      } | null | undefined;
      readonly roster: {
        readonly judgeRoute: string | null | undefined;
        readonly panelRoutes: ReadonlyArray<string> | null | undefined;
      };
      readonly runId: string;
      readonly stage: FusionRunStage;
      readonly startedAt: number;
      readonly status: FusionRunStatus;
      readonly summary: string | null | undefined;
      readonly topology: FusionRunTopology;
    };
  } | {
    readonly __typename: "FusionRunDetailInvalidId";
    readonly message: string;
  } | {
    readonly __typename: "FusionRunDetailNotFound";
    readonly historicalEvidence: {
      readonly createdAt: number;
      readonly postId: string;
      readonly runId: string;
      readonly title: string;
    } | null | undefined;
    readonly message: string;
    readonly runId: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type DashboardFusionRunDetailQuery = {
  response: DashboardFusionRunDetailQuery$data;
  variables: DashboardFusionRunDetailQuery$variables;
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
  "name": "status",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "message",
  "storageKey": null
},
v8 = [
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
    "name": "fusionRun",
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
            "concreteType": "FusionRun",
            "kind": "LinkedField",
            "name": "run",
            "plural": false,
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
                "concreteType": "FusionRunRoster",
                "kind": "LinkedField",
                "name": "roster",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "judgeRoute",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "panelRoutes",
                    "storageKey": null
                  }
                ],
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
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "stage",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "FusionRunProgress",
                "kind": "LinkedField",
                "name": "progress",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "panelExpected",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "panelAnswered",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "panelFailed",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "decision",
                "storageKey": null
              },
              (v3/*:: as any*/),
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
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "FusionRunEvidence",
            "kind": "LinkedField",
            "name": "evidence",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "FusionRunEvidencePost",
                "kind": "LinkedField",
                "name": "post",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "author",
                    "storageKey": null
                  },
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "body",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "postKind",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "visibility",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "FusionRunEvidenceAudience",
                    "kind": "LinkedField",
                    "name": "audience",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "kind",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "targets",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "contentUpdatedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "updatedAt",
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
                    "name": "votesUp",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "votesDown",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "replyCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "pinned",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hearth",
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
                    "name": "classificationReason",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "attachmentIds",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "FusionRunEvidencePostOrigin",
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
                        "kind": "ScalarField",
                        "name": "source",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "fusionRunId",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "fusionProducer",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "FusionRunEvidencePostCloseState",
                    "kind": "LinkedField",
                    "name": "closed",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "closedBy",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "closedAt",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "successorId",
                        "storageKey": null
                      },
                      (v3/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "metaJson",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "FusionRunDetailFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v7/*:: as any*/)
        ],
        "type": "FusionRunDetailInvalidId",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          (v7/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "FusionRunHistoricalEvidence",
            "kind": "LinkedField",
            "name": "historicalEvidence",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "type": "FusionRunDetailNotFound",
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
    "name": "DashboardFusionRunDetailQuery",
    "selections": (v8/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "DashboardFusionRunDetailQuery",
    "selections": (v8/*:: as any*/)
  },
  "params": {
    "cacheID": "4f06094265a48f4b565de018a73d7764",
    "id": null,
    "metadata": {},
    "name": "DashboardFusionRunDetailQuery",
    "operationKind": "query",
    "text": "query DashboardFusionRunDetailQuery(\n  $runId: String!\n) {\n  fusionRun(runId: $runId) {\n    __typename\n    ... on FusionRunDetailFound {\n      generatedAt\n      run {\n        runId\n        keeper\n        preset\n        roster {\n          judgeRoute\n          panelRoutes\n        }\n        topology\n        startedAt\n        finishedAt\n        status\n        stage\n        progress {\n          panelExpected\n          panelAnswered\n          panelFailed\n        }\n        decision\n        summary\n        error\n        failureCode\n      }\n      evidence {\n        status\n        post {\n          postId\n          author\n          title\n          body\n          postKind\n          visibility\n          audience {\n            kind\n            targets\n          }\n          createdAt\n          contentUpdatedAt\n          updatedAt\n          expiresAt\n          votesUp\n          votesDown\n          replyCount\n          pinned\n          hearth\n          threadId\n          classificationReason\n          attachmentIds\n          origin {\n            turnRef\n            source\n            fusionRunId\n            fusionProducer\n          }\n          closed {\n            closedBy\n            closedAt\n            successorId\n            summary\n          }\n          metaJson\n        }\n      }\n    }\n    ... on FusionRunDetailInvalidId {\n      message\n    }\n    ... on FusionRunDetailNotFound {\n      runId\n      message\n      historicalEvidence {\n        runId\n        postId\n        title\n        createdAt\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4c2b33891615dfa6cb9ad2195cff87f5";

export default node;
